#!/usr/bin/env python3

import contextlib
import importlib.util
import io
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


def simulator_source_selectors():
    """Build a host test fixture from RunnerTests declarations, not execution evidence."""
    selectors = set()
    for path in sorted((MODULE.ROOT / "app/ios/RunnerTests").glob("*.swift")):
        suite = None
        for line in path.read_text().splitlines():
            # RunnerTests uses top-level XCTestCase classes and extensions.
            declaration = re.match(r"^(?:(?:final )?class (\w+): XCTestCase|extension (\w+Tests)\b)", line)
            if declaration:
                suite = declaration[1] or declaration[2]
            elif line.startswith("}"):
                suite = None
            method = re.match(r"^ +func (test\w+\(\))", line)
            if not method:
                continue
            if not suite:
                raise AssertionError(f"Unclassified test in {path.name}: {line}")
            identifier = f"{suite}/{method[1]}"
            # RecoveryTests.swift gates these behind VAULT_APP_E2E and
            # VAULT_NATIVE_POLISH_CAPTURE respectively, absent from ios-tests.
            if suite == "SetupBusyCaptureGateTests" or identifier == "RecoveryTests/testPolishRoundOneCredentialAvailability()":
                continue
            if identifier in selectors:
                raise AssertionError(f"Duplicate selector: {identifier}")
            selectors.add(identifier)
    return selectors


class IOSNativeVaultVerifierTests(unittest.TestCase):
    @staticmethod
    def skip_details(test_id=MODULE.CAPTURE_ONLY_TEST, reason=None):
        reason = reason or (
            MODULE.CAPTURE_ONLY_SKIP_REASON if test_id == MODULE.CAPTURE_ONLY_TEST
            else MODULE.DEVICE_FAILED_CLOSE_SKIP_REASON
        )
        return {
            "testIdentifier": test_id,
            "testResult": "Skipped",
            "testRuns": [{"result": "Skipped", "children": [{
                "nodeType": "Test Case Run", "result": "Skipped",
                "name": reason,
            }]}],
        }

    @staticmethod
    def passed_details(test_id):
        return {"testIdentifier": test_id, "testResult": "Passed",
                "testRuns": [{"result": "Passed"}]}

    @staticmethod
    def capture_skip_details():
        return IOSNativeVaultVerifierTests.skip_details(MODULE.CAPTURE_ONLY_TEST)

    @classmethod
    def details_output(cls, skipped_ids=()):
        skipped = set(skipped_ids)
        def output(command, **kwargs):
            test_id = command[command.index("--test-id") + 1]
            if test_id in skipped:
                return json.dumps(cls.skip_details(test_id))
            return json.dumps(cls.passed_details(test_id))
        return output

    def test_capture_skip_cannot_hide_a_failed_retry(self):
        details = self.capture_skip_details()
        details["testRuns"].append({"result": "Failed"})
        with mock.patch.object(MODULE.subprocess, "check_output", return_value=json.dumps(details)):
            with self.assertRaises(AssertionError):
                MODULE.verify_skip_policy({"skippedTests": 1}, Path("result"))

    def test_zero_skips_requires_no_catalog_lookup(self):
        with mock.patch.object(MODULE.subprocess, "check_output") as output:
            self.assertEqual(MODULE.verify_skip_policy({"skippedTests": 0}, Path("result")), [])
        output.assert_not_called()

    def test_only_exact_capture_skip_with_its_intentional_reason_is_allowed(self):
        with mock.patch.object(MODULE.subprocess, "check_output",
                                side_effect=self.details_output((MODULE.CAPTURE_ONLY_TEST,))) as output:
            self.assertEqual(MODULE.verify_skip_policy({"skippedTests": 1}, Path("result")),
                             [MODULE.CAPTURE_ONLY_TEST])
        self.assertEqual([call.args[0][-2] for call in output.call_args_list],
                         [MODULE.CAPTURE_ONLY_TEST, MODULE.DEVICE_FAILED_CLOSE_TEST])

    def test_exactly_the_two_intentional_skips_are_allowed_but_no_third(self):
        both = (MODULE.CAPTURE_ONLY_TEST, MODULE.DEVICE_FAILED_CLOSE_TEST)
        with mock.patch.object(MODULE.subprocess, "check_output",
                                side_effect=self.details_output(both)):
            self.assertEqual(MODULE.verify_skip_policy({"skippedTests": 2}, Path("result")),
                             list(both))
        for test_id, reason in (
            (MODULE.DEVICE_FAILED_CLOSE_TEST, "Test skipped - unexpected failure"),
            (MODULE.CAPTURE_ONLY_TEST, "Test skipped - unexpected failure"),
        ):
            details = self.skip_details(test_id, reason)
            def output(command, **kwargs):
                selected = command[command.index("--test-id") + 1]
                if selected == test_id:
                    return json.dumps(details)
                return json.dumps(self.skip_details(selected) if selected in both else
                                  self.passed_details(selected))
            with mock.patch.object(MODULE.subprocess, "check_output", side_effect=output):
                with self.assertRaises(AssertionError):
                    MODULE.verify_skip_policy({"skippedTests": 2}, Path("result"))
        with mock.patch.object(MODULE.subprocess, "check_output") as output:
            for count in [3, -1, True]:
                with self.subTest(count=count), self.assertRaises(AssertionError):
                    MODULE.verify_skip_policy({"skippedTests": count}, Path("result"))
        output.assert_not_called()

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

    @classmethod
    def setUpClass(cls):
        cls.selectors = simulator_source_selectors()

    def inventory(self):
        cases = [{"nodeType": "Test Case", "nodeIdentifier": name, "result": "Passed"}
                 for name in sorted(self.selectors)]
        summary = {"result": "Passed", "failedTests": 0, "expectedFailures": 0,
                   "skippedTests": 0, "passedTests": len(cases),
                   "devicesAndConfigurations": [{"device": {"platform": "iOS Simulator"}}]}
        return summary, {"testNodes": cases}

    def test_two_shards_require_disjoint_complete_inventory(self):
        summary, tree = self.inventory()
        a, b = [{"testNodes": tree["testNodes"][i::2]} for i in range(2)]
        self.assertEqual(MODULE.verify_test_inventory(summary, [a, b]),
                         MODULE.verify_test_inventory(summary, tree))
        with self.assertRaises(AssertionError):
            MODULE.verify_test_inventory(summary, [a, a])
        with self.assertRaises(AssertionError):
            MODULE.verify_test_inventory(summary, [b])

    def test_complete_current_inventory_passes(self):
        summary, tree = self.inventory()
        counts = MODULE.verify_test_inventory(summary, tree)
        self.assertEqual(set(counts), set(MODULE.MINIMUM_SUITE_PASSES))
        self.assertEqual({name for name in self.selectors if name.startswith("RecoveryTests/")},
                         set(MODULE.RECOVERY_TESTS))
        self.assertNotIn("SetupBusyCaptureGateTests", counts)
        self.assertNotIn("RecoveryTests/testPolishRoundOneCredentialAvailability()", self.selectors)
        self.assertNotIn("VaultTests/testSetupPrivateWork()", self.selectors)

    def test_required_suite_cases_cannot_be_replaced_by_unrelated_passes(self):
        suites = {"AppThemePreferencesTests", "PrivateWorkEffectsTests",
                  "PrivateWorkRootDrainTests", "WalletPresentationChannelTests"}
        for suite in sorted(suites):
            names = {name for name in self.selectors if name.startswith(suite + "/")}
            self.assertTrue(names, suite)
            self.assertEqual(MODULE.MINIMUM_SUITE_PASSES.get(suite), len(names))
            for omitted in sorted(names):
                summary, tree = self.inventory()
                row = next(row for row in tree["testNodes"] if row["nodeIdentifier"] == omitted)
                row["nodeIdentifier"] = suite + "/testUnrelatedPass()"
                with self.subTest(omitted=omitted), self.assertRaisesRegex(AssertionError, re.escape(omitted)):
                    MODULE.verify_test_inventory(summary, tree)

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
        suite = "RustCredentialUnlockTests"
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

    def test_tree_accepts_only_the_two_intentional_skips(self):
        summary, tree = self.inventory()
        summary["skippedTests"] = 1
        tree["testNodes"].append({"nodeType": "Test Case", "nodeIdentifier": MODULE.CAPTURE_ONLY_TEST, "result": "Skipped"})
        MODULE.verify_test_inventory(summary, tree)
        tree["testNodes"][-1]["nodeIdentifier"] = "RecoveryTests/testRequiredRecovery()"
        with self.assertRaises(AssertionError):
            MODULE.verify_test_inventory(summary, tree)
        summary, tree = self.inventory()
        summary["skippedTests"] = 2
        summary["passedTests"] -= 1
        tree["testNodes"] = [row for row in tree["testNodes"]
                             if row["nodeIdentifier"] != MODULE.DEVICE_FAILED_CLOSE_TEST]
        tree["testNodes"].extend([
            {"nodeType": "Test Case", "nodeIdentifier": MODULE.CAPTURE_ONLY_TEST, "result": "Skipped"},
            {"nodeType": "Test Case", "nodeIdentifier": MODULE.DEVICE_FAILED_CLOSE_TEST, "result": "Skipped"},
        ])
        MODULE.verify_test_inventory(summary, tree)
        tree["testNodes"].append({"nodeType": "Test Case", "nodeIdentifier": "RecoveryTests/testThirdSkip()", "result": "Skipped"})
        summary["skippedTests"] = 3
        with self.assertRaises(AssertionError):
            MODULE.verify_test_inventory(summary, tree)

    def test_pairing_selector_exists_and_emits_the_required_evidence(self):
        script = SCRIPT.with_name("verify-ios-pairing-qr.swift").read_text()
        selector = re.search(r'private let requiredTest\s*=\s*"VaultTests/([^"()]+)\(\)"', script)
        self.assertIsNotNone(selector)
        self.assertIn(f"VaultTests/{selector[1]}()", MODULE.NATIVE_WORK_TESTS)
        source = (MODULE.ROOT / "app/ios/RunnerTests/VaultTests.swift").read_text()
        body = source.split(f"func {selector[1]}(", 1)[1].split("\n  func ", 1)[0]
        self.assertIn('"native-pairing-qr-evidence.bin"', body)

    def test_every_required_selector_exists_in_the_current_test_sources(self):
        self.assertFalse(set(MODULE.REQUIRED_TESTS) - self.selectors)
        self.assertIn("SharedSpendTests/testSigningRoundCancellationRetainsFrozenReviewForFreshRetry()", MODULE.REQUIRED_TESTS)
        self.assertIn("SharedSpendTests/testRustCoinRoundForwardsBothTexMembers()", MODULE.REQUIRED_TESTS)
        self.assertNotIn("VaultTests/testActualNativeSigningRetainsResponseUntilExplicitDiscard()", MODULE.REQUIRED_TESTS)
        self.assertIn("SharedSpendTests/testIndependentReviewRequiresCorrelationFacts()", MODULE.REQUIRED_TESTS)
        self.assertNotIn("SharedSpendTests/testSigningRoundReviewByteLimitAlsoBoundsVotingMembers()", MODULE.REQUIRED_TESTS)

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
            with contextlib.redirect_stdout(io.StringIO()):
                MODULE.main()

    def test_missing_native_case_cannot_publish_partial_pass_reports(self):
        summary, tree = self.inventory()
        tree["testNodes"] = [row for row in tree["testNodes"]
                             if row["nodeIdentifier"] != MODULE.REQUIRED_TESTS[0]]
        summary["passedTests"] -= 1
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
                self.assertEqual(report["original_pczt_verification"], "separate mandatory signing-UI gate, ten exact executions")
                self.assertNotIn("response_sha256", report)

    def test_response_verification_checks_fixture_integrity_then_selected_network(self):
        response = b"canonical response from XCTest"
        with tempfile.TemporaryDirectory() as temporary:
            artifact = Path(temporary) / "response.pb"
            with mock.patch.object(MODULE.subprocess, "run") as run:
                MODULE.verify_response(response, artifact, "mainnet")

            self.assertEqual(artifact.read_bytes(), response)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[0], mock.call([
                "python3", str(MODULE.ROOT / "scripts/verify-native-vault-network-fixtures.py"),
            ], cwd=MODULE.ROOT, check=True))
            self.assertEqual(run.call_args_list[1], mock.call([
                "cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
                "verify-vault-response", "--network", "mainnet", str(artifact),
            ], cwd=MODULE.ROOT, check=True))


if __name__ == "__main__":
    unittest.main()
