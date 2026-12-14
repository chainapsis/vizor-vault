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
    @staticmethod
    def capture_skip_details():
        return {
            "testIdentifier": MODULE.CAPTURE_ONLY_TEST,
            "testResult": "Skipped",
            "testRuns": [{"result": "Skipped", "children": [{
                "nodeType": "Test Case Run", "result": "Skipped",
                "name": MODULE.CAPTURE_ONLY_SKIP_REASON,
            }]}],
        }

    def test_zero_skips_requires_no_catalog_lookup(self):
        with mock.patch.object(MODULE.subprocess, "check_output") as output:
            self.assertEqual(MODULE.verify_skip_policy({"skippedTests": 0}, Path("result")), [])
        output.assert_not_called()

    def test_only_exact_capture_skip_with_its_intentional_reason_is_allowed(self):
        with mock.patch.object(MODULE.subprocess, "check_output", return_value=json.dumps(self.capture_skip_details())) as output:
            self.assertEqual(MODULE.verify_skip_policy({"skippedTests": 1}, Path("result")), [MODULE.CAPTURE_ONLY_TEST])
        self.assertEqual(output.call_args.args[0][-2:], [MODULE.CAPTURE_ONLY_TEST, "--compact"])

    def test_other_skips_and_inconsistent_capture_results_fail_closed(self):
        for field, value in [("testIdentifier", "VaultTests/testAnotherTest()"), ("testResult", "Passed"), ("testRuns", [])]:
            with self.subTest(field=field):
                details = self.capture_skip_details(); details[field] = value
                with mock.patch.object(MODULE.subprocess, "check_output", return_value=json.dumps(details)):
                    with self.assertRaises(AssertionError):
                        MODULE.verify_skip_policy({"skippedTests": 1}, Path("result"))
        details = self.capture_skip_details()
        details["testRuns"][0]["children"][0]["name"] = "Test skipped - unexpected failure"
        with mock.patch.object(MODULE.subprocess, "check_output", return_value=json.dumps(details)):
            with self.assertRaises(AssertionError):
                MODULE.verify_skip_policy({"skippedTests": 1}, Path("result"))

    def test_multiple_skips_are_rejected_even_if_the_catalog_is_one_of_them(self):
        with mock.patch.object(MODULE.subprocess, "check_output") as output:
            for count in [2, 3, -1, True]:
                with self.subTest(count=count), self.assertRaises(AssertionError):
                    MODULE.verify_skip_policy({"skippedTests": count}, Path("result"))
        output.assert_not_called()

    def test_missing_capture_result_cannot_excuse_a_skipped_required_test(self):
        with mock.patch.object(MODULE.subprocess, "check_output", side_effect=subprocess.CalledProcessError(1, ["xcrun"])):
            with self.assertRaises(subprocess.CalledProcessError):
                MODULE.verify_skip_policy({"skippedTests": 1}, Path("result"))

    def test_cli_defaults_to_cold_mainnet_and_preserves_explicit_testnet(self):
        self.assertEqual(MODULE.parse_arguments(["result.xcresult"]).network, "mainnet")
        self.assertFalse(MODULE.parse_arguments(["result.xcresult"]).expect_no_recovery_design_attachments)
        self.assertTrue(MODULE.parse_arguments([
            "--expect-no-recovery-design-attachments", "result.xcresult",
        ]).expect_no_recovery_design_attachments)
        self.assertEqual(MODULE.parse_arguments([
            "--network", "testnet", "result.xcresult",
        ]).network, "testnet")

    def test_disabled_recovery_capture_accepts_only_empty_attachment_manifests(self):
        for manifest in [[], [{"testIdentifier": MODULE.RECOVERY_DESIGN_TEST, "attachments": []}]]:
            def export(command, **kwargs):
                destination = Path(command[command.index("--output-path") + 1])
                destination.mkdir()
                (destination / "manifest.json").write_text(json.dumps(manifest))
                self.assertNotIn("--filter", command)
                self.assertEqual(command[command.index("--test-id") + 1], MODULE.RECOVERY_DESIGN_TEST)
            with self.subTest(manifest=manifest), mock.patch.object(MODULE.subprocess, "run", side_effect=export):
                self.assertEqual(MODULE.verify_no_recovery_design_attachments(Path("result")), 0)

    def test_disabled_recovery_capture_rejects_retained_or_unrelated_attachments(self):
        for manifest in [
            [{"testIdentifier": MODULE.RECOVERY_DESIGN_TEST, "attachments": [{"exportedFileName": "public.png"}]}],
            [{"testIdentifier": MODULE.RECOVERY_DESIGN_TEST, "attachments": [{"exportedFileName": "public.json"}]}],
            [{"testIdentifier": "RecoveryTests/testOther()", "attachments": []}],
            [{"testIdentifier": MODULE.RECOVERY_DESIGN_TEST, "attachments": []}] * 2,
            {},
        ]:
            def export(command, **kwargs):
                destination = Path(command[command.index("--output-path") + 1])
                destination.mkdir()
                (destination / "manifest.json").write_text(json.dumps(manifest))
            with self.subTest(manifest=manifest), mock.patch.object(MODULE.subprocess, "run", side_effect=export):
                with self.assertRaises(AssertionError):
                    MODULE.verify_no_recovery_design_attachments(Path("result"))

    @staticmethod
    def inventory():
        cases = {name: {"nodeType": "Test Case", "nodeIdentifier": name, "result": "Passed"}
                 for name in MODULE.REQUIRED_TESTS}
        for suite, minimum in MODULE.MINIMUM_SUITE_PASSES.items():
            count = sum(name.startswith(suite + "/") for name in cases)
            for index in range(max(0, minimum - count)):
                name = f"{suite}/testPublicInventoryFiller{index}()"
                cases[name] = {"nodeType": "Test Case", "nodeIdentifier": name, "result": "Passed"}
        summary = {"result": "Passed", "failedTests": 0, "expectedFailures": 0,
                   "skippedTests": 0, "passedTests": len(cases),
                   "devicesAndConfigurations": [{"device": {"platform": "iOS Simulator"}}]}
        return summary, {"testNodes": list(cases.values())}

    def test_complete_current_inventory_passes(self):
        summary, tree = self.inventory()
        counts = MODULE.verify_test_inventory(summary, tree)
        self.assertEqual(counts, MODULE.MINIMUM_SUITE_PASSES)
        self.assertEqual(counts["RecoveryTests"], len(MODULE.RECOVERY_TESTS))

    def test_prepared_receive_and_account_choices_are_required_without_the_removed_preference(self):
        self.assertNotIn("PqTransparentSigningPreferenceTests", MODULE.MINIMUM_SUITE_PASSES)
        for omitted in MODULE.PQ_DISCLOSURE_TESTS:
            summary, tree = self.inventory()
            tree["testNodes"] = [row for row in tree["testNodes"]
                                 if row["nodeIdentifier"] != omitted]
            suite = omitted.split("/", 1)[0]
            tree["testNodes"].append({
                "nodeType": "Test Case", "result": "Passed",
                "nodeIdentifier": suite + "/testUnrelatedDisclosurePass()",
            })
            with self.subTest(omitted=omitted), self.assertRaisesRegex(
                    AssertionError, "missing or unpassed required native test"):
                MODULE.verify_test_inventory(summary, tree)

    def test_every_required_recovery_case_resists_unrelated_pass_substitution(self):
        for omitted in MODULE.RECOVERY_TESTS + MODULE.SETUP_FLOW_TESTS:
            summary, tree = self.inventory()
            tree["testNodes"] = [row for row in tree["testNodes"]
                                 if row["nodeIdentifier"] != omitted]
            tree["testNodes"].append({
                "nodeType": "Test Case",
                "nodeIdentifier": "RecoveryTests/testUnrelatedPublicRecoveryPass()",
                "result": "Passed",
            })
            # The pass count and suite floor still match; the exact case is mandatory.
            with self.subTest(omitted=omitted), self.assertRaisesRegex(
                    AssertionError, "missing or unpassed required native test"):
                MODULE.verify_test_inventory(summary, tree)

    def test_partial_suite_cannot_pass_even_when_every_critical_selector_passes(self):
        summary, tree = self.inventory()
        suite = "OneTimeAddressVerificationPreferenceTests"
        tree["testNodes"] = [row for row in tree["testNodes"] if not row["nodeIdentifier"].startswith(suite + "/")]
        summary["passedTests"] = len(tree["testNodes"])
        with self.assertRaisesRegex(AssertionError, "partial native suite"):
            MODULE.verify_test_inventory(summary, tree)

    def test_independent_request_anchors_require_the_exact_native_cases(self):
        registry = (MODULE.ROOT / "scripts/required-checks.json").read_text()
        lane = next(row for row in json.loads(registry)["checks"] if row["id"] == "ios.runner-tests")
        anchors = set(lane["anchorSuffixes"])
        self.assertTrue(anchors <= set(MODULE.SIGNING_TESTS))
        self.assertTrue({
            "SharedSpendTests/testActualIndependentBatchAdapterMutations()",
            "SharedSpendTests/testIndependentNativeReviewBundleMatchesPinnedManifest()",
            "SharedSpendTests/testIndependentNativePaymentsOnSelectedMainnet()",
            "VaultTests/testIndependentNativePaymentsOnSelectedTestnet()",
        } <= anchors)
        for omitted in anchors:
            summary, tree = self.inventory()
            row = next(row for row in tree["testNodes"] if row["nodeIdentifier"] == omitted)
            row["nodeIdentifier"] = omitted.split("/")[0] + "/testUnrelatedPassingRequest()"
            with self.subTest(omitted=omitted), self.assertRaisesRegex(AssertionError, "required native test"):
                MODULE.verify_test_inventory(summary, tree)

    def test_missing_required_round_and_recovery_cases_fail_closed(self):
        for name in [MODULE.SIGNING_TESTS[0], MODULE.RECOVERY_TESTS[0], MODULE.ADDRESS_TESTS[0],
                     "VaultTests/testRetirementChannelRefusesLiveTypedReviewWithoutClearingIt()"]:
            summary, tree = self.inventory()
            tree["testNodes"] = [row for row in tree["testNodes"] if row["nodeIdentifier"] != name]
            summary["passedTests"] -= 1
            with self.subTest(name=name), self.assertRaisesRegex(AssertionError, "required native test"):
                MODULE.verify_test_inventory(summary, tree)

    def test_duplicate_failed_or_mismatched_count_cannot_pass(self):
        summary, tree = self.inventory()
        duplicate = {"testNodes": tree["testNodes"] + [tree["testNodes"][0]]}
        with self.assertRaises(AssertionError):
            MODULE.verify_test_inventory(summary, duplicate)
        for value in [True, 0, summary["passedTests"] + 1]:
            with self.subTest(value=value), self.assertRaises(AssertionError):
                MODULE.verify_test_inventory({**summary, "passedTests": value}, tree)
        for status in ["Failed", "Expected Failure", "Unknown"]:
            summary, tree = self.inventory(); tree["testNodes"][0]["result"] = status
            with self.subTest(status=status), self.assertRaises(AssertionError):
                MODULE.verify_test_inventory(summary, tree)

    def test_tree_accepts_only_the_exact_capture_catalog_skip(self):
        summary, tree = self.inventory()
        summary["skippedTests"] = 1
        tree["testNodes"].append({"nodeType": "Test Case", "nodeIdentifier": MODULE.CAPTURE_ONLY_TEST, "result": "Skipped"})
        MODULE.verify_test_inventory(summary, tree)
        tree["testNodes"][-1]["nodeIdentifier"] = "RecoveryTests/testRequiredRecovery()"
        with self.assertRaises(AssertionError):
            MODULE.verify_test_inventory(summary, tree)

    def test_pairing_selector_exists_and_emits_the_required_evidence(self):
        script = SCRIPT.with_name("verify-ios-pairing-qr.swift").read_text()
        selector = re.search(r'private let requiredTest\s*=\s*"VaultTests/([^"()]+)\(\)"', script)
        self.assertIsNotNone(selector)
        self.assertIn(f"VaultTests/{selector[1]}()", MODULE.NATIVE_WORK_TESTS)
        source = (MODULE.ROOT / "app/ios/RunnerTests/VaultTests.swift").read_text()
        body = source.split(f"func {selector[1]}(", 1)[1].split("\n  func ", 1)[0]
        self.assertIn('"native-pairing-qr-evidence.json"', body)

    def test_every_required_selector_exists_in_the_current_test_sources(self):
        aliases = {"ScanPreviewPresentationTests": "UnifiedScanTests", "QrCameraTeardownTests": "VaultTests",
                   "WordDisplayTests": "CredentialChannelTests", "QuizDisplayTests": "CredentialChannelTests"}
        for identifier in MODULE.REQUIRED_TESTS:
            suite, selector = identifier.removesuffix("()").split("/", 1)
            path = MODULE.ROOT / "app/ios/RunnerTests" / (aliases.get(suite, suite) + ".swift")
            self.assertIsNotNone(re.search(rf"\bfunc\s+{re.escape(selector)}\s*\(", path.read_text()), identifier)
        self.assertIn("VaultTests/testRetiredFlatBridgeCommandsCannotAcquireAResetOwner()", MODULE.REQUIRED_TESTS)
        self.assertIn("SharedSpendTests/testSigningRoundCancellationRetainsFrozenReviewForFreshRetry()", MODULE.REQUIRED_TESTS)
        self.assertIn("SharedSpendTests/testRustPqReviewsHaveOneClosedRoundAndUseTheBoundTotalForPIN()", MODULE.REQUIRED_TESTS)
        self.assertNotIn("VaultTests/testActualNativeSigningRetainsResponseUntilExplicitDiscard()", MODULE.REQUIRED_TESTS)

    def _run_main(self, root, summary, tree, *, bad_run=False, changed=False):
        source = {"commit": "public-commit", "tree": "public-tree", "dirty": ""}
        def result(command, **kwargs):
            if "summary" in command: return json.dumps(summary)
            if "tests" in command: return json.dumps(tree)
            identifier = command[command.index("--test-id") + 1]
            runs = [{"result": "Passed"}]
            if bad_run: runs += [{"result": "Failed"}]
            return json.dumps({"testIdentifier": identifier, "testResult": "Passed", "testRuns": runs})
        with mock.patch.object(MODULE, "ROOT", root), \
             mock.patch.object(MODULE, "parse_arguments", return_value=SimpleNamespace(
                 network="mainnet", xcresult=root, expect_no_recovery_design_attachments=False)), \
             mock.patch.object(MODULE, "source_identity", side_effect=[source, {**source, "tree": "changed"} if changed else source]), \
             mock.patch.object(MODULE.subprocess, "check_output", side_effect=result):
            MODULE.main()

    def test_missing_native_case_cannot_publish_partial_pass_reports(self):
        summary, tree = self.inventory()
        tree["testNodes"] = tree["testNodes"][1:]; summary["passedTests"] -= 1
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with self.assertRaises(AssertionError): self._run_main(root, summary, tree)
            self.assertEqual(list(root.rglob("*.json")), [])

    def test_failed_prior_run_and_source_drift_cannot_publish_reports(self):
        for bad_run, changed in [(True, False), (False, True)]:
            summary, tree = self.inventory()
            with tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                with self.subTest(bad_run=bad_run, changed=changed), self.assertRaises(AssertionError):
                    self._run_main(root, summary, tree, bad_run=bad_run, changed=changed)
                self.assertEqual(list(root.rglob("*.json")), [])

    def test_current_reports_do_not_claim_retired_flat_response_or_capture_evidence(self):
        summary, tree = self.inventory()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with mock.patch.object(MODULE, "attachment") as attachment, mock.patch.object(MODULE, "verify_response") as response:
                self._run_main(root, summary, tree)
            attachment.assert_not_called(); response.assert_not_called()
            reports = list(root.rglob("*.json")); self.assertEqual(len(reports), 3)
            for path in reports:
                report = json.loads(path.read_text())
                self.assertEqual(report["original_pczt_verification"], "separate mandatory signing-UI gate, eight exact executions")
                self.assertNotIn("response_sha256", report)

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
