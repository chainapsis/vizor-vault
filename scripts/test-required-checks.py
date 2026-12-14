#!/usr/bin/env python3
"""Required-check results must describe execution, not only a parent exit."""
import importlib.util
from pathlib import Path
import unittest
import tempfile
import sys
import json
import subprocess

spec = importlib.util.spec_from_file_location("required_checks", Path(__file__).with_name("required-checks.py"))
checks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checks)


class RequiredOutcomes(unittest.TestCase):
    def test_silently_deleted_check_with_successful_parent_is_not_run(self):
        report = checks.build_report({"wire": {}, "name": {}}, {"wire": {"status": "PASSED"}})
        self.assertEqual(report["checks"]["name"]["status"], "NOT_RUN")
        self.assertEqual(report["notRunChecks"], ["name"])
        self.assertFalse(report["complete"])

    def test_executed_failing_check_is_failed_even_with_known_baseline(self):
        report = checks.build_report({"flutter": {}}, {"flutter": {"status": "FAILED", "exitCode": 1, "baselineEquivalent": True}})
        self.assertEqual(report["checks"]["flutter"]["status"], "FAILED")
        self.assertEqual(report["failedChecks"], ["flutter"])
        self.assertEqual(report["checks"]["flutter"]["exitCode"], 1)

    def test_failure_and_unreached_checks_are_reported_together(self):
        report = checks.build_report({"flutter": {}, "jvm": {}, "ios": {}},
                                     {"flutter": {"status": "FAILED", "exitCode": 1}})
        self.assertEqual(report["failedChecks"], ["flutter"])
        self.assertEqual(report["notRunChecks"], ["jvm", "ios"])
        self.assertFalse(report["complete"])

    def test_observed_nonzero_cannot_be_overridden_by_a_pass(self):
        report = checks.build_report({"native": {}},
                                     {"native": {"status": "PASSED", "exitCode": 65}})
        self.assertEqual(report["checks"]["native"]["status"], "FAILED")
        self.assertEqual(report["checks"]["native"]["exitCode"], 65)

    def test_required_coverage_gap_and_failed_collector_are_distinct(self):
        report = checks.build_report({"coverage": {}, "collector": {}}, {
            "coverage": {"status": "NOT_RUN", "reason": "missing_required_anchor"},
            "collector": {"status": "FAILED", "exitCode": 2},
        })
        self.assertEqual(report["failedChecks"], ["collector"])
        self.assertEqual(report["notRunChecks"], ["coverage"])

    def test_unselected_scope_is_visible_without_blocking_completeness(self):
        report = checks.build_report({"host": {}, "ios": {
            "required": False, "selectionReason": "no_native_contract_change"}},
            {"host": {"status": "PASSED", "exitCode": 0}})
        self.assertTrue(report["complete"])
        self.assertEqual(report["checks"]["ios"]["status"], "NOT_RUN")
        self.assertEqual(report["checks"]["ios"]["selectionReason"], "no_native_contract_change")

    def test_bad_status_and_unknown_check_are_not_accepted(self):
        for receipts in ({"host": {"status": "SKIPPED"}}, {"other": {"status": "PASSED"}}):
            with self.subTest(receipts=receipts), self.assertRaises(ValueError):
                checks.build_report({"host": {}}, receipts)

    def test_only_actual_required_passes_complete_the_report(self):
        report = checks.build_report({"one": {}, "two": {}}, {
            "one": {"status": "PASSED", "exitCode": 0},
            "two": {"status": "PASSED", "exitCode": 0},
        })
        self.assertTrue(report["complete"])
        self.assertEqual(report["failedChecks"], [])
        self.assertEqual(report["notRunChecks"], [])


class ExecutionReceipts(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-required-checks-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)

    def test_child_failure_preserves_exit_and_both_output_streams(self):
        receipt = checks.execute_step(self.directory, "example", [sys.executable, "-c",
            "import sys; print('out'); print('err', file=sys.stderr); sys.exit(7)"], self.directory)
        self.assertEqual(receipt["exitCode"], 7)
        self.assertEqual(receipt["status"], "FAILED")
        raw = (self.directory / receipt["log"]).read_text()
        self.assertIn("out", raw)
        self.assertIn("err", raw)
        self.assertEqual(checks.read_step(self.directory, "example")["exitCode"], 7)

    def test_deleted_call_is_not_a_pass_and_duplicate_call_is_refused(self):
        checks.execute_step(self.directory, "one", [sys.executable, "-c", "pass"], self.directory)
        with self.assertRaises(ValueError):
            checks.execute_step(self.directory, "one", [sys.executable, "-c", "pass"], self.directory)
        self.assertIsNone(checks.read_step(self.directory, "missing"))

    def test_started_without_completion_is_not_run(self):
        (self.directory / "one.started.json").write_text('{}')
        self.assertEqual(checks.read_step(self.directory, "one")["status"], "NOT_RUN")

    def test_changed_log_is_not_usable(self):
        receipt = checks.execute_step(self.directory, "one", [sys.executable, "-c", "pass"], self.directory)
        (self.directory / receipt["log"]).write_text("substituted")
        with self.assertRaises(ValueError):
            checks.read_step(self.directory, "one")

    def test_exit_zero_without_required_anchor_is_not_coverage(self):
        outcomes = [{"id": "suite/other", "status": "PASSED"}]
        result = checks.check_coverage(outcomes, ["suite/required"])
        self.assertEqual(result["status"], "NOT_RUN")
        self.assertEqual(result["missing"], ["suite/required"])

    def test_ignored_anchor_and_empty_test_selection_are_not_coverage(self):
        for outcomes in ([], [{"id": "suite/required", "status": "SKIPPED"}]):
            result = checks.check_coverage(outcomes, ["suite/required"])
            self.assertEqual(result["status"], "NOT_RUN")

    def test_required_assertion_failure_is_failed(self):
        result = checks.check_coverage([{"id": "suite/required", "status": "FAILED"}], ["suite/required"])
        self.assertEqual(result["status"], "FAILED")

    def test_registry_rejects_duplicate_ids_and_dangling_dependencies(self):
        for rows in ([{"id": "one"}, {"id": "one"}],
                     [{"id": "one", "prerequisites": ["missing"]}]):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                checks.validate_registry({"schema": 1, "checks": rows, "contracts": {}})

    def test_registry_removal_cannot_silently_relax_a_base_check(self):
        baseline = {"schema": 1, "contracts": {}, "checks": [{"id": "one", "lane": "host", "argv": ["true"]}]}
        head = {"schema": 1, "contracts": {}, "checks": []}
        self.assertEqual(checks.registry_delta(baseline, head)["removed"], ["one"])

    def test_real_registry_covers_current_check_entry_points(self):
        registry = checks.load_registry(Path(__file__).resolve().parents[1])
        rows = {row["id"]: row for row in registry["checks"]}
        self.assertEqual(rows["host.wire-protocol"]["argv"], ["cargo", "test", "--locked", "-p", "vault-protocol"])
        self.assertEqual(rows["host.name-boundary"]["argv"], ["python3", "-I", "-B", "scripts/test-account-qr-name-boundary.py"])
        self.assertEqual(rows["android.jvm.debug"]["format"], "junit")
        self.assertEqual(rows["android.jvm.e2e"]["format"], "junit")
        self.assertIn("-only-testing:RunnerTests", rows["ios.runner-tests"]["argv"])
        self.assertNotIn("-only-testing:SharedSpendTests", rows["ios.runner-tests"]["argv"])

    def test_command_filter_and_other_report_path_are_refused(self):
        argv = ["fvm", "flutter", "test", "--no-pub", "--file-reporter", "@flutter-reporter"]
        actual = argv[:-1] + ["json:" + str(self.directory / "flutter-events.jsonl")]
        self.assertTrue(checks.match_argv(argv, actual, self.directory, self.directory))
        self.assertFalse(checks.match_argv(argv, actual + ["--plain-name", "one"], self.directory, self.directory))
        self.assertFalse(checks.match_argv(argv, actual[:-1] + ["json:/old/events.jsonl"], self.directory, self.directory))

    def test_source_change_stops_a_later_step_and_run_directory_cannot_be_reused(self):
        root = self.directory / "repo"
        (root / "scripts").mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(root)], check=True)
        (root / "source.txt").write_text("before")
        (root / "scripts/required-checks.json").write_text(json.dumps({"schema": 1, "contracts": {}, "checks": [
            {"id": "one", "lane": "host", "cwd": ".", "argv": [sys.executable, "-c", "pass"]}]}))
        subprocess.run(["git", "add", "."], cwd=root, check=True)
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"], cwd=root, check=True)
        directory = self.directory / "run"
        checks.initialize(root, directory, "HEAD", "host")
        with self.assertRaises(ValueError):
            checks.initialize(root, directory, "HEAD", "host")
        (root / "source.txt").write_text("after")
        with self.assertRaisesRegex(ValueError, "source changed"):
            checks.run_registered(root, directory, "one", [sys.executable, "-c", "pass"], root)


if __name__ == "__main__":
    unittest.main(verbosity=2)
