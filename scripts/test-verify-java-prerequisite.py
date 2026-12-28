#!/usr/bin/env python3
"""Exercise Java admission at the verification CLI before any build work."""

import os
from pathlib import Path
import re
import shutil
import shlex
import subprocess
import tempfile
import unittest
import sys
from unittest import mock
import json


class JavaPrerequisiteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._seed_directory = tempfile.TemporaryDirectory(prefix="vault-java-seed-")
        cls.addClassCleanup(cls._seed_directory.cleanup)
        cls._seed_root = Path(cls._seed_directory.name) / "repo"
        (cls._seed_root / "scripts").mkdir(parents=True)
        (cls._seed_root / "app").mkdir()
        shutil.copyfile(Path(__file__).with_name("verify.sh"), cls._seed_root / "scripts/verify.sh")
        for name in ("required-checks.py", "required-checks.json"):
            shutil.copyfile(Path(__file__).with_name(name), cls._seed_root / "scripts" / name)
        (cls._seed_root / ".gitignore").write_text("artifacts/\nbuild-started\n")
        subprocess.run(["git", "init", "-q", str(cls._seed_root)], check=True)
        subprocess.run(["git", "add", "."], cwd=cls._seed_root, check=True)
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                        "commit", "-qm", "fixture"], cwd=cls._seed_root, check=True)
        seed_bin = cls._seed_root / "bin"
        seed_bin.mkdir()
        cls.executable(
            seed_bin / "fvm",
            '#!/bin/sh\nprintf started > "$VAULT_JAVA_TEST_MARKER"\nexit 42\n',
        )
        # Reporting is setup, not build work. Let its real CLI run so an early
        # JDK rejection also has FAILED/NOT_RUN evidence.
        cls.executable(seed_bin / "python3", '#!/bin/sh\ncase "$*" in\n'
                       '*scripts/required-checks.py*) exec ' + shlex.quote(sys.executable) + ' "$@" ;;\n'
                       '*) printf started > "$VAULT_JAVA_TEST_MARKER"; exit 42 ;;\nesac\n')

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="vault-java-check-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name) / "repo"
        shutil.copytree(self._seed_root, self.root)
        self.bin = self.root / "bin"
        self.marker = self.root / "build-started"
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}{os.pathsep}{os.defpath}",
            "VAULT_JAVA_TEST_MARKER": str(self.marker),
        }
        for name in ("JAVA_HOME", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "VAULT_REQUIRED_CHECK_RUN",
                     "VAULT_REQUIRED_CHECK_BASE", "VAULT_REQUIRED_CHECK_BASELINE"):
            self.env.pop(name, None)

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

    def test_e2e_rejects_an_old_jdk_before_build_work(self):
        self.java("17")
        result = self.run_lane("android-e2e")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("JDK 21", result.stderr)
        self.assertFalse(self.marker.exists())

    def test_outer_required_check_environment_is_not_inherited(self):
        outer = self.root / "artifacts/outer-run"
        outer.mkdir(parents=True)
        (outer / "run.json").write_text(json.dumps({"root": "/another-checkout", "source": {}}))
        names = {"VAULT_REQUIRED_CHECK_RUN": str(outer),
                 "VAULT_REQUIRED_CHECK_BASE": "outer-only-base",
                 "VAULT_REQUIRED_CHECK_BASELINE": str(outer / "baseline.json")}
        with mock.patch.dict(os.environ, names):
            fixture = JavaPrerequisiteTests()
            fixture.setUp()
        try:
            fixture.java("21")
            result = fixture.run_lane("android")
            self.assertEqual(result.returncode, 42, result.stderr)
            for name in names:
                self.assertNotIn(name, fixture.env)
        finally:
            fixture.doCleanups()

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
                    reports = sorted((self.root / "artifacts/required-checks").glob("*/report.json"))
                    self.assertTrue(reports, "preflight failure must retain a required-check report")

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


class AndroidJvmInventoryTests(unittest.TestCase):
    def test_e2e_lane_keeps_shared_anchors_and_requires_variant_tests(self):
        root = Path(__file__).resolve().parents[1]
        registry = json.loads((root / "scripts/required-checks.json").read_text())
        checks = {row["id"]: row for row in registry["checks"]}
        shared = set(checks["android.jvm.debug"]["anchorSuffixes"])
        anchors = checks["android.jvm.e2e"]["anchorSuffixes"]
        self.assertEqual(len(anchors), len(set(anchors)))
        self.assertTrue(shared <= set(anchors))

        # Compare the registry with the current Kotlin declarations. Only
        # JUnit XML from the executed Gradle task can establish a pass.
        expected = set()
        for path in sorted((root / "app/android/app/src/testE2e/kotlin").rglob("*.kt")):
            source = path.read_text()
            annotations = re.findall(r"(?m)^\s*@Test\b", source)
            if not annotations:
                continue
            package = re.search(r"(?m)^package ([\w.]+)", source)
            self.assertIsNotNone(package, path)
            self.assertRegex(source, rf"(?m)^class {re.escape(path.stem)}\b")
            methods = re.findall(r"(?m)^\s*@Test\s+fun\s+(`[^`]+`|\w+)\s*\(\s*\)", source)
            self.assertEqual(len(methods), len(annotations), path)
            for method in methods:
                expected.add(f"e2e:{package[1]}.{path.stem}/" + method.strip("`"))
        self.assertTrue(expected)
        self.assertEqual(set(anchors) - shared, expected)


if __name__ == "__main__":
    unittest.main()
