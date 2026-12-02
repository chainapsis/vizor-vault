#!/usr/bin/env python3
"""Exercise Java admission at the verification CLI before any build work."""

import os
from pathlib import Path
import shutil
import shlex
import subprocess
import tempfile
import unittest


class JavaPrerequisiteTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="vault-java-check-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        (self.root / "scripts").mkdir()
        (self.root / "app").mkdir()
        shutil.copyfile(Path(__file__).with_name("verify.sh"), self.root / "scripts/verify.sh")
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.marker = self.root / "build-started"
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}{os.pathsep}{os.defpath}",
            "VAULT_JAVA_TEST_MARKER": str(self.marker),
        }
        for name in ("JAVA_HOME", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS"):
            self.env.pop(name, None)
        for name in ("fvm", "python3"):
            self.executable(
                self.bin / name,
                '#!/bin/sh\nprintf started > "$VAULT_JAVA_TEST_MARKER"\nexit 42\n',
            )

    @staticmethod
    def executable(path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def java(self, version, *, home=True, compiler=True):
        directory = self.root / "jdk home" if home else self.bin.parent
        path = directory / "bin/java"
        settings = f"    java.home = {directory}\n    java.specification.version = {version}\n"
        self.executable(
            path,
            f"#!/bin/sh\nprintf %s {shlex.quote(settings)} >&2\n",
        )
        if compiler:
            self.executable(directory / "bin/javac", "#!/bin/sh\nexit 0\n")
        if home:
            self.env["JAVA_HOME"] = str(directory)

    def run_lane(self, lane):
        return subprocess.run(
            ["bash", str(self.root / "scripts/verify.sh"), lane],
            env=self.env, capture_output=True, text=True, check=False,
        )

    def test_old_java_stops_android_and_all_before_build_work(self):
        for version in ("1.8", "17"):
            self.java(version)
            for lane in ("android", "all"):
                with self.subTest(version=version, lane=lane):
                    result = self.run_lane(lane)
                    self.assertEqual(result.returncode, 1)
                    self.assertIn("JDK 21", result.stderr)
                    self.assertIn(f"found {version}", result.stderr)
                    self.assertFalse(self.marker.exists())

    def test_invalid_java_home_does_not_fall_back_to_path_java(self):
        self.java("21", home=False)
        self.env["JAVA_HOME"] = str(self.root / "missing-jdk")
        result = self.run_lane("android")
        self.assertEqual(result.returncode, 1)
        self.assertIn("working JDK 21", result.stderr)
        self.assertFalse(self.marker.exists())

    def test_current_java_with_spaced_home_reaches_build(self):
        self.java("21")
        result = self.run_lane("android")
        self.assertEqual(result.returncode, 42)
        self.assertTrue(self.marker.exists())

    def test_path_java_is_used_when_java_home_is_absent(self):
        self.java("21", home=False)
        result = self.run_lane("android")
        self.assertEqual(result.returncode, 42)
        self.assertTrue(self.marker.exists())

    def test_unknown_java_version_fails_closed(self):
        self.java("unknown")
        result = self.run_lane("android")
        self.assertEqual(result.returncode, 1)
        self.assertIn("JDK 21", result.stderr)
        self.assertFalse(self.marker.exists())

    def test_runtime_only_image_stops_before_build_work(self):
        self.java("21", compiler=False)
        result = self.run_lane("android")
        self.assertEqual(result.returncode, 1)
        self.assertIn("javac", result.stderr)
        self.assertFalse(self.marker.exists())

    def test_broken_compiler_stops_before_build_work(self):
        self.java("21")
        self.executable(Path(self.env["JAVA_HOME"]) / "bin/javac", "#!/bin/sh\nexit 7\n")
        result = self.run_lane("android")
        self.assertEqual(result.returncode, 1)
        self.assertIn("javac", result.stderr)
        self.assertFalse(self.marker.exists())

    def test_non_android_lanes_do_not_require_java(self):
        self.env["JAVA_HOME"] = str(self.root / "missing-jdk")
        for lane in ("host", "ios"):
            with self.subTest(lane=lane):
                self.marker.unlink(missing_ok=True)
                result = self.run_lane(lane)
                self.assertEqual(result.returncode, 42)
                self.assertTrue(self.marker.exists())


if __name__ == "__main__":
    unittest.main()
