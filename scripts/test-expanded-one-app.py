#!/usr/bin/env python3
"""Focused host-only tests for the expanded one-app evidence runner."""
import base64
import copy
import hashlib
import json
from pathlib import Path
import plistlib
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
RUNNER = runpy.run_path(str(ROOT / "scripts/verify-expanded-one-app.py"))


class ExpandedOneAppRunnerTests(unittest.TestCase):
    def test_named_worktree_resources_require_the_exact_declared_thread_owner(self):
        owner = "01a13d5e-313d-7173-9125-976b5dfef950"
        RUNNER["require_resource_owner"]({"owner": owner}, owner)
        for resources, expected in [({"owner": owner}, RUNNER["OWNER"]),
                ({"owner": RUNNER["OWNER"]}, owner), ({}, owner),
                ({"owner": "unbounded"}, "unbounded"), ({"owner": owner}, None)]:
            with self.assertRaises(RuntimeError): RUNNER["require_resource_owner"](resources, expected)

    def test_response_capture_resolves_the_current_container_after_deployment(self):
        capture = RUNNER["capture_current_ios_response"]
        with tempfile.TemporaryDirectory(prefix="seal-response-container-") as temporary:
            root = Path(temporary)
            old = root / "old/Documents"
            current = root / "current/Documents"
            old.mkdir(parents=True)
            current.mkdir(parents=True)
            name = "seal-app-e2e-signed-response.cbor"
            (old / name).write_bytes(b"stale response")
            (current / name).write_bytes(b"fresh synthetic response")
            calls = []
            def resolve(arguments):
                calls.append(arguments)
                return str(current.parent)
            with patch.dict(capture.__globals__, command=resolve):
                receipt = capture("owned-simulator", root / "captured.cbor")
            self.assertEqual((root / "captured.cbor").read_bytes(), b"fresh synthetic response")
            self.assertEqual(receipt["dataContainer"], str(current.parent))
            self.assertEqual(calls, [["xcrun", "simctl", "get_app_container", "owned-simulator",
                                      RUNNER["PACKAGE"], "data"]])
            self.assertEqual((old / name).read_bytes(), b"stale response")

    def test_response_capture_rejects_oversized_or_symlink_input(self):
        capture = RUNNER["capture_current_ios_response"]
        with tempfile.TemporaryDirectory(prefix="seal-response-bound-") as temporary:
            root = Path(temporary)
            documents = root / "Documents"
            documents.mkdir()
            source = documents / "seal-app-e2e-signed-response.cbor"
            destination = root / "captured.cbor"
            with patch.dict(capture.__globals__, command=lambda _: str(root)):
                source.write_bytes(b"x" * 1537)
                with self.assertRaisesRegex(RuntimeError, "bounded expanded"):
                    capture("owned-simulator", destination)
                self.assertFalse(destination.exists())
                source.unlink()
                target = root / "borrowed.cbor"
                target.write_bytes(b"synthetic response")
                source.symlink_to(target)
                with self.assertRaises(OSError):
                    capture("owned-simulator", destination)
                self.assertFalse(destination.exists())

    def test_profile_manifest_keeps_the_native_test_product_root(self):
        with tempfile.TemporaryDirectory(prefix="seal-xctestrun-root-") as temporary:
            products = Path(temporary) / "build/Build/Products"
            bundle = products / "Debug-iphonesimulator/RunnerAppUITests.xctest"
            bundle.mkdir(parents=True)
            source = products / "RunnerAppE2E_iphonesimulator.xctestrun"
            source.write_bytes(plistlib.dumps({
                "RunnerAppUITests": {
                    "TestBundlePath": "__TESTROOT__/Debug-iphonesimulator/RunnerAppUITests.xctest",
                    "EnvironmentVariables": {"SEAL_TWO_APP_NAMESPACE": "0123456789abcdef"},
                },
                "__xctestrun_metadata__": {"FormatVersion": 1},
            }))
            original = source.read_bytes()
            profile = "multiple_recipient_v1"
            selected = RUNNER["write_profile_test_manifest"](source, profile)
            target = plistlib.loads(selected.read_bytes())["RunnerAppUITests"]
            resolved = Path(target["TestBundlePath"].replace("__TESTROOT__", str(selected.parent)))
            self.assertEqual(resolved, bundle)
            self.assertTrue(resolved.is_dir())
            self.assertEqual(target["EnvironmentVariables"], {"SEAL_SIGNING_PROFILE": profile})
            self.assertEqual(source.read_bytes(), original)
            with self.assertRaises(FileExistsError):
                RUNNER["write_profile_test_manifest"](source, profile)

    def test_profiles_are_fixed_to_public_expanded_fixtures(self):
        profiles = RUNNER["PROFILES"]
        self.assertEqual(set(profiles), {
            "multiple_recipient_v1", "independent_transaction_batch_v1", "mixed_pool_v1",
            "linked_tex_v1",
        })
        self.assertEqual(profiles["multiple_recipient_v1"]["scope"], {
            "transactions": 1, "recipients": 4,
        })
        self.assertEqual(profiles["independent_transaction_batch_v1"]["scope"], {
            "transactions": 3, "recipientsPerTransaction": 1,
        })
        self.assertEqual(profiles["mixed_pool_v1"]["scope"], {
            "transactions": 1, "recipients": 1, "inputPools": ["orchard", "ironwood"],
        })
        self.assertEqual(profiles["mixed_pool_v1"]["verifier"],
                         "verify_native_vault_mixed_pool_response")
        self.assertEqual(profiles["mixed_pool_v1"]["transport_verifier"],
                         "verify-response-transport")
        self.assertEqual(profiles["multiple_recipient_v1"]["transport_verifier"],
                         "verify-response-transport")
        self.assertEqual(profiles["independent_transaction_batch_v1"]["transport_verifier"],
                         "verify-independent-response-transport")
        self.assertEqual(profiles["linked_tex_v1"]["scope"], {
            "transactions": 2, "recipients": 1, "dependency": "funding-before-payment",
        })
        self.assertEqual(profiles["linked_tex_v1"]["transport_verifier"],
                         "verify-linked-tex-response-transport")
        self.assertEqual(profiles["linked_tex_v1"]["verifier"], "verify-vault-linked-tex-response")
        for value in profiles.values():
            self.assertTrue((value["fixture"] / "manifest.json").is_file())
            self.assertTrue((value["fixture"] / "request-frames.json").is_file())

    def test_linked_verification_receipt_binds_both_finals_and_the_actual_response(self):
        # Receipt-parser vectors only; no signature, proof or app is executed.
        fixture = RUNNER["PROFILES"]["linked_tex_v1"]["fixture"]
        manifest = json.loads((fixture / "manifest.json").read_bytes())
        bindings = manifest["bindings"]
        with tempfile.TemporaryDirectory(prefix="haze-linked-evidence-") as temporary:
            response = Path(temporary) / "response.cbor"
            response.write_bytes(b"public evidence-parser vector")
            receipt = {
                "schema": "haze-mobile-linked-tex-native-response-verification-v1",
                "synthetic_only": True, "profile": "linked_tex_v1", "proofsGenerated": True,
                "actualResponse": {"bytes": response.stat().st_size,
                    "sha256": hashlib.sha256(response.read_bytes()).hexdigest(),
                    "provenance": "schema-only unit vector; no native or crypto execution"},
                "request": {"bytes": (fixture / "request.cbor").stat().st_size,
                    "sha256": hashlib.sha256((fixture / "request.cbor").read_bytes()).hexdigest(),
                    "linkedDigest": bindings["linked_digest"], "reviewHash": bindings["review_hash"]},
                "fundingFinal": {"bytes": 100, "sha256": "a" * 64,
                    "txid": bindings["funding_effect_hash"], "effectHash": bindings["funding_effect_hash"],
                    "freshProofBytes": 512},
                "paymentFinal": {"bytes": 100, "sha256": "b" * 64,
                    "txid": bindings["payment_effect_hash"], "effectHash": bindings["payment_effect_hash"]},
            }
            validate = RUNNER["validate_linked_verification"]
            validate(receipt, fixture, response)
            mutations = [
                lambda r: r.pop("paymentFinal"),
                lambda r: r.update(extra=True),
                lambda r: r.update(actualResponse=None),
                lambda r: r.update(proofsGenerated=False),
                lambda r: r["fundingFinal"].update(freshProofBytes=True),
                lambda r: r["paymentFinal"].update(bytes=False),
                lambda r: r["paymentFinal"].update(sha256=[]),
                lambda r: r["paymentFinal"].update(txid=bindings["funding_effect_hash"]),
                lambda r: r["actualResponse"].update(sha256="0" * 64),
                lambda r: r["request"].update(linkedDigest="0" * 64),
                lambda r: r["request"].update(bytes=0),
            ]
            for mutate in mutations:
                changed = copy.deepcopy(receipt); mutate(changed)
                with self.assertRaises(RuntimeError):
                    validate(changed, fixture, response)

    def test_tex_account_pixel_evidence_requires_its_exact_extension_transport_check(self):
        verify = RUNNER["verify_tex_account_capture"]
        fixture = RUNNER["PROFILES"]["linked_tex_v1"]["fixture"]
        with tempfile.TemporaryDirectory(prefix="haze-tex-pixels-") as temporary:
            output = Path(temporary)
            screenshot = output / "account.png"
            screenshot.write_bytes(b"public parser fixture; image decoding is mocked")
            calls = []
            def fake_command(arguments, **kwargs):
                calls.append(arguments)
                if arguments[0] == "swift":
                    Path(arguments[-1]).write_text(json.dumps({
                        "synthetic": True, "decoder": "macOS Vision actual app screenshot",
                        "width": 390, "height": 844, "frames": ["ur:bytes/schemafixture"],
                    }))
                else:
                    self.assertEqual(arguments[:7], [
                        "cargo", "run", "--locked", "-p", "haze-test-host", "--",
                        "verify-tex-account-extension-transport",
                    ])
                    self.assertEqual(arguments[-1], fixture / "tex-account-extension.cbor")
                return ""
            with patch.dict(verify.__globals__, command=fake_command):
                receipt = verify(fixture, screenshot, output)
            self.assertEqual(len(calls), 2)
            self.assertEqual(receipt["extensionBytes"], 141)
            self.assertEqual(receipt["extensionSha256"], hashlib.sha256(
                (fixture / "tex-account-extension.cbor").read_bytes()).hexdigest())
            self.assertIn("no physical camera or real OS authentication", receipt["scope"])
            def reject_transport(arguments, **kwargs):
                if arguments[0] == "cargo": raise RuntimeError("wrong canonical extension")
                return fake_command(arguments, **kwargs)
            with patch.dict(verify.__globals__, command=reject_transport):
                with self.assertRaisesRegex(RuntimeError, "canonical extension"):
                    verify(fixture, screenshot, output)

    def test_tex_account_screenshot_packets_cannot_cross_the_response_purpose(self):
        pixels = b"\x89PNG\r\n\x1a\npublic parser-only image"
        encoded = base64.b64encode(pixels).decode()
        raw = f"INSTRUMENTATION_STATUS: linkedTexAccountQr1Part=0/1:{encoded}\n"
        self.assertEqual(RUNNER["decode_android_packets"](raw, 1, "linkedTexAccountQr"), pixels)
        with self.assertRaises(RuntimeError): RUNNER["decode_android_packets"](raw, 1)
        with self.assertRaises(RuntimeError): RUNNER["decode_android_packets"](raw, 1, "unknown")

    def test_screenshot_receipts_merge_only_one_unique_frame_each(self):
        with tempfile.TemporaryDirectory(prefix="seal-expanded-runner-test-") as temporary:
            root = Path(temporary)
            sources = []
            for index in range(2):
                source = root / f"decoded-{index}.json"
                source.write_text(json.dumps({
                    "synthetic": True,
                    "decoder": "macOS Vision actual app screenshot",
                    "width": 390,
                    "height": 844,
                    "frames": [f"ur:bytes/{index + 1}-2/abcdef"],
                }))
                sources.append(source)
            destination = root / "merged.json"
            RUNNER["merge_decoded_frames"](sources, destination)
            merged = json.loads(destination.read_text())
            self.assertEqual(merged["frames"], [
                "ur:bytes/1-2/abcdef", "ur:bytes/2-2/abcdef",
            ])
            with self.assertRaisesRegex(RuntimeError, "incomplete or duplicated"):
                RUNNER["merge_decoded_frames"]([sources[0], sources[0]], root / "invalid.json")

    def test_android_screenshot_packets_are_exact_and_bounded(self):
        pixels = b"\x89PNG\r\n\x1a\npublic-synthetic-pixels"
        encoded = base64.b64encode(pixels).decode()
        raw = "\n".join([
            f"INSTRUMENTATION_STATUS: expandedResponseQr1Part=0/2:{encoded[:12]}",
            f"INSTRUMENTATION_STATUS: expandedResponseQr1Part=1/2:{encoded[12:]}",
        ])
        self.assertEqual(RUNNER["decode_android_packets"](raw, 1), pixels)
        with self.assertRaisesRegex(RuntimeError, "Malformed"):
            RUNNER["decode_android_packets"](raw.replace("1/2:", "0/2:"), 1)

    def test_ios_screenshot_attachment_cycle_is_exact(self):
        prefix = "multiple-recipient-signed-response-frame-"
        records = [{
            "suggestedHumanReadableName":
                f"{prefix}{index:03}_0_01234567-89AB-CDEF-0123-456789ABCDEF.png",
            "exportedFileName": f"capture-{index}.png",
            "isAssociatedWithFailure": False,
        } for index in (2, 1)]
        selected = RUNNER["select_ios_screenshot_attachments"](records, prefix)
        self.assertEqual([index for index, _ in selected], [1, 2])
        with self.assertRaisesRegex(RuntimeError, "exact or ordered"):
            RUNNER["select_ios_screenshot_attachments"](records[:1], prefix)

    def test_preflight_failure_preserves_a_fresh_failed_receipt(self):
        with tempfile.TemporaryDirectory(prefix="seal-expanded-receipt-test-") as temporary:
            root = Path(temporary)
            resources = root / "resources.json"
            resources.write_text('{"owner":"another-task"}\n')
            output = root / "run"
            result = subprocess.run([
                sys.executable, ROOT / "scripts/verify-expanded-one-app.py",
                "--platform", "ios", "--profile", "multiple_recipient_v1",
                "--resources", resources, "--output", output,
            ], cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            receipt = json.loads((output / "receipt.json").read_text())
            self.assertEqual(receipt["status"], "failed")
            self.assertEqual(receipt["profile"], "multiple_recipient_v1")
            self.assertIn("another task", receipt["error"])


if __name__ == "__main__":
    unittest.main()
