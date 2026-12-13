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


if __name__ == "__main__":
    unittest.main(verbosity=2)
