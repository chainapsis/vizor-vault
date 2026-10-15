#!/usr/bin/env python3
"""Pure receipt checks for the excluded Android signer E2E runner."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("two-app-android-signer-e2e.py")
SPEC = importlib.util.spec_from_file_location("two_app_android_signer_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class SignerReceiptTest(unittest.TestCase):
    def test_requires_exact_apk_package(self):
        MODULE.require_apk_package(
            "package: name='com.chainapsis.seal.e2e' versionCode='1'\n",
            "com.chainapsis.seal.e2e",
        )
        for badging in ("", "package: name='com.chainapsis.seal'\n"):
            with self.subTest(badging=badging), self.assertRaises(RuntimeError):
                MODULE.require_apk_package(badging, "com.chainapsis.seal.e2e")

    def test_requires_one_installed_base_apk(self):
        expected = "/data/app/~~token/com.chainapsis.seal.e2e-token/base.apk"
        self.assertEqual(MODULE.require_unique_base_apk("package:" + expected), expected)
        for value in (
            "",
            "package:/data/app/split.apk",
            "package:" + expected + "\npackage:" + expected,
        ):
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                MODULE.require_unique_base_apk(value)

    def test_rejects_missing_or_changed_local_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            artifact = Path(directory) / "installed.apk"
            expected = "6a09e667bb67ae853c6ef372a54ff53a510e527fade682d1bbbf12c17d3e7c01"
            with self.assertRaises(RuntimeError):
                MODULE.require_file_hash(artifact, expected, "Installed APK")
            artifact.write_bytes(b"selected")
            actual = MODULE.digest(artifact)
            MODULE.require_file_hash(artifact, actual, "Installed APK")
            artifact.write_bytes(b"changed")
            with self.assertRaises(RuntimeError):
                MODULE.require_file_hash(artifact, actual, "Installed APK")


if __name__ == "__main__":
    unittest.main()
