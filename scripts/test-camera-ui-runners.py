#!/usr/bin/env python3
"""Host tests for the camera UI device lock protocol (no device or simulator)."""
from __future__ import annotations

from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]


def load_script(name: str):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_").replace(".py", ""), ROOT / "scripts" / name)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run_main(module, argv: list[str]):
    stdout, stderr = io.StringIO(), io.StringIO()
    previous = sys.argv
    sys.argv = argv
    result = None
    error: BaseException | None = None
    try:
        with redirect_stdout(stdout), redirect_stderr(stderr):
            try:
                result = module.main()
            except BaseException as caught:
                error = caught
    finally:
        sys.argv = previous
    return result, stdout.getvalue(), stderr.getvalue(), error


def lock_pattern(name: str) -> re.Pattern[str]:
    return re.compile(rf"^pid {os.getpid()} 123456789 {re.escape(name)} \d\d:\d\d:\d\d\n$")


class CameraUIRunnerLockTests(unittest.TestCase):
    def setUp(self):
        self.android = load_script("camera-ui-android.py")
        self.ios = load_script("camera-ui-ios.py")

    def test_android_matching_apks_are_verified_once(self):
        signing = {"matches_installation": mock.Mock(return_value=True),
                   "installed_apk": mock.Mock()}
        with mock.patch.object(self.android.runpy, "run_path", return_value=signing):
            self.android.install(Path("adb"), "emulator-5584", Path("app"), Path("test"), None)
        signing["matches_installation"].assert_called_once()
        signing["installed_apk"].assert_not_called()

    def test_android_foreign_lock_unchanged_and_no_case_runs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            lock = root / "vault-ui-test.lock"
            foreign = b"pid 424242 deadbeef0 gate-ui 12:34:56\n"
            lock.write_bytes(foreign)
            before = lock.stat()
            apk = root / "stub.apk"
            apk.write_bytes(b"stub apk")
            module = self.android
            with mock.patch.object(module, "LOCK_DIR", root), \
                 mock.patch.object(module, "LOCK_TIMEOUT_SECONDS", 0.05), \
                 mock.patch.object(module, "git_head", return_value="123456789"), \
                 mock.patch.object(module, "run_build", side_effect=AssertionError("build ran")), \
                 mock.patch.object(module, "find_adb", side_effect=AssertionError("device touched")), \
                 mock.patch.object(module, "run_case", side_effect=AssertionError("case ran")):
                result, stdout, stderr, error = run_main(module, [
                    "camera-ui-android.py", "--serial", "emulator-5584",
                    "--output", str(root / "out"), "--app-apk", str(apk), "--test-apk", str(apk),
                ])
            self.assertIsNone(error)
            self.assertEqual(result, 1)
            self.assertEqual(lock.read_bytes(), foreign)
            after = lock.stat()
            self.assertEqual((before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns))
            self.assertEqual(stdout.splitlines(), [f"NOT_RUN {case}" for case in module.CASES])
            self.assertIn("lock wait timed out", stderr)

    def test_android_own_lock_removed_after_success_failure_and_exception(self):
        module = self.android
        for outcome in ("success", "failure", "exception"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                lock = root / "vault-ui-test.lock"
                apk = root / "stub.apk"
                apk.write_bytes(b"stub apk")
                observed: list[str] = []

                def fake_case(_adb, _serial, case, _output):
                    observed.append(lock.read_text())
                    if outcome == "exception":
                        raise RuntimeError("case exploded")
                    return (outcome == "success", "" if outcome == "success" else "failed")

                with mock.patch.object(module, "LOCK_DIR", root), \
                     mock.patch.object(module, "LOCK_TIMEOUT_SECONDS", 0.05), \
                     mock.patch.object(module, "git_head", return_value="123456789"), \
                     mock.patch.object(module, "run_build", side_effect=AssertionError("build ran")), \
                     mock.patch.object(module, "find_adb", return_value=Path("/bin/true")), \
                     mock.patch.object(module, "require_device", return_value=None), \
                     mock.patch.object(module, "run_adb", return_value=mock.Mock(stdout="Success")), \
                     mock.patch.object(module, "install", return_value=None), \
                     mock.patch.object(module, "run_case", side_effect=fake_case):
                    result, stdout, _stderr, error = run_main(module, [
                        "camera-ui-android.py", "--serial", "emulator-5584",
                        "--output", str(root / "out"), "--app-apk", str(apk), "--test-apk", str(apk),
                    ])
                self.assertFalse(lock.exists(), outcome)
                if outcome == "exception":
                    self.assertIsInstance(error, RuntimeError)
                else:
                    self.assertIsNone(error)
                    self.assertEqual(result, 0 if outcome == "success" else 1)
                self.assertEqual(len(observed), 1 if outcome == "exception" else len(module.CASES))
                self.assertTrue(all(lock_pattern("camera-ui-android").fullmatch(line) for line in observed))
                if outcome == "success":
                    self.assertEqual(stdout.splitlines(), [f"PASS {case}" for case in module.CASES])

    def test_ios_foreign_lock_unchanged_and_no_case_runs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            lock = root / "vault-ui-test.lock"
            foreign = b"pid 424242 deadbeef0 gate-ui 12:34:56\n"
            lock.write_bytes(foreign)
            before = lock.stat()
            manifest = root / "Runner_iphonesimulator27.0-arm64.xctestrun"
            manifest.write_bytes(b"stub manifest")
            module = self.ios
            with mock.patch.object(module, "LOCK_DIR", root), \
                 mock.patch.object(module, "LOCK_TIMEOUT_SECONDS", 0.05), \
                 mock.patch.object(module, "git_head", return_value="123456789"), \
                 mock.patch.object(module, "run_build", side_effect=AssertionError("build ran")), \
                 mock.patch.object(module, "run_case", side_effect=AssertionError("case ran")):
                result, stdout, stderr, error = run_main(module, [
                    "camera-ui-ios.py", "--destination",
                    "platform=iOS Simulator,id=8CC0263E-C675-41E1-94C9-4C6FD1AA4277",
                    "--isolated-per-case", "--prebuilt", str(manifest), "--output", str(root / "out"),
                ])
            self.assertIsNone(error)
            self.assertEqual(result, 1)
            self.assertEqual(lock.read_bytes(), foreign)
            after = lock.stat()
            self.assertEqual((before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns))
            self.assertEqual(stdout.splitlines(), [f"NOT_RUN {case}" for case, _ in module.CASES])
            self.assertIn("lock wait timed out", stderr)

    def test_ios_case_command_carries_test_runner_case_name(self):
        module = self.ios
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            manifest = root / "Runner_iphonesimulator27.0-arm64.xctestrun"
            manifest.write_bytes(b"stub manifest")
            captured = {}

            def fake_run(command, **kwargs):
                captured["command"] = command
                captured["env"] = kwargs.get("env")
                return subprocess.CompletedProcess(command, 0)

            with mock.patch.object(module, "parse_summary", return_value=(True, "")), \
                 mock.patch.object(module.subprocess, "run", side_effect=fake_run):
                ok, reason = module.run_case(
                    manifest, "platform=iOS Simulator,id=8CC0263E-C675-41E1-94C9-4C6FD1AA4277",
                    "failed_close_without_recursion", "testCameraFailedCloseWithoutRecursion", root)
            self.assertTrue(ok, reason)
            self.assertEqual(captured["env"].get("TEST_RUNNER_VIZOR_CAMERA_UI_CASE"),
                             "failed_close_without_recursion")
            self.assertNotIn("VIZOR_CAMERA_UI_CASE", captured["env"])
            self.assertIn("RunnerTests/CameraHostDeviceTests/testCameraFailedCloseWithoutRecursion",
                          " ".join(captured["command"]))

    def test_ios_own_lock_removed_after_success_failure_and_exception(self):
        module = self.ios
        for outcome in ("success", "failure", "exception"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                lock = root / "vault-ui-test.lock"
                manifest = root / "Runner_iphonesimulator27.0-arm64.xctestrun"
                manifest.write_bytes(b"stub manifest")
                observed: list[str] = []

                def fake_case(_manifest, _destination, _case, _method, _output):
                    observed.append(lock.read_text())
                    if outcome == "exception":
                        raise RuntimeError("case exploded")
                    return (outcome == "success", "" if outcome == "success" else "failed")

                with mock.patch.object(module, "LOCK_DIR", root), \
                     mock.patch.object(module, "LOCK_TIMEOUT_SECONDS", 0.05), \
                     mock.patch.object(module, "git_head", return_value="123456789"), \
                     mock.patch.object(module, "run_build", side_effect=AssertionError("build ran")), \
                     mock.patch.object(module, "run_case", side_effect=fake_case):
                    result, stdout, _stderr, error = run_main(module, [
                        "camera-ui-ios.py", "--destination",
                        "platform=iOS Simulator,id=8CC0263E-C675-41E1-94C9-4C6FD1AA4277",
                        "--isolated-per-case", "--prebuilt", str(manifest), "--output", str(root / "out"),
                    ])
                self.assertFalse(lock.exists(), outcome)
                if outcome == "exception":
                    self.assertIsInstance(error, RuntimeError)
                else:
                    self.assertIsNone(error)
                    self.assertEqual(result, 0 if outcome == "success" else 1)
                self.assertEqual(len(observed), 1 if outcome == "exception" else len(module.CASES))
                self.assertTrue(all(lock_pattern("camera-ui-ios").fullmatch(line) for line in observed))
                if outcome == "success":
                    self.assertEqual(stdout.splitlines(), [f"PASS {case}" for case, _ in module.CASES])


if __name__ == "__main__":
    unittest.main()
