#!/usr/bin/env python3

import importlib.util
import json
from pathlib import Path
from unittest import mock
import tempfile
import unittest
import zipfile


MODULE_PATH = Path(__file__).with_name("verify-android-app-faults.py")
SPEC = importlib.util.spec_from_file_location("verify_android_app_faults", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def valid_case(case_id):
    return {
        "id": case_id,
        "terminal": MODULE.TERMINALS[case_id],
        "uiObserved": True,
        "requestOwnersAfter": 0,
        "cameraOwnersAfter": 0,
        "reviewProtectedReads": 1 if case_id in {
            "wrong_account_request", "valid_a_review_cancel",
        } else 0,
        "signProtectedReads": 0,
        "finishCalls": 0,
        "renderCalls": 0,
        "responseRetained": False,
        "frameRetained": False,
        "staleCallbackAccepted": False,
        "replacementOwnerPreserved": True,
        "cleanupFault": False,
    }


def valid_evidence():
    return {
        "schema": "seal.android-app-faults.v3",
        "syntheticCustodyOnly": True,
        "fixtureSchema": "vizor.app-fault-fixtures.v2",
        "callbackKind": "native_camera_frame",
        "cases": [valid_case(case_id) for case_id in MODULE.CASE_ORDER],
    }


def valid_manifest():
    names = {
        "valid-current-request": (10, "accepted-current-testnet-platform-e2e"),
        "wrong-account-request": (10, "rejected"),
        "wrong-network-request": (10, "rejected"),
        "malformed-envelope": (None, "rejected"),
    }
    return {
        "schema": "vizor.app-fault-fixtures.v2",
        "synthetic": True,
        "publicTestMaterialOnly": True,
        "coverage": {
            "signerBoundary": [{
                "name": name,
                "lane": "signer",
                "messageKind": kind,
                "directNativeOnly": False,
                "appQrTransportEligible": True,
                "productAdmission": admission,
                "frameCount": 2,
                "maximumFrameBytes": 100,
                "framesJsonBytes": 300,
            } for name, (kind, admission) in names.items()],
        },
    }


def write_fixture_set(root, *, replacement=None):
    manifest = valid_manifest()
    for item in manifest["coverage"]["signerBoundary"]:
        name = item["name"]
        carrier = json.dumps(
            {"frames": [f"ur:bytes/{name}-a", f"ur:bytes/{name}-b"]},
            separators=(",", ":"),
        ).encode()
        if replacement is not None and name == replacement[0]:
            carrier = replacement[1]
        item["framesJsonBytes"] = len(carrier)
        item["maximumFrameBytes"] = max(
            len(frame) for frame in json.loads(carrier)["frames"]
        )
        path = root / "signer" / name / "frames.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(carrier)
    (root / "manifest.json").write_text(json.dumps(manifest, separators=(",", ":")))


def write_fixture_apk(path, fixture_root, *, replacement=None):
    with zipfile.ZipFile(path, "w") as archive:
        archive.write(fixture_root / "manifest.json", "assets/app-faults/manifest.json")
        for name in MODULE.FIXTURE_NAMES:
            frames = (fixture_root / "signer" / name / "frames.json").read_bytes()
            if replacement is not None and name == replacement[0]:
                frames = replacement[1]
            archive.writestr(f"assets/app-faults/signer/{name}/frames.json", frames)


class AndroidAppFaultVerifierTest(unittest.TestCase):
    def test_accepts_exact_subset(self):
        value = valid_evidence()
        self.assertIs(MODULE.verify_evidence(value), value)

    def test_rejects_signing_or_owner_leak(self):
        for field in ("requestOwnersAfter", "cameraOwnersAfter", "signProtectedReads", "finishCalls"):
            with self.subTest(field=field):
                value = valid_evidence()
                value["cases"][0][field] = 1
                with self.assertRaises(RuntimeError):
                    MODULE.verify_evidence(value)

    def test_rejects_case_reorder_and_transport_leak(self):
        reordered = valid_evidence()
        reordered["cases"] = list(reversed(reordered["cases"]))
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(reordered)
        leaked = valid_evidence()
        leaked["cases"][0]["frames"] = ["ur:bytes/example"]
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(leaked)

    def test_rejects_a_different_stale_callback_kind(self):
        value = valid_evidence()
        value["callbackKind"] = "protected_read"
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(value)

    def test_rejects_missing_review_read_control(self):
        value = valid_evidence()
        value["cases"][-1]["reviewProtectedReads"] = 0
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(value)

    def test_manifest_keeps_only_app_transport_eligible_a_positive(self):
        value = valid_manifest()
        cases = MODULE.verify_fixture_manifest(value)
        self.assertEqual(
            cases["valid-current-request"]["productAdmission"],
            "accepted-current-testnet-platform-e2e",
        )
        invalid = valid_manifest()
        invalid["coverage"]["signerBoundary"][1]["directNativeOnly"] = True
        with self.assertRaises(RuntimeError):
            MODULE.verify_fixture_manifest(invalid)

    def test_apk_carrier_must_match_fresh_generation_even_at_same_length(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            reference = root / "reference"
            reference.mkdir()
            write_fixture_set(reference)
            apk = root / "fixtures.apk"
            write_fixture_apk(apk, reference)
            MODULE.verify_apk_fixtures(apk, reference)

            original = (reference / "signer/wrong-network-request/frames.json").read_bytes()
            mutant = original.replace(b"wrong-network-request", b"wrong-account-request")
            self.assertEqual(len(mutant), len(original))
            self.assertNotEqual(mutant, original)
            write_fixture_apk(
                apk, reference,
                replacement=("wrong-network-request", mutant),
            )
            with self.assertRaisesRegex(RuntimeError, "fresh host generation"):
                MODULE.verify_apk_fixtures(apk, reference)

    def test_existing_output_is_untouched_and_refused_before_effects(self):
        with tempfile.TemporaryDirectory(dir=MODULE.ROOT / "artifacts") as temporary:
            output = Path(temporary)
            sentinel = output / "sentinel"
            sentinel.write_bytes(b"preserve-existing-evidence")
            argv = [
                str(MODULE_PATH), "--serial", "emulator-5554",
                "--avd", "owned-avd", "--output", str(output),
            ]
            with mock.patch("sys.argv", argv), \
                    mock.patch.object(MODULE.runpy, "run_path") as inspect, \
                    self.assertRaisesRegex(RuntimeError, "already exists"):
                MODULE.main()
            inspect.assert_not_called()
            self.assertEqual(sentinel.read_bytes(), b"preserve-existing-evidence")


if __name__ == "__main__":
    unittest.main()
