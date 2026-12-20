#!/usr/bin/env python3
"""Keep the isolated rebuild's current-round ABI inputs self-contained."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location(
    "clean_source", Path(__file__).with_name("check-clean-source.py"),
)
CLEAN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CLEAN)


class CleanSourceRoundInputsTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        (self.root / "fixture.txt").write_text("public test source\n")
        self.calls = []

    def run_snapshot(self, *, fail_constructor=False):
        def run(command, **kwargs):
            self.calls.append((command, kwargs))
            if fail_constructor and "package_signing_round_app_e2e" in command:
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 0)

        with patch.object(CLEAN, "ROOT", self.root), patch.object(
            CLEAN.subprocess, "check_output", return_value=b"fixture.txt\0",
        ), patch.object(CLEAN.subprocess, "run", side_effect=run), contextlib.redirect_stdout(io.StringIO()):
            CLEAN.main()

    def test_symlink_is_rejected_before_any_build(self):
        source = self.root / "fixture.txt"
        target = self.root / "other.txt"
        source.rename(target)
        source.symlink_to(target)
        with self.assertRaisesRegex(RuntimeError, "Unexpected source entry"):
            self.run_snapshot()
        self.assertEqual(self.calls, [])
        self.assertFalse((self.root / "artifacts/clean-source.json").exists())

    def test_current_round_constructor_runs_before_the_abi_check(self):
        self.run_snapshot()
        commands = [call[0] for call in self.calls]
        constructors = [i for i, command in enumerate(commands) if "package_signing_round_app_e2e" in command]
        abi = [i for i, command in enumerate(commands) if "scripts/check-mobile-abi.py" in command]
        self.assertEqual(len(constructors), 1)
        self.assertEqual(len(abi), 1)
        self.assertLess(constructors[0], abi[0])

    def test_round_fixture_and_library_paths_belong_to_the_clean_snapshot(self):
        self.run_snapshot()
        abi, kwargs = next(call for call in self.calls if "scripts/check-mobile-abi.py" in call[0])
        clean = kwargs["cwd"]
        self.assertNotEqual(clean, self.root)
        self.assertIn("--round-fixtures", abi)
        self.assertIn("--target-dir", abi)
        fixtures = Path(abi[abi.index("--round-fixtures") + 1])
        target = Path(abi[abi.index("--target-dir") + 1])
        constructor, constructor_kwargs = next(call for call in self.calls if "package_signing_round_app_e2e" in call[0])
        self.assertEqual(Path(constructor[-1]), fixtures)
        self.assertEqual(fixtures.parent, clean / "artifacts")
        self.assertEqual(target, clean / "target")
        self.assertEqual(kwargs["env"]["CARGO_TARGET_DIR"], str(target))
        self.assertEqual(constructor_kwargs["cwd"], clean)
        self.assertEqual(constructor_kwargs["env"]["CARGO_TARGET_DIR"], str(target))
        report = json.loads((self.root / "artifacts/clean-source.json").read_text())
        self.assertIn(abi, report["commands"])
        self.assertIn(constructor, report["commands"])

    def test_constructor_failure_never_runs_abi_or_leaves_a_pass_receipt(self):
        (self.root / "artifacts").mkdir()
        report = self.root / "artifacts/clean-source.json"
        report.write_text('{"result":"passed"}\n')
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_snapshot(fail_constructor=True)
        self.assertFalse(report.exists())
        self.assertFalse(any("scripts/check-mobile-abi.py" in call[0] for call in self.calls))


if __name__ == "__main__":
    unittest.main()
