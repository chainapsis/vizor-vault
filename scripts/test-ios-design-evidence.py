#!/usr/bin/env python3
"""Reject false native-design passes and unsafe recovery capture policies."""

import copy
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest


LANE = runpy.run_path(str(Path(__file__).with_name("verify-ios-design.py")))
REVISION = "1" * 40
SIMULATOR = "owned-simulator"


class NativeDesignEvidenceTests(unittest.TestCase):
    def setUp(self):
        counts = {"passedTests": 1, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
        device = {"deviceId": SIMULATOR, "platform": "iOS Simulator"}
        self.summary = {"result": "Passed", "totalTestCount": 1, **counts,
                        "devicesAndConfigurations": [{**counts, "device": device}]}
        self.tests = {"devices": [device], "testNodes": [{"nodeType": "Test Case",
                      "nodeIdentifier": LANE["CASES"]["recovery"], "result": "Passed"}]}

    def verify(self, summary=None, tests=None):
        LANE["verify_result"](summary or self.summary, tests or self.tests, SIMULATOR, "recovery")

    def test_only_exact_selected_case_can_pass(self):
        self.verify()
        for identifier in LANE["CASES"].values():
            if identifier == LANE["CASES"]["recovery"]:
                continue
            altered = copy.deepcopy(self.tests)
            altered["testNodes"][0]["nodeIdentifier"] = identifier
            with self.subTest(identifier=identifier), self.assertRaises(RuntimeError):
                self.verify(tests=altered)

    def test_failed_skipped_missing_and_boolean_counts_are_rejected(self):
        for field, value in (("failedTests", 1), ("skippedTests", 1), ("passedTests", True),
                             ("expectedFailures", 1), ("totalTestCount", True)):
            altered = copy.deepcopy(self.summary)
            altered[field] = value
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                self.verify(summary=altered)
        altered = copy.deepcopy(self.summary)
        del altered["devicesAndConfigurations"][0]["failedTests"]
        with self.assertRaises(RuntimeError):
            self.verify(summary=altered)

    def test_additional_test_or_wrong_device_is_rejected(self):
        altered = copy.deepcopy(self.tests)
        altered["testNodes"].append(copy.deepcopy(altered["testNodes"][0]))
        with self.assertRaises(RuntimeError):
            self.verify(tests=altered)
        for field, value in (("deviceId", "another-device"), ("platform", "iOS")):
            altered = copy.deepcopy(self.tests)
            altered["devices"][0][field] = value
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                self.verify(tests=altered)

    def test_recovery_cannot_keep_automatic_video_or_failure_screenshots(self):
        expected = LANE["policy"]("recovery")
        LANE["require_policy"](expected, "recovery")
        for key, value in (("PreferredScreenCaptureFormat", "video"),
                           ("SystemAttachmentLifetime", "deleteOnSuccess"),
                           ("SystemAttachmentLifetime", "keepAlways"),
                           ("UserAttachmentLifetime", "keepNever")):
            altered = {**expected, key: value}
            with self.subTest(key=key, value=value), self.assertRaises(RuntimeError):
                LANE["require_policy"](altered, "recovery")

    def test_entry_video_requires_explicit_format_and_preservation(self):
        expected = LANE["policy"]("persisted-entry")
        LANE["require_policy"](expected, "persisted-entry")
        for key in expected:
            altered = dict(expected)
            del altered[key]
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                LANE["require_policy"](altered, "persisted-entry")

    def test_manifest_scrubs_other_profiles_and_isolates_os_controller(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            original = folder / "original.xctestrun"
            stale = {key: "stale" for key in LANE["SCRUB"]}
            original.write_bytes(plistlib.dumps({"RunnerAppUITests": {
                "EnvironmentVariables": stale, "TestingEnvironmentVariables": stale,
                "UITargetAppEnvironmentVariables": stale,
                "UITargetAppCommandLineArguments": ["--seal-two-app-e2e", "stale"],
            }}))
            target = LANE["inject_manifest"](original, folder / "selected.xctestrun",
                                             "reduced-motion", REVISION, "owned-run")
            for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                env = target[key]
                self.assertEqual(env["SEAL_EXPECTED_SOURCE_REVISION"], REVISION)
                self.assertEqual(env["SEAL_MOTION_OS_SETTING"], "on")
                self.assertEqual(env["SEAL_MOTION_RUN_ID"], "owned-run")
                self.assertNotIn("SEAL_MOTION_RESTORE_ONLY", env)
                self.assertNotIn("SEAL_SIGNING_PROFILE", env)
                self.assertNotIn("SEAL_TWO_APP_NAMESPACE", env)
            self.assertEqual(target["UITargetAppCommandLineArguments"], [])
            self.assertTrue(set(LANE["SCRUB"]).isdisjoint(target["UITargetAppEnvironmentVariables"]))

    def os_observations(self):
        common = {"schema": "haze.system-reduce-motion.v1", "sourceRevision": REVISION,
                  "original": False, "switchLabel": "Reduce Motion"}
        return ({**common, "phase": "configured", "nativeBefore": False,
                 "nativeAfter": True, "requested": True},
                {**common, "phase": "restored", "nativeBefore": True,
                 "nativeAfter": False, "requested": False})

    def test_expected_setting_without_actual_native_readback_is_rejected(self):
        configured, restored = self.os_observations()
        LANE["require_os_observation"](configured, restored, "reduced-motion", REVISION)
        for value in (False, 1, "true", None):
            altered = {**configured, "nativeAfter": value}
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                LANE["require_os_observation"](altered, restored, "reduced-motion", REVISION)

    def test_unrestored_or_other_source_os_observation_is_rejected(self):
        configured, restored = self.os_observations()
        for key, value in (("nativeAfter", True), ("sourceRevision", "2" * 40),
                           ("original", True), ("phase", "configured")):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                LANE["require_os_observation"](configured, {**restored, key: value},
                                               "reduced-motion", REVISION)


if __name__ == "__main__":
    unittest.main()
