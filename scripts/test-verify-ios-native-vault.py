#!/usr/bin/env python3

import importlib.util
import json
import re
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).with_name("verify-ios-native-vault.py")
SPEC = importlib.util.spec_from_file_location("ios_native_vault_verifier", SCRIPT)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class IOSNativeVaultVerifierTests(unittest.TestCase):
    def test_cli_defaults_to_cold_mainnet_and_preserves_explicit_testnet(self):
        self.assertEqual(MODULE.parse_arguments(["result.xcresult"]).network, "mainnet")
        self.assertEqual(MODULE.parse_arguments([
            "--network", "testnet", "result.xcresult",
        ]).network, "testnet")

    def test_required_restore_captures_are_emitted_by_the_current_restore_test(self):
        source = (MODULE.ROOT / "app/ios/RunnerTests/VaultTests.swift").read_text()
        selector = MODULE.RECOVERY_TEST.split("/")[1].removesuffix("()")
        body = source.split(f"func {selector}(", 1)[1].split("\n  func ", 1)[0]
        self.assertEqual(MODULE.RECOVERY_CAPTURE_STAGES, ("restore",))
        for stage in MODULE.RECOVERY_CAPTURE_STAGES:
            self.assertIn(f'"native-recovery-{stage}.png"', body)
        self.assertIn('"native-recovery-signing-response.cbor"', body)

    def test_pairing_selector_exists_and_emits_the_required_evidence(self):
        script = SCRIPT.with_name("verify-ios-pairing-qr.swift").read_text()
        selector = re.search(r'private let requiredTest\s*=\s*"VaultTests/([^"()]+)\(\)"', script)
        self.assertIsNotNone(selector)
        self.assertIn(f"VaultTests/{selector[1]}()", MODULE.NATIVE_WORK_TESTS)
        source = (MODULE.ROOT / "app/ios/RunnerTests/VaultTests.swift").read_text()
        body = source.split(f"func {selector[1]}(", 1)[1].split("\n  func ", 1)[0]
        self.assertIn('"native-pairing-qr-evidence.json"', body)

    def test_missing_required_restore_capture_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            def export(*args, **kwargs):
                destination = Path(args[0][-1])
                destination.mkdir()
                (destination / "manifest.json").write_text(json.dumps([]))

            with mock.patch.object(MODULE.subprocess, "run", side_effect=export):
                with self.assertRaises(AssertionError):
                    MODULE.attachment(Path(temporary), MODULE.RECOVERY_TEST,
                                      "*native-recovery-restore*", 16 * 1024 * 1024)

    def test_missing_capture_cannot_publish_partial_pass_reports(self):
        summary = {
            "result": "Passed", "failedTests": 0, "expectedFailures": 0,
            "skippedTests": 0, "passedTests": 450,
            "devicesAndConfigurations": [{"device": {"platform": "iOS Simulator"}}],
        }

        def result(command, **kwargs):
            if "--test-id" not in command:
                return json.dumps(summary)
            identifier = command[command.index("--test-id") + 1]
            return json.dumps({"testIdentifier": identifier, "testResult": "Passed",
                               "testRuns": [{"result": "Passed"}]})

        def attachment(bundle, test, pattern, maximum):
            if pattern == "*native-recovery-restore*":
                raise AssertionError("required restore capture is missing")
            return b"synthetic response"

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "artifacts/ios-native-recovery").mkdir(parents=True)
            args = SimpleNamespace(network="mainnet", xcresult=root)
            with mock.patch.object(MODULE, "ROOT", root), \
                 mock.patch.object(MODULE, "parse_arguments", return_value=args), \
                 mock.patch.object(MODULE.subprocess, "check_output", side_effect=result), \
                 mock.patch.object(MODULE, "attachment", side_effect=attachment), \
                 mock.patch.object(MODULE, "verify_response") as verify:
                with self.assertRaisesRegex(AssertionError, "required restore capture"):
                    MODULE.main()
            self.assertEqual(verify.call_count, 3)
            self.assertEqual(list((root / "artifacts").rglob("*.json")), [])

    def test_every_required_selector_exists_in_the_current_test_sources(self):
        groups = [
            [MODULE.TEST, MODULE.RECOVERY_TEST], MODULE.SIGNING_TESTS,
            MODULE.SCAN_TESTS, MODULE.ADDRESS_TESTS, MODULE.PHRASE_TESTS,
            MODULE.STORAGE_TESTS, MODULE.GATE_TESTS, MODULE.CUSTODY_GATE_TESTS,
            MODULE.NATIVE_WORK_TESTS, MODULE.RETIREMENT_FLOW_TESTS,
        ]
        sources = {
            name: (MODULE.ROOT / "app" / "ios" / "RunnerTests" / f"{name}.swift").read_text()
            for name in ["VaultTests", "RunnerTests", "VaultStorageGateTests", "NativeWorkTests", "RetirementTests"]
        }
        for identifier in [item for group in groups for item in group]:
            suite, selector = identifier.removesuffix("()").split("/", 1)
            self.assertRegex(sources[suite], rf"\bfunc\s+{re.escape(selector)}\s*\(", identifier)

    def test_missing_current_phrase_selector_fails_before_pass_reports(self):
        required = "VaultTests/testPhraseActionDeadlineDoesNotExpireTransferredDisplay()"
        summary = {
            "result": "Passed", "failedTests": 0, "expectedFailures": 0,
            "skippedTests": 0, "passedTests": 573,
            "devicesAndConfigurations": [{"device": {"platform": "iOS Simulator"}}],
        }

        def result(command, **kwargs):
            if "--test-id" not in command:
                return json.dumps(summary)
            identifier = command[command.index("--test-id") + 1]
            if identifier == required:
                raise subprocess.CalledProcessError(1, command)
            return json.dumps({"testIdentifier": identifier, "testResult": "Passed",
                               "testRuns": [{"result": "Passed"}]})

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "existing.xcresult"
            bundle.mkdir()
            args = SimpleNamespace(network="mainnet", xcresult=bundle)
            with mock.patch.object(MODULE, "ROOT", root), \
                 mock.patch.object(MODULE, "parse_arguments", return_value=args), \
                 mock.patch.object(MODULE.subprocess, "check_output", side_effect=result), \
                 mock.patch.object(MODULE, "attachment") as attachment, \
                 mock.patch.object(MODULE, "verify_response") as verify:
                with self.assertRaises(subprocess.CalledProcessError):
                    MODULE.main()
            attachment.assert_not_called()
            verify.assert_not_called()
            self.assertEqual(list((root / "artifacts").rglob("*.json")), [])

    def test_response_verification_checks_fixture_integrity_then_selected_network(self):
        response = b"canonical response from XCTest"
        with tempfile.TemporaryDirectory() as temporary:
            artifact = Path(temporary) / "response.cbor"
            with mock.patch.object(MODULE.subprocess, "run") as run:
                MODULE.verify_response(response, artifact, "mainnet")

            self.assertEqual(artifact.read_bytes(), response)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[0], mock.call([
                "python3", str(MODULE.ROOT / "scripts/verify-native-vault-network-fixtures.py"),
            ], cwd=MODULE.ROOT, check=True))
            self.assertEqual(run.call_args_list[1], mock.call([
                "cargo", "run", "--locked", "-p", "vault-test-host", "--",
                "verify-vault-response", "--network", "mainnet", str(artifact),
            ], cwd=MODULE.ROOT, check=True))


if __name__ == "__main__":
    unittest.main()
