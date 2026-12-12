#!/usr/bin/env python3
"""Keep recovery's host commands bound to actual CLI match arms."""

import ast
from pathlib import Path
import re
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


if __name__ == "__main__":
    unittest.main()
