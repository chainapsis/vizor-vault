#!/usr/bin/env python3
"""Host-only regressions for the current mobile ABI harness contract."""

import ctypes
import importlib.util
import json
from pathlib import Path
from types import SimpleNamespace
import unittest


SPEC = importlib.util.spec_from_file_location(
    "qr_abi_harness", Path(__file__).with_name("check-qr-abi.py"),
)
QR = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QR)


class ExportContractTests(unittest.TestCase):
    def test_display_requires_canonical_packed_tail_for_all_three_densities(self):
        for network in ("testnet", "mainnet"):
            path = QR.mobile_abi.ROOT / f"fixtures/app/account-display-current-{network}.bin"
            packet = path.read_bytes()
            self.assertEqual(QR.mobile_abi.packed_display(packet)["network"], network)
            wrong_padding = bytearray(packet)
            wrong_padding[-1] |= 1
            for invalid in (packet[:3], packet[:-1], packet + bytes(1), wrong_padding,
                            (1025).to_bytes(4, "big") + packet[4:]):
                with self.assertRaises(AssertionError):
                    QR.mobile_abi.packed_display(invalid)

    def test_qr_review_requires_current_bound_member_and_ordinal(self):
        frozen = json.loads(QR.FROZEN_REVIEW.read_text())
        binding, [expected] = frozen["aggregateReviewBinding"], frozen["memberReviewHashes"]
        member = {"ordinal": 0, "review": {"review_hash": expected["reviewHash"]}}
        value = {"review_binding": binding, "content": {"members": [member]}}
        QR.check_review_binding(value, binding, frozen)
        with self.assertRaises(AssertionError):
            QR.check_review_binding(value, "00" * 32, frozen)
        with self.assertRaises(AssertionError):
            QR.check_review_binding(dict(value, review_binding="00" * 32), "00" * 32, frozen)
        member["ordinal"] = 1
        with self.assertRaises(AssertionError):
            QR.check_review_binding(value, binding, frozen)
        member["ordinal"] = 0
        member["review"]["review_hash"] = "00" * 32
        with self.assertRaises(AssertionError):
            QR.check_review_binding(value, binding, frozen)

    def test_unguarded_c_and_jni_bodies_cannot_borrow_a_neighboring_guard(self):
        for abi in ("C", "system"):
            source = f'pub extern "{abi}" fn example() {{\n    // catch_unwind()\n}}\n'
            guarded = 'pub extern "C" fn other() {\n    crate::ffi_guard(|| 1, || 0)\n}\n'
            with self.assertRaisesRegex(AssertionError, "example"):
                QR.mobile_abi.checked_exports(source + guarded)

    def test_only_ordered_switch_token_bytes_can_use_single_byte_fields(self):
        fields = [{"name": "status", "width": 4, "offset": 0, "value": 1}]
        fields.extend({"name": f"token[{i}]", "width": 1, "offset": 4 + i, "value": i + 128}
                      for i in range(32))
        fields.append({"name": "requires_read", "width": 4, "offset": 36, "value": 2})
        packet = {"name": "NetworkSwitchResult", "hex": "00000001" + bytes(range(128, 160)).hex() + "00000002",
                  "c_size": 40, "fields": fields}
        checks = QR.mobile_abi.packet_assertions(packet)
        self.assertTrue(any("token.bytes[31]" in check for check in checks))
        with self.assertRaises(AssertionError):
            QR.mobile_abi.packet_assertions(dict(packet, name="Example"))
        fields[1]["name"] = "token[1]"
        with self.assertRaises(AssertionError):
            QR.mobile_abi.packet_assertions(packet)

    def test_equal_width_field_swap_is_rejected(self):
        packet = {"name": "Example", "hex": "0000000200000001", "c_size": 8,
                  "fields": [{"name": "first", "width": 4, "offset": 0, "value": 1},
                             {"name": "second", "width": 4, "offset": 4, "value": 2}]}
        with self.assertRaises(AssertionError):
            QR.mobile_abi.packet_assertions(packet)


class ResponseScheduleTests(unittest.TestCase):
    def test_round_slots_allow_single_dense_cycle_and_bound_pairs(self):
        def slots(count, cycles, repair=0):
            return QR.mobile_abi.response_slots({
                "frameCount": count, "coarserFrameCounts": cycles, "repairFrameCount": repair,
            })

        self.assertEqual(slots(1, [2]), [1, 2, 2, 2, 2])
        self.assertEqual(slots(40, [80], 40), [40] * 80 + [80] * 160)
        self.assertEqual(len(slots(64, [128], 64)), 384)
        self.assertEqual(slots(65, [], 65), [65] * 130)
        self.assertEqual(len(slots(149, [], 149)), 298)
        for args in [(150, [], 150), (142, [], 143), (40, [65, 128]), (40, [120], 40),
                     (12, [40, 20]), (12, [20, 40, 80]), (12, [True]), (1, [], 0)]:
            with self.subTest(args=args), self.assertRaises(AssertionError):
                slots(*args)


class RoundFrameContractTests(unittest.TestCase):
    def test_round_frame_contract_keeps_duplicate_distinct_from_ready(self):
        for status, state in [(4, 1), (4, 2), (0, 3)]:
            QR.check_round_frame(SimpleNamespace(status=status, frame_state=state))
        for status, state in [(0, 2), (0, 1), (4, 3), (0, 0), (0, 4), (1, 3)]:
            with self.subTest(status=status, state=state), self.assertRaises(AssertionError):
                QR.check_round_frame(SimpleNamespace(status=status, frame_state=state))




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
        self.current = (QR.ROOT / "fixtures/sapling-viewing-account/testnet-account.pb").read_bytes()

    def test_native_metadata_preserves_every_current_identity_field(self):
        fields, _ = QR.mobile_abi.decode_account_export(self.current)
        self.assertEqual(set(fields), set(range(2, 7)))
        self.assertEqual(fields[3], 0)
        self.assertEqual(len(fields[4]), 32)
        self.assertEqual(len(fields[6]), 32)
        self.assertNotIn(1, fields)
        self.assertNotIn(20, fields)

    def test_required_identity_and_canonical_protobuf_fail_closed(self):
        _, offsets = QR.mobile_abi.decode_account_export(self.current)

        def byte_at(position, replacement):
            value = self.current[:position] + bytes([replacement]) + self.current[position + 1:]
            self.assertNotEqual(value, self.current)
            return value
        for value in (
            self.current[:-1],
            self.current + b"\x00",
            b"\x90\x00" + self.current[1:],  # overlong tag
            b"\x10\x82\x00" + self.current[2:],  # overlong enum
            b"\x10\xff\xff\xff\xff\x10" + self.current[2:],  # uint32 overflow
            self.current[:2] * 2 + self.current[2:],  # duplicate network
            self.current[:2] + b"\x18\x00" + self.current[2:],  # explicit default
            byte_at(offsets[0][0], 3),
            byte_at(offsets[1][0], 1),
            byte_at(offsets[2][0], 0),
            byte_at(offsets[1][0] - 1, 32),
            byte_at(offsets[3][0] - 1, 58),
            self.current[offsets[0][1]:],
        ):
            with self.subTest(value=value[:8].hex()), self.assertRaises(AssertionError):
                QR.mobile_abi.decode_account_export(value)


if __name__ == "__main__":
    unittest.main()
