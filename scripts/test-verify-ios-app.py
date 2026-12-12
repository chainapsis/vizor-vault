#!/usr/bin/env python3
"""Check the iOS project and the app's retirement evidence."""
import ast
from collections import Counter
from pathlib import Path
import re
import runpy
import unittest

M = runpy.run_path(str(Path(__file__).with_name("verify-ios-app.py")))


class RunnerProjectTests(unittest.TestCase):
    def test_xcode_object_ids_are_unique(self):
        project = Path(__file__).resolve().parents[1] / "app/ios/Runner.xcodeproj/project.pbxproj"
        # Inspect declarations before plist parsing can silently collapse duplicate keys.
        # References and TargetAttributes entries do not declare an isa.
        source = project.read_text()
        ids = re.findall(r"^\s*(\w+)\s*(?:/\*.*?\*/\s*)?=\s*\{\s*isa\s*=", source, re.MULTILINE)
        self.assertTrue(ids)
        self.assertEqual(len(ids), len(re.findall(r"\bisa\s*=", source)))
        self.assertEqual([key for key, count in Counter(ids).items() if count > 1], [])


class RecoveryHostCommandTests(unittest.TestCase):
    def test_every_recovery_host_subcommand_is_implemented(self):
        root = Path(__file__).resolve().parents[1]
        host = (root / "crates/vault-test-host/src/main.rs").read_text()
        implemented = {
            command
            for arm in re.findall(r"Some\((.*?)\)\s*=>", host, re.DOTALL)
            for command in re.findall(r'"([a-z][a-z0-9-]+)"', arm)
        }
        for name in ("verify-ios-app.py", "verify-ios-creation-mode.py"):
            script = ast.parse((root / "scripts" / name).read_text())
            commands = []
            for node in ast.walk(script):
                if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name) or \
                        node.func.id != "run" or not node.args or not isinstance(node.args[0], ast.List):
                    continue
                prefix = [argument.value if isinstance(argument, ast.Constant) else None
                          for argument in node.args[0].elts[:7]]
                if prefix[:6] == ["cargo", "run", "--locked", "-p", "vault-test-host", "--"]:
                    commands.append(prefix[6])
            self.assertGreaterEqual(len(commands), 2, name)
            for command in commands:
                with self.subTest(script=name, command=command):
                    self.assertIn(command, implemented)

    def test_usage_advertises_current_account_context_contract(self):
        root = Path(__file__).resolve().parents[1]
        host = (root / "crates/vault-test-host/src/main.rs").read_text()
        usage = re.search(r'"usage: vault-test-host <([^"\n]+)"', host).group(1)
        self.assertIn("vault-account-context-qr-fixture [destination]", usage)
        self.assertIn("verify-account-context-frames <decoded-frames.json> <account-export.cbor>", usage)


class RetirementEvidenceTests(unittest.TestCase):
    def receipt(self):
        return {
            "schema": "vault.ios-retirement-app.v1",
            "syntheticOnly": True,
            "cases": ["flutterConsent", "keepBeforeApproval", "credentialBack",
                      "credentialBackRetry", "corruptVault", "freshEmptyAfterRemoval",
                      "freshRestore", "healthyVault", "noProtectedReadDuringRemoval"],
        }

    def test_current_flutter_consent_and_credential_cancellation_are_accepted(self):
        M["verify_retirement_cases"](self.receipt())

    def test_removed_native_checkbox_and_background_claims_are_rejected(self):
        receipt = self.receipt()
        receipt["cases"] = ["nativeCheckbox", "cancelledHealthy", "preconfirmBackground",
                            "corruptVault", "freshEmptyAfterRemoval", "freshRestore",
                            "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval"]
        with self.assertRaises(RuntimeError):
            M["verify_retirement_cases"](receipt)

    def test_missing_or_substituted_live_cases_are_rejected(self):
        for index in range(len(self.receipt()["cases"])):
            for replacement in (None, "preconfirmBackground"):
                receipt = self.receipt()
                if replacement is None:
                    del receipt["cases"][index]
                else:
                    receipt["cases"][index] = replacement
                with self.subTest(index=index, replacement=replacement), self.assertRaises(RuntimeError):
                    M["verify_retirement_cases"](receipt)


if __name__ == "__main__":
    unittest.main()
