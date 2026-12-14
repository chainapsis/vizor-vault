#!/usr/bin/env python3
"""Required-check results must describe execution, not only a parent exit."""
import importlib.util
from pathlib import Path
import unittest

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


if __name__ == "__main__":
    unittest.main(verbosity=2)
