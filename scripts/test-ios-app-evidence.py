#!/usr/bin/env python3
"""Reject unrelated, skipped or ambiguously typed app test evidence."""
import copy
from pathlib import Path
import runpy
import unittest

LANE = runpy.run_path(str(Path(__file__).with_name("verify-ios-app.py")))


class AppEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.device = {"deviceId": "owned-simulator", "platform": "iOS Simulator"}
        self.counts = {"passedTests": 1, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
        self.summary = {**self.counts, "result": "Passed", "totalTestCount": 1,
                        "devicesAndConfigurations": [{**self.counts, "device": self.device}]}
        self.case = {"nodeType": "Test Case", "nodeIdentifier": LANE["REQUIRED_TEST"], "result": "Passed"}
        self.tests = {"devices": [self.device], "testNodes": [{"nodeType": "Test Plan", "children": [self.case]}]}

    def verify(self, summary=None, tests=None):
        LANE["verify_test_result"](summary or self.summary, tests or self.tests, "owned-simulator")

    def test_exact_pass(self):
        self.verify()

    def test_different_or_additional_test_is_rejected(self):
        for mutation in ("different", "additional", "skipped", "missing"):
            with self.subTest(mutation=mutation):
                tests = copy.deepcopy(self.tests)
                cases = tests["testNodes"][0]["children"]
                if mutation == "different":
                    cases[0]["nodeIdentifier"] = "UnrelatedTests/testSmoke()"
                elif mutation == "additional":
                    cases.append(copy.deepcopy(self.case))
                elif mutation == "skipped":
                    cases[0]["result"] = "Skipped"
                else:
                    cases.clear()
                with self.assertRaises(RuntimeError):
                    self.verify(tests=tests)

    def test_other_device_or_platform_is_rejected(self):
        for field, value in (("deviceId", "user-device"), ("platform", "iOS")):
            for surface in ("summary", "tests"):
                with self.subTest(field=field, surface=surface):
                    summary, tests = copy.deepcopy((self.summary, self.tests))
                    device = summary["devicesAndConfigurations"][0]["device"] if surface == "summary" else tests["devices"][0]
                    device[field] = value
                    with self.assertRaises(RuntimeError):
                        self.verify(summary, tests)

    def test_failed_skipped_missing_or_boolean_count_is_rejected(self):
        for key, value in (("failedTests", 1), ("skippedTests", 1), ("expectedFailures", 1), ("passedTests", 0), ("passedTests", True)):
            for surface in ("summary", "device"):
                with self.subTest(key=key, value=value, surface=surface):
                    summary = copy.deepcopy(self.summary)
                    record = summary if surface == "summary" else summary["devicesAndConfigurations"][0]
                    record[key] = value
                    with self.assertRaises(RuntimeError):
                        self.verify(summary=summary)

    def test_wrong_or_boolean_custody_counts_are_rejected_before_capture_verification(self):
        evidence = {"schema": "seal.ios-app-review.v1", "captures": [], "nativeCreations": True,
                    "protectedReads": 5, "cameraAuthorization": 3}
        for key, value in (("nativeCreations", True), ("nativeCreations", 0),
                           ("protectedReads", True), ("protectedReads", 4), ("protectedReads", 6),
                           ("cameraAuthorization", True), ("cameraAuthorization", 0)):
            invalid = {**evidence, "nativeCreations": 1, key: value}
            with self.subTest(key=key, value=value), self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](invalid)


if __name__ == "__main__":
    unittest.main()
