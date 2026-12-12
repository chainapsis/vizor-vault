#!/usr/bin/env python3
"""Host-only regressions for the current mobile ABI harness contract."""

import ctypes
import importlib.util
from pathlib import Path
from types import SimpleNamespace
import unittest


SPEC = importlib.util.spec_from_file_location(
    "qr_abi_harness", Path(__file__).with_name("check-qr-abi.py"),
)
QR = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QR)


class ResponseScheduleTests(unittest.TestCase):
    def test_round_slots_allow_single_dense_cycle_and_bound_pairs(self):
        def slots(count, cycles, repair=0):
            return QR.mobile_abi.response_slots({
                "frameCount": count, "coarserFrameCounts": cycles, "repairFrameCount": repair,
            })

        self.assertEqual(slots(1, []), [1])
        self.assertEqual(slots(40, [120], 114), [40] * 40 + [120] * 120 + [40] * 114)
        self.assertEqual(len(slots(22, [64, 128], 63)), 277)
        for args in [(41, []), (40, [65, 128]), (40, [120], 193), (40, [129]),
                     (12, [40, 20]), (12, [20, 40, 80]), (12, [True])]:
            with self.subTest(args=args), self.assertRaises(AssertionError):
                slots(*args)


class QrLifetimeContractTests(unittest.TestCase):
    def test_round_frame_contract_keeps_duplicate_distinct_from_ready(self):
        for status, state in [(4, 1), (4, 2), (0, 3)]:
            QR.check_round_frame(SimpleNamespace(status=status, frame_state=state))
        for status, state in [(0, 2), (0, 1), (4, 3), (0, 0), (0, 4), (1, 3)]:
            with self.subTest(status=status, state=state), self.assertRaises(AssertionError):
                QR.check_round_frame(SimpleNamespace(status=status, frame_state=state))

    def test_explicit_untimed_value_has_no_countdown(self):
        QR.native_lifetime(SimpleNamespace(lifetime_kind=2, remaining_ms=0))

    def test_timed_or_unknown_tags_cannot_enter_the_qr_presentation_contract(self):
        for kind in (0, 1, 3):
            for remaining in (0, 1, 120000):
                with self.subTest(kind=kind, remaining=remaining), self.assertRaises(AssertionError):
                    QR.native_lifetime(SimpleNamespace(lifetime_kind=kind, remaining_ms=remaining))

    def test_untimed_tag_cannot_carry_a_countdown(self):
        for remaining in (1, 119999, 120000):
            with self.subTest(remaining=remaining), self.assertRaises(AssertionError):
                QR.native_lifetime(SimpleNamespace(lifetime_kind=2, remaining_ms=remaining))


class NetworkLayoutTests(unittest.TestCase):
    def test_native_network_epoch_and_token_layouts_match_the_c_header(self):
        self.assertEqual(ctypes.sizeof(QR.mobile_abi.NetworkStateResult), 16)
        self.assertEqual(QR.mobile_abi.NetworkStateResult.epoch.offset, 8)
        self.assertEqual(ctypes.sizeof(QR.mobile_abi.NetworkSwitchResult), 40)
        self.assertEqual(QR.mobile_abi.NetworkSwitchResult.token.offset, 4)
        self.assertEqual(QR.mobile_abi.NetworkSwitchResult.requires_read.offset, 36)


class AccountAuthorizationContractTests(unittest.TestCase):
    def test_zero_ack_has_no_continuation_secret_or_checkpoint_output(self):
        valid = {"outcome": 0, "wait": 0, "token": bytes(32),
                 "counter": b"", "document": b"", "extra": b""}
        QR.mobile_abi.check_account_verification_reply(valid)
        for field, changed in (
            ("outcome", 7), ("wait", 1), ("token", bytes([1]) * 32),
            ("counter", bytes(128)), ("document", bytes(1652)), ("extra", b"x"),
            ("unexpected", b""),
        ):
            reply = dict(valid)
            reply[field] = changed
            with self.subTest(field=field), self.assertRaises(AssertionError):
                QR.mobile_abi.check_account_verification_reply(reply)
        missing = dict(valid)
        del missing["extra"]
        with self.assertRaises(AssertionError):
            QR.mobile_abi.check_account_verification_reply(missing)

    def test_wallet_reply_rejects_unknown_outcomes_partial_fields_and_trailing_bytes(self):
        valid = bytes(56)
        self.assertEqual(QR.mobile_abi.wallet_reply(valid)["outcome"], 0)
        for malformed in (
            valid[:55], valid + b"x", (9).to_bytes(4, "big") + valid[4:],
            valid[:44] + (1).to_bytes(4, "big") + valid[48:],
        ):
            with self.subTest(length=len(malformed)), self.assertRaises(AssertionError):
                QR.mobile_abi.wallet_reply(malformed)
        for counter, document in ((b"x", b""), (b"", b"x")):
            packet = (bytes(44) + len(counter).to_bytes(4, "big") + counter +
                      len(document).to_bytes(4, "big") + document + bytes(4))
            with self.assertRaises(AssertionError):
                QR.mobile_abi.wallet_reply(packet)

    def test_wallet_request_keeps_existing_eight_field_and_packet_caps(self):
        for fields in ((b"",) * 7, (b"",) * 9, (bytes(4097),) + (b"",) * 7,
                       (bytes(2048), bytes(2048)) + (b"",) * 6):
            with self.assertRaises(AssertionError):
                QR.mobile_abi.wallet_packet(fields)


class AccountExportContractTests(unittest.TestCase):
    def setUp(self):
        self.current = (QR.ROOT / "fixtures/sapling-viewing-account/testnet-account.cbor").read_bytes()

    def test_native_metadata_preserves_every_current_identity_field(self):
        fields, _ = QR.mobile_abi.decode_account_export(self.current)
        self.assertEqual(set(fields), set(range(2, 7)))
        self.assertEqual(fields[3], 0)
        self.assertEqual(len(fields[4]), 32)
        self.assertEqual(len(fields[6]), 32)
        self.assertNotIn(1, fields)
        self.assertNotIn(20, fields)

    def test_arrays_cannot_enter_the_current_account_contract(self):
        _, offsets = QR.mobile_abi.decode_account_export(self.current)
        old_array = b"\x85" + b"".join(
            self.current[start:end] for start, end in offsets
        )
        self.assertEqual(old_array[0], 0x85)
        with self.assertRaises(AssertionError):
            QR.mobile_abi.decode_account_export(old_array)

    def test_required_identity_and_canonical_map_fail_closed(self):
        _, offsets = QR.mobile_abi.decode_account_export(self.current)
        def byte_at(position, replacement):
            value = self.current[:position] + bytes([replacement]) + self.current[position + 1:]
            self.assertNotEqual(value, self.current)
            return value
        for value in (
            self.current[:-1],
            self.current + b"\x00",
            b"\xb8\x05" + self.current[1:],
            byte_at(1, 1),
            byte_at(offsets[0][0], 3),
            byte_at(offsets[1][0], 1),
            byte_at(offsets[2][0], 0),
            byte_at(offsets[1][0] - 1, 2),
            byte_at(offsets[4][0] - 1, 20),
            b"\xa4" + self.current[offsets[0][1]:],
        ):
            with self.subTest(value=value[:8].hex()), self.assertRaises(AssertionError):
                QR.mobile_abi.decode_account_export(value)


if __name__ == "__main__":
    unittest.main()
