#!/usr/bin/env python3
"""Pure receipt checks for the excluded Android signer E2E runner."""
from __future__ import annotations

import importlib.util
import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).with_name("two-app-android-signer-e2e.py")
SPEC = importlib.util.spec_from_file_location("two_app_android_signer_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class SignerReceiptTest(unittest.TestCase):
    def ordinary_evidence(self):
        review = json.loads((SCRIPT.parent.parent / "crates/vault-mobile/test-fixtures/spend-v2-review.json").read_text())
        handles = [f"{index:02x}" * 32 for index in (1, 2, 3)]
        binding = [handles[-1]] + [review[key] for key in (
            "request_id", "request_digest", "account_commitment", "review_hash", "effect_hash", "shielded_sighash",
        )]
        packet = b"".join(bytes.fromhex(value) for value in binding) + json.dumps(review).encode()
        captures = [{"handle": handle, "responses": [
            *[{"status": "partial"} for _ in range(5)],
            {"status": "sharedSpendAccepted", "handle": handle},
        ]} for handle in handles]
        evidence = {
            "schema": "vault.android-shared-spend-e2e.v2", "syntheticOnly": True,
            "captures": captures,
            "cameraStops": [{"handle": handle, "wasRunning": True, "confirmed": True} for handle in handles],
            "authenticationEvents": [{"sequence": 1, "event": "presented"},
                                     {"sequence": 1, "event": "resolved", "source": "allow"}],
            "protectedReads": 1, "reviewPacketHex": packet.hex(), "responseHex": "0102",
            "responseMatrices": {"version": 1, "frames": [{"index": 0, "count": 1, "size": 21, "modules": "0" * 441}]},
            "assistiveApproval": True, "viewingStatusBeforeScan": 0,
            "beforeSlide": {"authenticationPresented": 0, "authenticationResolved": 0, "protectedReads": 0,
                            "reviewNativeCalls": 1, "reviewPacketPresent": True},
            "afterSign": {"authenticationPresented": 1, "authenticationResolved": 1, "protectedReads": 1,
                          "reviewProtectedReads": 0, "signProtectedReads": 1, "finishCalls": 1, "responsePresent": True},
            "failureAuthenticationEvents": [
                {"sequence": 1, "event": "presented"}, {"sequence": 1, "event": "resolved", "source": "deny"},
                {"sequence": 2, "event": "presented"}, {"sequence": 2, "event": "resolved", "source": "background"},
                {"sequence": 2, "event": "lateIgnored", "source": "delayedAllow"},
            ],
            "failureProtectedReads": 2,
        }
        return evidence, review

    def test_ordinary_viewing_receipt_binds_failures_and_one_successful_sign(self):
        evidence, review = self.ordinary_evidence()
        response, _ = MODULE.SharedSpendRun.verify_evidence(evidence, review)
        self.assertEqual(response, b"\x01\x02")
        for field, value in [("schema", "vault.android-shared-spend-e2e.v1"),
                             ("protectedReads", 4), ("failureProtectedReads", 1),
                             ("failureAuthenticationEvents", []), ("authenticationEvents", [])]:
            altered = copy.deepcopy(evidence)
            altered[field] = value
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                MODULE.SharedSpendRun.verify_evidence(altered, review)
        altered = copy.deepcopy(evidence)
        altered["beforeSlide"]["protectedReads"] = 1
        with self.assertRaisesRegex(RuntimeError, "transition is incomplete"):
            MODULE.SharedSpendRun.verify_evidence(altered, review)

    def test_viewing_verifier_changes_invalidate_source_identity(self):
        helper = "scripts/verify-shared-route-app-e2e.py"
        declared = MODULE.SharedSpendRun.source_identity()
        self.assertIn(helper, declared)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in declared:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"unchanged source")
            with mock.patch.object(MODULE, "ROOT", root):
                before = MODULE.SharedSpendRun.source_identity()
                (root / helper).write_bytes(b"changed viewing validation")
                after = MODULE.SharedSpendRun.source_identity()
            self.assertEqual(set(before), set(after))
            self.assertEqual(
                {name for name in before if before[name] != after[name]},
                {helper},
            )

    def test_requires_exact_apk_package(self):
        MODULE.require_apk_package(
            "package: name='com.keplr.vizor.vault.e2e' versionCode='1'\n",
            "com.keplr.vizor.vault.e2e",
        )
        for badging in ("", "package: name='com.keplr.vizor.vault'\n"):
            with self.subTest(badging=badging), self.assertRaises(RuntimeError):
                MODULE.require_apk_package(badging, "com.keplr.vizor.vault.e2e")

    def test_requires_one_installed_base_apk(self):
        expected = "/data/app/~~token/com.keplr.vizor.vault.e2e-token/base.apk"
        self.assertEqual(MODULE.require_unique_base_apk("package:" + expected), expected)
        for value in (
            "",
            "package:/data/app/split.apk",
            "package:" + expected + "\npackage:" + expected,
        ):
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                MODULE.require_unique_base_apk(value)

    def test_rejects_missing_or_changed_local_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            artifact = Path(directory) / "installed.apk"
            expected = "6a09e667bb67ae853c6ef372a54ff53a510e527fade682d1bbbf12c17d3e7c01"
            with self.assertRaises(RuntimeError):
                MODULE.require_file_hash(artifact, expected, "Installed APK")
            artifact.write_bytes(b"selected")
            actual = MODULE.digest(artifact)
            MODULE.require_file_hash(artifact, actual, "Installed APK")
            artifact.write_bytes(b"changed")
            with self.assertRaises(RuntimeError):
                MODULE.require_file_hash(artifact, actual, "Installed APK")


if __name__ == "__main__":
    unittest.main()
