#!/usr/bin/env python3
"""Keep recovery's host commands bound to actual CLI match arms."""

import ast
import base64
import json
from pathlib import Path
import re
import runpy
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RecoveryHostCommandTests(unittest.TestCase):
    def test_every_host_subcommand_is_implemented(self):
        # Usage text can itself be stale; only the dispatch arms establish
        # which commands the executable accepts.
        host = (ROOT / "crates/vault-test-host/src/main.rs").read_text()
        implemented = {
            command
            for arm in re.findall(r"Some\((.*?)\)\s*=>", host, re.DOTALL)
            for command in re.findall(r'"([a-z][a-z0-9-]+)"', arm)
        }
        script = ast.parse((ROOT / "scripts/verify-android-recovery.py").read_text())
        commands = []
        for node in ast.walk(script):
            if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name) or \
                    node.func.id != "run" or not node.args or not isinstance(node.args[0], ast.List):
                continue
            arguments = node.args[0].elts
            prefix = [argument.value if isinstance(argument, ast.Constant) else None
                      for argument in arguments[:7]]
            if prefix[:6] == ["cargo", "run", "--locked", "-p", "vault-test-host", "--"]:
                commands.append(prefix[6])
        self.assertGreaterEqual(len(commands), 4)
        for command in commands:
            with self.subTest(command=command):
                self.assertIn(command, implemented)


class AccountQrCaptureTests(unittest.TestCase):
    def test_writes_both_native_primary_account_captures(self):
        verifier = runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))
        captures = [b"\x89PNG\r\n\x1a\nfirst", b"\x89PNG\r\n\x1a\nsecond"]
        raw = "\n".join(
            f"INSTRUMENTATION_STATUS: accountQr{index}Part=0/1:{base64.b64encode(png).decode()}"
            for index, png in enumerate(captures, 1)
        )
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            (output / "frames.json").write_text(json.dumps({
                "frames": ["UR:VV-ACCOUNT/1-2/AAAA", "UR:VV-ACCOUNT/2-2/BBBB"],
            }))
            (output / "account-export.cbor").write_bytes(
                (ROOT / "fixtures/native-vault/account-export.cbor").read_bytes())
            verifier["write_account_qr_captures"](raw, output)
            for index, png in enumerate(captures):
                self.assertEqual((output / f"frame-{index:03}.png").read_bytes(), png)


if __name__ == "__main__":
    unittest.main()
