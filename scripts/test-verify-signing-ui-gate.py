#!/usr/bin/env python3
"""Host regressions for the fail-closed signing UI execution gate."""
from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import runpy
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
GATE = runpy.run_path(str(ROOT / "scripts/verify-signing-ui-gate.py"))
GateError = GATE["GateError"]


class SigningUiGateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        _, cls.cases = GATE["load_manifest"](ROOT / "scripts/signing-ui-cases.json")
        cls.case = cls.cases["ios-ordinary-completion"]
        cls.invocation = cls.case["invocations"][0]

    def setUp(self):
        self.identity = {"head": "1" * 40, "tree": "2" * 40,
                         "filesSha256": "3" * 64, "dirty": False}
        self.result = {
            "schema": "vizor.signing-ui-result.v1", "caseId": self.case["id"],
            "invocationId": self.invocation["id"], "platform": self.case["platform"],
            "flow": self.case["flow"], "testId": self.invocation["testId"],
            "source": copy.deepcopy(self.identity),
            "build": {"source": copy.deepcopy(self.identity), "appSha256": "4" * 64,
                      "testArtifactSha256": "5" * 64},
            "execution": {
                "phase": "ui-test", "selectedTestId": self.invocation["testId"],
                "result": "Passed", "counts": {
                    "total": 1, "executed": 1, "passed": 1, "failed": 0,
                    "skipped": 0, "notRun": 0, "expectedFailures": 0,
                },
            },
            "completion": {"observed": True, "label": self.invocation["completion"],
                           "evidenceSha256": "6" * 64},
            "originalPczt": {"required": True, "verified": True,
                             "verifier": "existing-original-pczt-verifier",
                             "receiptSha256": "7" * 64},
        }

    def assert_result_fails(self, mutate):
        result = copy.deepcopy(self.result)
        mutate(result)
        with self.assertRaises(GateError):
            GATE["validate_result"](result, self.case, self.invocation, self.identity)

    def test_manifest_has_six_semantic_cases_and_eight_invocations(self):
        self.assertEqual(set(self.cases), GATE["CASE_IDS"])
        self.assertEqual(sum(len(case["invocations"]) for case in self.cases.values()), 8)
        for platform in ("android", "ios"):
            ids = {item["id"] for item in self.cases[f"{platform}-voting-completion"]["invocations"]}
            self.assertEqual(ids, {"voting-single", "voting-multi"})

    def test_missing_ios_batch_is_explicit(self):
        missing = self.cases["ios-batch-completion"]
        self.assertIs(missing["implemented"], False)
        self.assertIn("final response visible", missing["blocker"])
        self.assertEqual(missing["invocations"][0]["id"], "continuation")

    def test_valid_exact_result_passes(self):
        GATE["validate_result"](self.result, self.case, self.invocation, self.identity)

    def test_wrong_source_and_build_binding_fail(self):
        self.assert_result_fails(lambda result: result["source"].update(head="8" * 40))
        self.assert_result_fails(lambda result: result["build"]["source"].update(tree="9" * 40))

    def test_wrong_id_and_build_only_result_fail(self):
        self.assert_result_fails(lambda result: result.update(invocationId="other"))
        self.assert_result_fails(lambda result: result["execution"].update(selectedTestId="RunnerTests/meta"))
        self.assert_result_fails(lambda result: result["execution"].update(phase="build"))

    def test_missing_skipped_not_run_and_failed_stats_fail(self):
        for field in ("skipped", "notRun", "failed"):
            def mutate(result, field=field):
                result["execution"]["counts"].update({field: 1, "passed": 0})
            self.assert_result_fails(mutate)
        self.assert_result_fails(lambda result: result["execution"]["counts"].update(total=0, executed=0, passed=0))
        self.assert_result_fails(lambda result: result["execution"].update(result="Failed"))

    def test_expected_failure_completion_and_pczt_fail_closed(self):
        self.assert_result_fails(lambda result: result["execution"]["counts"].update(expectedFailures=1, passed=0))
        self.assert_result_fails(lambda result: result["completion"].update(observed=False))
        self.assert_result_fails(lambda result: result["originalPczt"].update(verified=False))

    def test_build_command_must_compile_both_artifacts(self):
        exact = ["xcodebuild", "-scheme", "RunnerAppE2E", "build-for-testing"]
        GATE["validate_build_command"](exact, self.case)
        with self.assertRaises(GateError):
            GATE["validate_build_command"](["xcodebuild", "build"], self.case)
        with self.assertRaises(GateError):
            GATE["validate_build_command"](exact + ["-only-testing:RunnerTests"], self.case)

    def test_wrong_or_broad_ios_commands_fail(self):
        exact = ["xcodebuild", "test-without-building", "-only-testing:" + self.invocation["testId"]]
        GATE["validate_test_command"](exact, self.case, self.invocation)
        with self.assertRaises(GateError):
            GATE["validate_test_command"](["xcodebuild", "build-for-testing"], self.case, self.invocation)
        with self.assertRaises(GateError):
            GATE["validate_test_command"](exact + ["-only-testing:RunnerTests"], self.case, self.invocation)

    def test_android_commands_require_exact_profiles_and_both_voting_modes(self):
        case = self.cases["android-voting-completion"]
        for invocation in case["invocations"]:
            exact = ["adb", "shell", "am", "instrument", "-w", "-e", "lane", "signing-round",
                     "-e", "signingRoundProfile", invocation["id"], invocation["testId"]]
            GATE["validate_test_command"](exact, case, invocation)
            with self.assertRaises(GateError):
                GATE["validate_test_command"](exact[:-1] + ["other.test/OtherInstrumentation"], case, invocation)

    def test_nonzero_build_and_test_execution_records_fail(self):
        for label in ("build", "test"):
            with self.assertRaises(GateError):
                GATE["validate_execution_record"](
                    {"exitCode": 1, "startedNs": 1, "finishedNs": 2}, label)

    def test_receipt_rejects_missing_second_voting_invocation(self):
        case = self.cases["ios-voting-completion"]
        receipt = {
            "schema": "vizor.signing-ui-execution-receipt.v1", "caseId": case["id"],
            "source": self.identity, "manifestSha256": "8" * 64,
            "build": {"command": ["xcodebuild", "build-for-testing"], "exitCode": 0,
                      "startedNs": 1, "finishedNs": 2},
            "invocations": [],
        }
        with self.assertRaises(GateError):
            GATE["validate_receipt"](receipt, case, "8" * 64, self.identity)

    def test_manifest_rejects_a_missing_case(self):
        manifest = json.loads((ROOT / "scripts/signing-ui-cases.json").read_text())
        manifest["cases"].pop()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "manifest.json"
            path.write_text(json.dumps(manifest))
            with self.assertRaises(GateError):
                GATE["load_manifest"](path)


if __name__ == "__main__":
    unittest.main()
