#!/usr/bin/env python3
"""Check Simulator gate signing and failure propagation without running Xcode."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
DESTINATION = "platform=iOS Simulator,id=00000000-0000-0000-0000-000000000001"


class SimulatorGateSigningTests(unittest.TestCase):
    def run_gate(self, destination=DESTINATION, xcode_exit=0):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "scripts").mkdir()
            (root / "app").mkdir()
            binary = root / "bin"
            binary.mkdir()
            script = root / "scripts/verify-g2.sh"
            shutil.copyfile(ROOT / "scripts/verify-g2.sh", script)
            calls = root / "calls.jsonl"
            stub = (
                f"#!{sys.executable}\n"
                "import json, os, pathlib, sys\n"
                "name = pathlib.Path(sys.argv[0]).name\n"
                "with open(os.environ['GATE_TEST_CALLS'], 'a') as out:\n"
                "    out.write(json.dumps([name, *sys.argv[1:]]) + '\\n')\n"
                "if name == 'xcodebuild':\n"
                "    raise SystemExit(int(os.environ['GATE_TEST_XCODE_EXIT']))\n"
            )
            for name in ("fvm", "xcodebuild", "python3", "swift"):
                tool = binary / name
                tool.write_text(stub)
                tool.chmod(0o755)
            environment = {
                **os.environ,
                "PATH": str(binary) + os.pathsep + os.environ["PATH"],
                "GATE_TEST_CALLS": str(calls),
                "GATE_TEST_XCODE_EXIT": str(xcode_exit),
            }
            environment.pop("VAULT_IOS_TEST_DESTINATION", None)
            if destination is not None:
                environment["VAULT_IOS_TEST_DESTINATION"] = destination
            result = subprocess.run(
                ["bash", str(script), "ios-tests"], env=environment,
                capture_output=True, text=True, check=False,
            )
            recorded = [json.loads(line) for line in calls.read_text().splitlines()] if calls.exists() else []
            return result, recorded

    def test_actual_simulator_gate_requests_ad_hoc_entitlements(self):
        result, calls = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        command = next(call for call in calls if call[0] == "xcodebuild")
        self.assertIn("CODE_SIGNING_ALLOWED=YES", command)
        self.assertIn("CODE_SIGN_IDENTITY=-", command)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertNotIn("-allowProvisioningUpdates", command)
        self.assertEqual(command[command.index("-destination") + 1], DESTINATION)
        self.assertEqual(command[command.index("-sdk") + 1], "iphonesimulator")
        self.assertIn("-only-testing:RunnerTests", command)
        self.assertEqual([call[0] for call in calls], ["fvm", "xcodebuild", "python3", "swift"])

    def test_xcode_failure_never_runs_downstream_verifiers(self):
        result, calls = self.run_gate(xcode_exit=65)
        self.assertEqual(result.returncode, 65)
        self.assertEqual([call[0] for call in calls], ["fvm", "xcodebuild"])

    def test_missing_destination_is_rejected_before_build(self):
        result, calls = self.run_gate(destination=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])

    def test_physical_destination_is_rejected_before_build(self):
        result, calls = self.run_gate(destination="platform=iOS,id=not-authorized")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
