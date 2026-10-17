#!/usr/bin/env python3
"""Focused pure-Python checks for the iOS passphrase app verifier."""

import base64
from pathlib import Path
import runpy
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
MODULE = runpy.run_path(str(ROOT / "scripts/verify-ios-passphrase-e2e.py"))


class IOSPassphraseVerifierTests(unittest.TestCase):
    def evidence(self):
        rows = [
            ("restored", 0, [], 0, 1),
            ("mismatch", 0, [], 4, 1),
            ("denied", 1, ["deny"], 4, 1),
            ("opened", 2, ["deny", "allow"], 0, 2),
            ("account", 3, ["deny", "allow", "allow"], 0, 2),
            ("closed", 3, ["deny", "allow", "allow"], 0, 1),
        ]
        return {
            "schema": "seal.ios-passphrase-app-e2e.v1",
            "syntheticCustodyOnly": True,
            "systemAuthenticationExercised": False,
            "phases": [{
                "phase": phase, "protectedReads": count,
                "authenticationPresented": count, "authenticationResolved": count,
                "authenticationSources": sources, "contextStatus": status, "contextKind": kind,
            } for phase, count, sources, status, kind in rows],
        }

    def test_build_command_pins_testnet_as_an_xcode_setting(self):
        command = MODULE["build_command"]("simulator", Path("build"))
        expected = base64.b64encode(b"SEAL_SIGNER_NETWORK=testnet").decode("ascii")
        self.assertIn("DART_DEFINES=" + expected, command)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertIn("SEAL_APP_BUNDLE_IDENTIFIER=com.chainapsis.seal.e2e", command)

    def test_source_identity_covers_rust_dart_ios_and_verifier(self):
        paths = {str(path.relative_to(ROOT)) for path in MODULE["source_paths"]()}
        self.assertIn("app/ios/AppE2E/IOSAppE2E.swift", paths)
        self.assertIn("app/ios/RunnerAppUITests/AppFlowUITests.swift", paths)
        self.assertIn("app/lib/ui/app_controller.dart", paths)
        self.assertIn("crates/seal-mobile/src/lib.rs", paths)
        self.assertIn("scripts/verify-ios-passphrase-e2e.py", paths)
        self.assertIn("scripts/test-verify-ios-passphrase-e2e.py", paths)

    def test_exact_phase_evidence_is_accepted(self):
        MODULE["verify_evidence"](self.evidence())

    def test_bool_is_not_accepted_as_an_integer_counter(self):
        value = self.evidence()
        value["phases"][0]["protectedReads"] = False
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)

    def test_pre_authentication_read_is_rejected(self):
        value = self.evidence()
        value["phases"][1]["protectedReads"] = 1
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)

    def test_context_fallback_or_reordered_phase_is_rejected(self):
        value = self.evidence()
        value["phases"][3]["contextKind"] = 1
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)
        value = self.evidence()
        value["phases"][2], value["phases"][3] = value["phases"][3], value["phases"][2]
        with self.assertRaisesRegex(RuntimeError, "reordered"):
            MODULE["verify_evidence"](value)

    def test_pending_status_is_required_before_selected_context_opens(self):
        value = self.evidence()
        value["phases"][1]["contextStatus"] = 0
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)

    def test_input_replaced_after_precheck_withholds_pass_report(self):
        for name in ("expected.cbor", "expected-source.json", "host-verifier", "attachment-helper.py"):
            with self.subTest(input=name), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                dependency = root / name
                dependency.write_bytes(b"checked input")
                expected = {dependency: MODULE["sha256"](dependency)}
                MODULE["verify_file_hashes"](expected)
                dependency.write_bytes(b"replacement after precheck")
                report = root / "report.json"
                report.write_text("previous receipt")
                with self.assertRaisesRegex(RuntimeError, "Verification input changed"):
                    MODULE["publish_checked_report"](
                        report, {"status": "pass"},
                        lambda: MODULE["verify_file_hashes"](expected))
                self.assertEqual(report.read_text(), "previous receipt")
                self.assertEqual(list(root.glob(".passphrase-report-*")), [])

    def test_checked_report_is_complete_and_atomic_when_inputs_stay_fixed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            dependency = root / "expected.cbor"
            dependency.write_bytes(b"checked input")
            expected = {dependency: MODULE["sha256"](dependency)}
            report = root / "report.json"
            MODULE["publish_checked_report"](
                report, {"status": "pass"},
                lambda: MODULE["verify_file_hashes"](expected))
            self.assertEqual(report.read_text(), '{\n  "status": "pass"\n}\n')
            self.assertEqual(list(root.glob(".passphrase-report-*")), [])

    def test_failed_atomic_replace_does_not_leave_a_pass_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            destination = root / "report.json"
            destination.mkdir()
            with self.assertRaises(OSError):
                MODULE["publish_checked_report"](
                    destination, {"status": "pass"}, lambda: None)
            self.assertTrue(destination.is_dir())
            self.assertEqual(list(destination.iterdir()), [])
            self.assertEqual(list(root.glob(".passphrase-report-*")), [])

    def test_observed_qr_decoder_is_bounded_by_the_reported_cycle(self):
        source = MODULE["observed_qr_decoder_source"](6)
        self.assertIn("for index in 0..<6", source)
        self.assertIn("width <= 4096, height <= 4096", source)
        self.assertIn("results.count == 1", source)
        self.assertIn('"decoded-frames.json"', source)
        self.assertNotIn('root.appendingPathComponent("frames.json")', source)

    def test_observed_qr_decoder_rejects_out_of_range_or_boolean_counts(self):
        for count in (0, 7, True):
            with self.subTest(count=count), self.assertRaises(ValueError):
                MODULE["observed_qr_decoder_source"](count)

    def test_public_receipt_requires_the_actual_bounded_frame_count(self):
        value = {
            "schema": "seal.ios-passphrase-ui.v1",
            "syntheticOnly": True,
            "systemAuthenticationExercised": False,
            "passphraseFixture": "public fixture",
            "passphraseInput": "excluded E2E adapter",
            "accountQrFrames": 4,
            "viewportPoints": {"width": 390, "height": 844},
            "cases": [],
        }
        self.assertEqual(MODULE["verify_public_receipt"](value), (4, {"width": 390, "height": 844}))
        for count in (0, 7, False):
            value["accountQrFrames"] = count
            with self.subTest(count=count), self.assertRaisesRegex(RuntimeError, "frame count"):
                MODULE["verify_public_receipt"](value)


if __name__ == "__main__":
    unittest.main()
