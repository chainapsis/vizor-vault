#!/usr/bin/env python3
"""Verification and fixture isolation must survive optimized interpreters."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class OptimizedVerificationTests(unittest.TestCase):
    def test_verifiers_refuse_optimization_before_processing_inputs(self):
        for name in ("check-doc-links", "check-doc-claims", "check-mobile-boundary", "check-hash-domains", "verify-ios-native-vault",
                     "check-mobile-abi", "check-mobile-address", "check-mobile-phrase", "check-qr-abi"):
            for flags in (["-O"], []):
                with self.subTest(name=name, flags=flags):
                    result = subprocess.run(
                        [sys.executable, *flags, Path(__file__).with_name(name + ".py")],
                        env=dict(os.environ, PYTHONOPTIMIZE="1"), capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Optimized Python is forbidden", result.stderr)

    def test_fixture_isolation_precedes_output_mutation(self):
        with tempfile.TemporaryDirectory() as root:
            output = Path(root) / "Runner.app/vault-app-e2e"
            output.mkdir(parents=True)
            env = dict(os.environ, CONFIGURATION="Debug", PLATFORM_NAME="iphonesimulator",
                       PRODUCT_BUNDLE_IDENTIFIER="com.keplr.vizor.vault.e2e",
                       VAULT_APP_TEST_CONDITIONS="VAULT_APP_E2E", TARGET_BUILD_DIR=root,
                       UNLOCALIZED_RESOURCES_FOLDER_PATH="Runner.app")
            for key, value in (("CONFIGURATION", "Release"), ("PLATFORM_NAME", "iphoneos"),
                               ("PRODUCT_BUNDLE_IDENTIFIER", "com.keplr.vizor.vault"),
                               ("VAULT_APP_TEST_CONDITIONS", "UNKNOWN")):
                with self.subTest(key=key):
                    result = subprocess.run(
                        [sys.executable, "-O", Path(__file__).with_name("prepare-ios-app-e2e.py")],
                        env={**env, key: value}, capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Fixtures require the isolated", result.stderr)
                    self.assertTrue(output.is_dir())


if __name__ == "__main__":
    unittest.main()
