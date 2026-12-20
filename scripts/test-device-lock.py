#!/usr/bin/env python3
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("device_lock.py")
locks = runpy.run_path(str(SCRIPT))
IOS = locks["LEGACY_IOS_UDID"]
SHA = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=SCRIPT.parent, text=True)[:9]


class DeviceLocks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.legacy = self.root / locks["LEGACY_LOCK_NAME"]

    def hold(self):
        return locks["device_lock"]("ios", IOS, name="test", sha9=SHA,
                                    lock_dir=self.root, timeout_s=0)

    def test_port_and_emulator_alias_contend_for_the_same_lock(self):
        def hold(device):
            return locks["device_lock"]("android", device, name="test", sha9=SHA,
                                        lock_dir=self.root, timeout_s=0)
        with hold("5584"), self.assertRaises(locks["DeviceLockTimeout"]), hold("emulator-5584"):
            self.fail()
        self.assertEqual(list(self.root.iterdir()), [])

    def test_foreign_lock(self):
        self.legacy.write_bytes(b"foreign")
        with self.assertRaises(locks["DeviceLockTimeout"]), self.hold():
            self.fail()
        self.assertEqual(self.legacy.read_bytes(), b"foreign")

    def test_no_symlinks(self):
        self.legacy.symlink_to(self.root / "missing")
        with self.assertRaises(locks["DeviceLockTimeout"]), self.hold():
            self.fail()
        self.assertTrue(self.legacy.is_symlink())

    def test_replaced_lock_survives(self):
        with self.hold():
            self.legacy.write_bytes(b"other")
        self.assertEqual(self.legacy.read_bytes(), b"other")

    def test_exception_cleanup(self):
        with self.assertRaises(ValueError), self.hold():
            raise ValueError()
        self.assertEqual(list(self.root.iterdir()), [])

    def test_exclusion(self):
        with self.hold(), self.assertRaises(locks["DeviceLockTimeout"]), self.hold():
            self.fail()

    def test_device_normalization(self):
        self.assertEqual(locks["normalize_device"]("android", "emulator-5584"), ("android", "5584"))
        self.assertEqual(locks["normalize_device"]("ios", IOS.lower()), ("ios", IOS))

    def test_reject_physical_serial(self):
        with self.assertRaises(locks["DeviceLockError"]):
            locks["normalize_device"]("android", "physical")

    def test_parallel_group_holds_legacy_and_both_device_locks(self):
        with locks["parallel_bridge"](SHA, lock_dir=self.root):
            code = """
from pathlib import Path
import sys, runpy
m = runpy.run_path(sys.argv[1])
root = Path(sys.argv[2])
with m['adapter_lock']('ios', m['LEGACY_IOS_UDID'], 'ios', lock_dir=root):
    with m['adapter_lock']('android', '5584', 'android', lock_dir=root):
        assert len(list(root.glob('*.lock'))) == 3
"""
            subprocess.run([sys.executable, "-c", code, SCRIPT, self.root], check=True, timeout=8)
            self.assertTrue(self.legacy.exists())
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
