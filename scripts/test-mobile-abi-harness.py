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


class AccountExportContractTests(unittest.TestCase):
    def setUp(self):
        self.current = (QR.ROOT / "fixtures/native-vault/account-export.cbor").read_bytes()

    def test_native_metadata_preserves_every_current_identity_field(self):
        fields, _ = QR.mobile_abi.decode_account_export(self.current)
        self.assertEqual(set(fields), set(range(1, 7)))
        exported = QR.mobile_abi.native_metadata_export(self.current)
        actual, _ = QR.mobile_abi.decode_account_export(exported)
        self.assertEqual(actual, {**fields, 20: [0, 1, 0]})

    def test_arrays_cannot_enter_the_current_account_contract(self):
        _, offsets = QR.mobile_abi.decode_account_export(self.current)
        old_array = b"\x88\x01\x01" + b"".join(
            self.current[start:end] for start, end in offsets[1:5]
        ) + b"\x03" + self.current[offsets[5][0]:offsets[5][1]]
        self.assertEqual(old_array[0], 0x88)
        with self.assertRaises(AssertionError):
            QR.mobile_abi.decode_account_export(old_array)

    def test_required_identity_and_canonical_map_fail_closed(self):
        _, offsets = QR.mobile_abi.decode_account_export(self.current)
        for value in (
            self.current[:-1],
            self.current + b"\x00",
            b"\xb8\x06" + self.current[1:],
            self.current[:2] + b"\x02" + self.current[3:],
            self.current[:3] + b"\x01" + self.current[4:],
            self.current[:4] + b"\x03" + self.current[5:],
            self.current[:6] + b"\x01" + self.current[7:],
            b"\xa5" + self.current[1:offsets[-1][0] - 1],
        ):
            with self.subTest(value=value[:8].hex()), self.assertRaises(AssertionError):
                QR.mobile_abi.decode_account_export(value)


if __name__ == "__main__":
    unittest.main()
