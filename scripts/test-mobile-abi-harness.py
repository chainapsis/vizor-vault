#!/usr/bin/env python3
"""Host-only regressions for the current mobile ABI harness contract."""

import ctypes
import importlib.util
from pathlib import Path
import unittest


SPEC = importlib.util.spec_from_file_location(
    "qr_abi_harness", Path(__file__).with_name("check-qr-abi.py"),
)
QR = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QR)


class QrLifetimeContractTests(unittest.TestCase):
    def test_explicit_untimed_value_has_no_countdown(self):
        QR.check_lifetime({"kind": "untimed"}, timed=False)
        for value in ({}, {"kind": "untimed", "remainingMs": 0}, {"kind": "timed"}):
            with self.subTest(value=value), self.assertRaises(AssertionError):
                QR.check_lifetime(value, timed=False)

    def test_timed_countdown_uses_the_platform_camel_case_contract(self):
        for remaining in (1, 119999, 120000):
            QR.check_lifetime({"kind": "timed", "remainingMs": remaining}, timed=True)
        for value in (
            {"kind": "timed", "remaining_ms": 120000},
            {"kind": "timed", "remainingMs": 1, "remaining_ms": 1},
            {"kind": "untimed", "remainingMs": 1},
            {"kind": "timed"},
        ):
            with self.subTest(value=value), self.assertRaises(AssertionError):
                QR.check_lifetime(value, timed=True)

    def test_invalid_countdown_cannot_be_relabelled_as_a_valid_budget(self):
        for remaining in (0, -1, 120001, True, False, 1.0, "1", None):
            with self.subTest(remaining=remaining), self.assertRaises(AssertionError):
                QR.check_lifetime({"kind": "timed", "remainingMs": remaining}, timed=True)


class NetworkLayoutTests(unittest.TestCase):
    def test_native_network_epoch_and_token_layouts_match_the_c_header(self):
        self.assertEqual(ctypes.sizeof(QR.mobile_abi.NetworkStateResult), 16)
        self.assertEqual(QR.mobile_abi.NetworkStateResult.epoch.offset, 8)
        self.assertEqual(ctypes.sizeof(QR.mobile_abi.NetworkSwitchResult), 40)
        self.assertEqual(QR.mobile_abi.NetworkSwitchResult.token.offset, 4)
        self.assertEqual(QR.mobile_abi.NetworkSwitchResult.requires_read.offset, 36)


if __name__ == "__main__":
    unittest.main()
