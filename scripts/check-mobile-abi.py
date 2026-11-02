#!/usr/bin/env python3
"""Exercise the real host-built mobile C ABI with frozen synthetic bytes."""

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
CAP = 256 * 1024


def canonical_cbor_head(data, offset, major):
    if offset >= len(data):
        raise AssertionError("truncated CBOR")
    initial = data[offset]
    if initial >> 5 != major:
        raise AssertionError("unexpected CBOR major type")
    additional = initial & 31
    if additional < 24:
        return additional, offset + 1
    widths = {24: 1, 25: 2, 26: 4, 27: 8}
    width = widths.get(additional)
    if width is None or offset + 1 + width > len(data):
        raise AssertionError("unsupported or truncated CBOR head")
    value = int.from_bytes(data[offset + 1:offset + 1 + width], "big")
    minimum = {1: 24, 2: 256, 4: 65536, 8: 4294967296}[width]
    if value < minimum:
        raise AssertionError("noncanonical CBOR integer")
    return value, offset + 1 + width


def decode_account_export(data):
    length, offset = canonical_cbor_head(data, 0, 5)
    assert 6 <= length <= 8
    fields = {}
    offsets = []
    previous = 0
    for _ in range(length):
        key, offset = canonical_cbor_head(data, offset, 0)
        assert key > previous and key in (1, 2, 3, 4, 5, 6, 20, 21)
        previous = key
        start = offset
        major = {1: 0, 2: 0, 3: 0, 4: 2, 5: 3, 6: 2, 20: 4, 21: 3}[key]
        value, offset = canonical_cbor_head(data, offset, major)
        if key == 20:
            assert value == 3
            parts = []
            for _ in range(3):
                part, offset = canonical_cbor_head(data, offset, 0)
                assert part <= 65535
                parts.append(part)
            value = parts
        elif major in (2, 3):
            end = offset + value
            if end > len(data):
                raise AssertionError("truncated AccountExport field")
            raw = data[offset:end]
            value = raw.decode("utf-8") if major == 3 else raw
            offset = end
        fields[key] = value
        offsets.append((start, offset))
    assert offset == len(data)
    assert set(range(1, 7)) <= fields.keys()
    assert fields[1] == 1 and fields[2] in (1, 2) and fields[3] == 0
    assert len(fields[4]) == 32 and len(fields[5].encode()) <= 1024
    assert len(fields[6]) == 32
    assert 21 not in fields or len(fields[21].encode()) <= 64
    return fields, offsets


def native_metadata_export(fixture):
    fields, _ = decode_account_export(fixture)
    assert set(fields) == set(range(1, 7)) and fixture[0] == 0xA6
    # Native export adds current software metadata to the same v1 identity.
    exported = bytes([0xA7]) + fixture[1:] + bytes([20, 0x83, 0, 1, 0])
    exported_fields, _ = decode_account_export(exported)
    assert exported_fields == {**fields, 20: [0, 1, 0]}
    return exported


class Buffer(ctypes.Structure):
    _fields_ = [("data", ctypes.POINTER(ctypes.c_uint8)), ("len", ctypes.c_size_t)]


class Token(ctypes.Structure):
    _fields_ = [("bytes", ctypes.c_uint8 * 32)]


class Binding(ctypes.Structure):
    _fields_ = [("handle", Token), ("request_digest", ctypes.c_uint8 * 32),
                ("review_hash", ctypes.c_uint8 * 32), ("effect_hash", ctypes.c_uint8 * 32)]


class LeaseResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("lease", Token)]


class ScanResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("handle", Token),
                ("lifetime_kind", ctypes.c_uint32), ("remaining_ms", ctypes.c_uint32)]


class QrLifetimeLeaseResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("lease", Token),
                ("lifetime_kind", ctypes.c_uint32), ("remaining_ms", ctypes.c_uint32)]


class RoundScanResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("scan", Token),
                ("unique_fragments", ctypes.c_uint32),
                ("expected_fragments", ctypes.c_uint32),
                ("lifetime_kind", ctypes.c_uint32),
                ("remaining_ms", ctypes.c_uint32),
                ("frame_state", ctypes.c_uint32)]


class PhraseBeginResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("handle", Token)]


class QrLifetimePolicyResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("lifetime_kind", ctypes.c_uint32),
                ("revision", ctypes.c_uint64)]


class ViewingInstallResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("install", Token)]


class NetworkStateResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("network", ctypes.c_uint32),
                ("epoch", ctypes.c_uint64)]


class NetworkSwitchResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("token", Token),
                ("requires_read", ctypes.c_uint32)]


class FinishResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("response", Buffer)]


class DisplayResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("display", Buffer),
                ("lifetime_kind", ctypes.c_uint32), ("remaining_ms", ctypes.c_uint32)]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", type=Path)
    parser.add_argument("--target-dir", type=Path)
    args = parser.parse_args()
    if args.library is not None and args.target_dir is not None:
        parser.error("use either --library or --target-dir")
    for name in ("mobile-abi.json", "mobile-response.cbor", "mobile-response-display.json"):
        (ROOT / "artifacts" / name).unlink(missing_ok=True)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    target_dir = args.target_dir
    if target_dir is None and args.library is None:
        configured = os.environ.get("CARGO_TARGET_DIR")
        target_dir = Path(configured) if configured else ROOT / "target"
    if target_dir is not None and not target_dir.is_absolute():
        target_dir = ROOT / target_dir
    library_path = args.library or target_dir / "debug" / ("libvault_mobile" + suffix)
    library = ctypes.CDLL(str(library_path))
    library.vault_mobile_call.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_mobile_call.restype = Buffer
    library.vault_mobile_free.argtypes = [Buffer]
    library.vault_mobile_free.restype = None
    library.vault_qr_lifetime_policy.argtypes = []
    library.vault_qr_lifetime_policy.restype = QrLifetimePolicyResult
    library.vault_qr_lifetime_policy_set.argtypes = [ctypes.c_uint32]
    library.vault_qr_lifetime_policy_set.restype = QrLifetimePolicyResult
    assert ctypes.sizeof(QrLifetimePolicyResult) == 16
    assert QrLifetimePolicyResult.revision.offset == 8
    policy = library.vault_qr_lifetime_policy()
    assert (policy.status, policy.lifetime_kind, policy.revision) == (0, 2, 1)
    timed_policy = library.vault_qr_lifetime_policy_set(1)
    assert (timed_policy.status, timed_policy.lifetime_kind, timed_policy.revision) == (0, 1, 2)
    unchanged_policy = library.vault_qr_lifetime_policy_set(1)
    assert unchanged_policy.revision == timed_policy.revision
    invalid_policy = library.vault_qr_lifetime_policy_set(0)
    assert (invalid_policy.status, invalid_policy.lifetime_kind, invalid_policy.revision) == (1, 0, 0)
    policy = library.vault_qr_lifetime_policy_set(2)
    assert (policy.status, policy.lifetime_kind, policy.revision) == (0, 2, 3)
    library.vault_native_begin.argtypes = [Binding]
    library.vault_native_begin.restype = LeaseResult
    library.vault_native_status.argtypes = [Token]
    library.vault_native_status.restype = ctypes.c_uint32
    library.vault_native_cancel_handle.argtypes = [Token]
    library.vault_native_cancel_handle.restype = ctypes.c_uint32
    library.vault_native_abort.argtypes = [Token, ctypes.c_uint32]
    library.vault_native_abort.restype = ctypes.c_uint32
    library.vault_native_finish.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_native_finish.restype = FinishResult
    library.vault_native_render_response.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_native_render_response.restype = DisplayResult
    assert ctypes.sizeof(DisplayResult) == ctypes.sizeof(FinishResult) + 8
    assert DisplayResult.display.offset == FinishResult.response.offset
    assert DisplayResult.lifetime_kind.offset == ctypes.sizeof(FinishResult)
    for name in ("vault_custody_dictionary",):
        getattr(library, name).argtypes = []
        getattr(library, name).restype = FinishResult
    library.vault_custody_create.argtypes = []
    library.vault_custody_create.restype = LeaseResult
    library.vault_custody_restore.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_restore.restype = LeaseResult
    library.vault_custody_complete_restore.argtypes = [Token]
    library.vault_custody_complete_restore.restype = FinishResult
    for name in ("vault_custody_words", "vault_custody_challenge"):
        getattr(library, name).argtypes = [Token]
        getattr(library, name).restype = FinishResult
    class BackupCheckResult(ctypes.Structure):
        _fields_ = [("status", ctypes.c_uint32), ("attempts_remaining", ctypes.c_uint32)]
    assert ctypes.sizeof(BackupCheckResult) == 8 and ctypes.alignment(BackupCheckResult) == 4
    assert BackupCheckResult.attempts_remaining.offset == 4
    library.vault_custody_check_confirmation.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_check_confirmation.restype = BackupCheckResult
    library.vault_custody_confirm.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_confirm.restype = FinishResult
    library.vault_custody_abort.argtypes = [Token]
    library.vault_custody_abort.restype = ctypes.c_uint32
    library.vault_custody_export_begin.argtypes = [
        ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_custody_export_begin.restype = QrLifetimeLeaseResult
    assert ctypes.sizeof(QrLifetimeLeaseResult) == 44
    assert QrLifetimeLeaseResult.lifetime_kind.offset == 36
    assert ctypes.sizeof(RoundScanResult) == 56
    assert RoundScanResult.frame_state.offset == 52
    library.vault_unified_scan_begin.argtypes = []
    library.vault_unified_scan_begin.restype = QrLifetimeLeaseResult
    library.vault_unified_scan_adopt_address.argtypes = [
        Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_unified_scan_adopt_address.restype = QrLifetimeLeaseResult
    library.vault_unified_scan_adopt_round.argtypes = [
        Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_unified_scan_adopt_round.restype = RoundScanResult
    library.vault_custody_export_finish.argtypes = [Token]
    library.vault_custody_export_finish.restype = FinishResult
    library.vault_custody_export_cancel.argtypes = [Token]
    library.vault_custody_export_cancel.restype = ctypes.c_uint32
    library.vault_custody_validate.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_validate.restype = ctypes.c_uint32
    library.vault_viewing_install_begin.argtypes = []
    library.vault_viewing_install_begin.restype = ViewingInstallResult
    library.vault_custody_viewing_install_prepare.argtypes = [
        Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_custody_viewing_install_prepare.restype = ctypes.c_uint32
    library.vault_viewing_install_commit.argtypes = [Token]
    library.vault_viewing_install_commit.restype = ctypes.c_uint32
    library.vault_viewing_install_cancel.argtypes = [Token]
    library.vault_viewing_install_cancel.restype = ctypes.c_uint32
    library.vault_viewing_invalidate.argtypes = []
    library.vault_viewing_invalidate.restype = ctypes.c_uint32
    library.vault_viewing_status.argtypes = []
    library.vault_viewing_status.restype = ctypes.c_uint32
    library.vault_network_state.argtypes = []
    library.vault_network_state.restype = NetworkStateResult
    library.vault_network_bind_current.argtypes = [
        ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_network_bind_current.restype = ctypes.c_uint32
    library.vault_network_switch_begin.argtypes = [
        ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_network_switch_begin.restype = NetworkSwitchResult
    library.vault_network_switch_prepare.argtypes = [
        Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_network_switch_prepare.restype = ctypes.c_uint32
    library.vault_network_switch_commit.argtypes = [Token]
    library.vault_network_switch_commit.restype = ctypes.c_uint32
    assert ctypes.sizeof(NetworkStateResult) == 16
    assert NetworkStateResult.epoch.offset == 8
    assert ctypes.sizeof(NetworkSwitchResult) == 40
    assert NetworkSwitchResult.requires_read.offset == 36
    library.vault_address_scan_begin.argtypes = []
    library.vault_address_scan_begin.restype = QrLifetimeLeaseResult
    library.vault_custody_begin_review_scan.argtypes = []
    library.vault_custody_begin_review_scan.restype = ScanResult
    assert ctypes.sizeof(ScanResult) == 44
    assert ScanResult.lifetime_kind.offset == 36

    def take(result):
        try:
            if result.status == 0:
                assert result.response.data and 0 < result.response.len <= CAP
                return result.status, ctypes.string_at(result.response.data, result.response.len)
            assert not result.response.data and result.response.len == 0
            return result.status, b""
        finally:
            library.vault_mobile_free(result.response)

    def secret_call(function, data, *prefix):
        source = (ctypes.c_uint8 * len(data)).from_buffer_copy(data)
        try:
            return function(*prefix, source, len(data))
        finally:
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def prepare_viewing(install, data):
        # Model the native platform boundary: protected plaintext is erased
        # before the staged viewing identity can be committed as process Ready.
        source = (ctypes.c_uint8 * len(data)).from_buffer_copy(data)
        try:
            return library.vault_custody_viewing_install_prepare(
                install, source, len(data),
            )
        finally:
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def call(command):
        encoded = json.dumps(command, separators=(",", ":")).encode()
        payload = (ctypes.c_uint8 * len(encoded)).from_buffer_copy(encoded)
        response = library.vault_mobile_call(payload, len(encoded))
        try:
            assert response.data and 0 < response.len <= CAP
            return json.loads(ctypes.string_at(response.data, response.len))
        finally:
            library.vault_mobile_free(response)

    def native_review():
        begun = library.vault_custody_begin_review_scan()
        assert begun.status == 0 and bytes(begun.handle.bytes) != bytes(32)
        opened = None
        frames = json.loads((fixture / "request-frames.json").read_text())["frames"]
        for fragment in frames:
            opened = call({
                "op": "scanframe",
                "handle": bytes(begun.handle.bytes).hex(),
                "fragment": fragment,
            })
        assert opened is not None
        assert opened["ok"] is True
        assert opened["handle"] == bytes(begun.handle.bytes).hex()
        array = ctypes.c_uint8 * 32
        return Binding(Token(array.from_buffer_copy(bytes.fromhex(opened["handle"]))),
                       array.from_buffer_copy(bytes.fromhex(opened["requestDigest"])),
                       array.from_buffer_copy(bytes.fromhex(opened["reviewHash"])),
                       array.from_buffer_copy(bytes.fromhex(opened["effectHash"])))

    fixture = ROOT / "fixtures/native-vault"
    command = {"op": "open", "account": (fixture / "account-export.cbor").read_bytes().hex(),
               "request": (fixture / "request.cbor").read_bytes().hex()}
    assert call({"op": "reset"}) == {"ok": True}
    initial_network = library.vault_network_state()
    assert (initial_network.status, initial_network.network, initial_network.epoch) == (0, 1, 1)
    # Removed JSON admission commands must remain unreachable, even with
    # otherwise valid public fixture data. Network admission is checked below
    # through the real vault-derived viewing identity and native scan entry.
    removed_commands = [command, {"op": "scanbegin", "account": command["account"]},
                        {"op": "displayaccount", "account": command["account"]}]
    for removed in removed_commands:
        assert call(removed) == {"ok": False, "error": "invalid_json"}
    word_bytes = bytes(46) + (102).to_bytes(2, "big")
    status, dictionary = take(library.vault_custody_dictionary())
    assert status == 0 and len(dictionary.splitlines()) == 2048
    assert dictionary.splitlines()[0] == b"abandon" and dictionary.splitlines()[102] == b"art"
    for data in (word_bytes[:47], word_bytes + b"\x00", b"\x08\x00" + word_bytes[2:], bytes(48)):
        rejected = secret_call(library.vault_custody_restore, data)
        assert rejected.status == 1 and bytes(rejected.lease.bytes) == bytes(32)
    assert library.vault_custody_restore(None, 48).status == 1

    def confirmed_payload(generate=False):
        result = library.vault_custody_create() if generate else secret_call(library.vault_custody_restore, word_bytes)
        assert result.status == 0
        token = result.lease
        assert library.vault_custody_create().status == 4
        pending_scan = library.vault_address_scan_begin()
        assert pending_scan.status == 4 and not any(pending_scan.lease.bytes)
        status, words = take(library.vault_custody_words(token))
        assert status == 0 and len(words) == 48
        if not generate:
            assert words == word_bytes
            assert take(library.vault_custody_challenge(token)) == (3, b"")
            status, payload = take(library.vault_custody_complete_restore(token))
            assert status == 0 and len(payload) == 80
            assert take(library.vault_custody_complete_restore(token)) == (6, b"")
            return payload
        status, positions = take(library.vault_custody_challenge(token))
        assert status == 0 and len(positions) == 3 and len(set(positions)) == 3
        assert all(position < 24 for position in positions)
        assert take(library.vault_custody_challenge(token)) == (0, positions)
        answers = b"".join(words[position*2:position*2+2] for position in positions)
        assert take(secret_call(library.vault_custody_confirm, answers, token)) == (3, b"")
        wrong = (int.from_bytes(answers[:2], "big") ^ 1).to_bytes(2, "big") + answers[2:]
        assert library.vault_custody_check_confirmation(token, None, 6).status == 1
        assert secret_call(library.vault_custody_check_confirmation, answers[:4], token).status == 1
        for remaining in (2, 1):
            checked = secret_call(library.vault_custody_check_confirmation, wrong, token)
            assert (checked.status, checked.attempts_remaining) == (24, remaining)
            assert take(library.vault_custody_words(token)) == (0, words)
            assert take(library.vault_custody_challenge(token)) == (0, positions)
            assert take(secret_call(library.vault_custody_confirm, answers, token)) == (3, b"")
        for _ in range(2):
            checked = secret_call(library.vault_custody_check_confirmation, answers, token)
            assert (checked.status, checked.attempts_remaining) == (0, 0)
        status, payload = take(secret_call(library.vault_custody_confirm, answers, token))
        assert status == 0 and len(payload) == 80
        assert take(library.vault_custody_words(token)) == (6, b"")
        assert take(secret_call(library.vault_custody_confirm, answers, token)) == (6, b"")
        return payload

    payload = confirmed_payload()
    original_payload = bytes(payload)
    wrong_account_payload = confirmed_payload(generate=True)
    exhausted = library.vault_custody_create()
    assert exhausted.status == 0
    status, words = take(library.vault_custody_words(exhausted.lease))
    assert status == 0
    status, positions = take(library.vault_custody_challenge(exhausted.lease))
    assert status == 0
    answers = b"".join(words[position*2:position*2+2] for position in positions)
    wrong = (int.from_bytes(answers[:2], "big") ^ 1).to_bytes(2, "big") + answers[2:]
    for status, remaining in ((24, 2), (24, 1), (25, 0)):
        checked = secret_call(library.vault_custody_check_confirmation, wrong, exhausted.lease)
        assert (checked.status, checked.attempts_remaining) == (status, remaining)
    assert secret_call(library.vault_custody_check_confirmation, answers, exhausted.lease).status == 6
    assert take(secret_call(library.vault_custody_confirm, answers, exhausted.lease)) == (6, b"")
    replacement = library.vault_custody_create()
    assert replacement.status == 0
    assert secret_call(library.vault_custody_check_confirmation, wrong, exhausted.lease).status == 6
    assert take(library.vault_custody_words(replacement.lease))[0] == 0
    assert library.vault_custody_abort(replacement.lease) == 0
    assert secret_call(library.vault_custody_validate, payload) == 0
    assert library.vault_custody_validate(None, 80) == 1
    for length in (0, 32, 64, 79, 81):
        assert secret_call(library.vault_custody_validate, (payload + bytes(81))[:length]) == 1
    fixture_export = (fixture / "account-export.cbor").read_bytes()
    expected_mobile_export = native_metadata_export(fixture_export)
    export_intent = bytes([0xA5]) * 32
    unavailable_export = secret_call(library.vault_custody_export_begin, export_intent, 1)
    assert unavailable_export.status == 14 and bytes(unavailable_export.lease.bytes) == bytes(32)
    export_viewing = library.vault_viewing_install_begin()
    assert export_viewing.status == 0
    assert prepare_viewing(export_viewing.install, payload) == 0
    assert library.vault_viewing_install_commit(export_viewing.install) == 0
    initial_network = library.vault_network_state()
    assert (initial_network.status, initial_network.network) == (0, 1)
    # Untrusted Testnet QR bytes cannot change the installed Mainnet selection.
    wrong_network_scan = library.vault_custody_begin_review_scan()
    assert wrong_network_scan.status == 0 and any(wrong_network_scan.handle.bytes)
    for fragment in json.loads((fixture / "request-frames.json").read_text())["frames"]:
        wrong_network = call({"op": "scanframe",
                              "handle": bytes(wrong_network_scan.handle.bytes).hex(),
                              "fragment": fragment})
    assert wrong_network == {"ok": False, "error": "wrong_network"}
    after_rejection = library.vault_network_state()
    assert (after_rejection.status, after_rejection.network, after_rejection.epoch) == (
        initial_network.status, initial_network.network, initial_network.epoch,
    )
    assert call({"op": "review", "handle": bytes(wrong_network_scan.handle.bytes).hex()}) == {
        "ok": False, "error": "invalid_handle",
    }
    generation = (ctypes.c_uint8 * 32).from_buffer_copy(bytes([1]) * 32)
    assert library.vault_network_bind_current(generation, 32) == 0
    switch = library.vault_network_switch_begin(2, generation, 32)
    assert switch.status == 0 and switch.requires_read == 1
    assert library.vault_network_switch_commit(switch.token) == 4
    assert library.vault_network_state().network == 1
    assert library.vault_network_state().epoch == initial_network.epoch
    assert secret_call(library.vault_network_switch_prepare, payload, switch.token) == 0
    assert library.vault_network_state().network == 1
    assert library.vault_network_state().epoch == initial_network.epoch
    assert library.vault_network_switch_commit(switch.token) == 0
    assert library.vault_network_switch_commit(switch.token) == 6
    selected_network = library.vault_network_state()
    assert selected_network.status == 0 and selected_network.network == 2
    assert selected_network.epoch == initial_network.epoch + 1
    ctypes.memset(generation, 0, ctypes.sizeof(generation))

    neutral = library.vault_unified_scan_begin()
    assert neutral.status == 0 and any(neutral.lease.bytes)
    rejected_round = library.vault_unified_scan_adopt_round(neutral.lease, None, 1)
    assert rejected_round.status == 1 and not any(rejected_round.scan.bytes)
    assert rejected_round.unique_fragments == rejected_round.expected_fragments == 0
    assert rejected_round.lifetime_kind == rejected_round.remaining_ms == 0
    assert rejected_round.frame_state == 0
    assert library.vault_native_cancel_handle(neutral.lease) == 0

    ordinary = ROOT / "fixtures/ordinary-send"
    for name in ("account-export.cbor", "request.cbor"):
        assert (ROOT / "app/assets/synthetic" / name).read_bytes() == (ordinary / name).read_bytes()
    # The removed public-account prototype had no custody authority. Compare
    # the same exact review/hash contract using the confirmed native fixture.
    manifest = json.loads((fixture / "manifest.json").read_text())
    assert call({"op": "reset"}) == {"ok": True}
    assert call({"op": "reset", "unexpected": True}) == {
        "ok": False, "error": "invalid_json",
    }
    try:
        reviewed = native_review()
        opened = call({"op": "review", "handle": bytes(reviewed.handle.bytes).hex()})
        assert opened["ok"] is True
        assert re.fullmatch("[0-9a-f]{64}", opened["handle"])
        frozen_review = json.loads((fixture / "review.json").read_text())
        assert "fee_above_standard" not in frozen_review
        assert opened["review"] == {**frozen_review, "fee_above_standard": False}
        for native, frozen in (
            ("reviewHash", "review_hash"),
            ("requestDigest", "request_digest"),
            ("effectHash", "effect_hash"),
        ):
            assert opened[native] == manifest[frozen]
        assert call({"op": "review", "handle": opened["handle"]}) == opened
        pending_scan = library.vault_custody_begin_review_scan()
        assert pending_scan.status == 4 and not any(pending_scan.handle.bytes)
        for removed in removed_commands:
            assert call(removed) == {"ok": False, "error": "invalid_json"}
            assert call({"op": "review", "handle": opened["handle"]}) == opened
        for operation in ("sign", "authorize", "seed", "recover"):
            assert call({"op": operation}) == {"ok": False, "error": "invalid_json"}
        assert call({"op": "cancel", "handle": opened["handle"]}) == {"ok": True}
        assert call({"op": "review", "handle": opened["handle"]}) == {
            "ok": False, "error": "invalid_handle",
        }
        # A real reviewed request still cannot authorize after its installed
        # viewing generation is replaced, even by the same confirmed vault.
        stale_binding = native_review()
        replacement_view = library.vault_viewing_install_begin()
        assert replacement_view.status == 0 and any(replacement_view.install.bytes)
        assert prepare_viewing(replacement_view.install, payload) == 0
        assert library.vault_viewing_install_commit(replacement_view.install) == 0
        rejected = library.vault_native_begin(stale_binding)
        assert rejected.status == 15 and not any(rejected.lease.bytes)
        assert call({"op": "review", "handle": bytes(stale_binding.handle.bytes).hex()}) == {
            "ok": False, "error": "invalid_handle",
        }
    finally:
        assert call({"op": "reset"}) == {"ok": True}

    def export_once():
        reserved = secret_call(library.vault_custody_export_begin, export_intent, 1)
        assert reserved.status == 0 and bytes(reserved.lease.bytes) != bytes(32)
        assert (reserved.lifetime_kind, reserved.remaining_ms) == (2, 0)
        try:
            result = take(library.vault_custody_export_finish(reserved.lease))
            assert take(library.vault_custody_export_finish(reserved.lease)) == (6, b"")
            return result
        finally:
            assert library.vault_custody_export_cancel(reserved.lease) in (0, 5, 6)

    export_status, mobile_export = export_once()
    assert export_status == 0 and mobile_export == expected_mobile_export
    fixture_fields, _ = decode_account_export(fixture_export)
    mobile_fields, _ = decode_account_export(mobile_export)
    assert all(fixture_fields[key] == mobile_fields[key] for key in range(1, 7))
    assert mobile_fields[20] == [0, 1, 0]
    assert payload == original_payload
    for index in (0, 8, 10, 11, 15, 16, 48, 79):
        corrupted = bytearray(payload)
        corrupted[index] ^= 1
        assert secret_call(library.vault_custody_validate, corrupted) == 1
        # Export no longer accepts protected bytes. Exercise their real admission
        # boundary and prove a rejected replacement cannot alter the valid view.
        rejected_install = library.vault_viewing_install_begin()
        assert rejected_install.status == 0
        assert prepare_viewing(rejected_install.install, corrupted) == 1
        assert library.vault_viewing_install_cancel(rejected_install.install) == 0
        assert library.vault_viewing_status() == 0
        assert export_once() == (0, expected_mobile_export)
        corrupted[:] = bytes(len(corrupted))
    assert library.vault_viewing_invalidate() == 0
    draft = secret_call(library.vault_custody_restore, word_bytes).lease
    assert take(secret_call(library.vault_custody_confirm, bytes([7, 255])*3, draft)) == (3, b"")
    assert take(library.vault_custody_words(draft)) == (0, word_bytes)
    status, restored = take(library.vault_custody_complete_restore(draft))
    assert status == 0 and len(restored) == 80
    assert take(library.vault_custody_words(draft)) == (6, b"")
    draft = library.vault_custody_create().lease
    assert call({"op":"reset"}) == {"ok":True}
    newer = library.vault_custody_create().lease
    assert library.vault_custody_abort(draft) == 6
    assert take(library.vault_custody_words(newer))[0] == 0
    assert library.vault_custody_abort(newer) == 0

    assert library.vault_viewing_status() == 14
    unavailable = library.vault_custody_begin_review_scan()
    assert unavailable.status == 14 and bytes(unavailable.handle.bytes) == bytes(32)

    staged = library.vault_viewing_install_begin()
    assert staged.status == 0 and bytes(staged.install.bytes) != bytes(32)
    assert library.vault_viewing_status() == 4
    # A staged or prepared viewing install is a pending selection mutation;
    # unlike the initial absent view above, request admission must stay pending.
    unavailable = library.vault_custody_begin_review_scan()
    assert unavailable.status == 4 and bytes(unavailable.handle.bytes) == bytes(32)
    assert library.vault_custody_viewing_install_prepare(staged.install, None, 80) == 1
    assert prepare_viewing(staged.install, payload[:79]) == 1
    assert prepare_viewing(staged.install, payload) == 0
    assert library.vault_viewing_status() == 4
    unavailable = library.vault_custody_begin_review_scan()
    assert unavailable.status == 4 and bytes(unavailable.handle.bytes) == bytes(32)
    assert library.vault_viewing_install_commit(staged.install) == 0
    assert library.vault_viewing_status() == 0
    assert library.vault_viewing_install_commit(staged.install) == 15

    cancelled = library.vault_viewing_install_begin()
    assert cancelled.status == 0
    assert prepare_viewing(cancelled.install, payload) == 0
    assert library.vault_viewing_install_cancel(cancelled.install) == 0
    assert library.vault_viewing_install_commit(cancelled.install) == 15
    assert library.vault_viewing_install_cancel(cancelled.install) == 15
    assert library.vault_viewing_status() == 0

    invalidated = library.vault_viewing_install_begin()
    assert invalidated.status == 0
    assert prepare_viewing(invalidated.install, payload) == 0
    assert library.vault_viewing_invalidate() == 0
    assert library.vault_viewing_install_commit(invalidated.install) == 15
    assert library.vault_viewing_status() == 14
    unavailable = library.vault_custody_begin_review_scan()
    assert unavailable.status == 14 and bytes(unavailable.handle.bytes) == bytes(32)

    replacement = library.vault_viewing_install_begin()
    assert replacement.status == 0
    assert prepare_viewing(replacement.install, payload) == 0
    assert library.vault_viewing_install_commit(replacement.install) == 0
    assert library.vault_viewing_status() == 0

    draft = library.vault_custody_create().lease
    rejected = library.vault_custody_begin_review_scan()
    assert rejected.status == 4 and bytes(rejected.handle.bytes) == bytes(32)
    assert library.vault_custody_abort(draft) == 0
    first = library.vault_custody_begin_review_scan()
    assert first.status == 0 and bytes(first.handle.bytes) != bytes(32)
    assert library.vault_native_status(first.handle) == 6
    invalid_lease = secret_call(library.vault_native_finish, payload, first.handle)
    assert take(invalid_lease) == (6, b"")
    rejected = library.vault_custody_begin_review_scan()
    assert rejected.status == 4 and bytes(rejected.handle.bytes) == bytes(32)
    assert library.vault_custody_create().status == 4
    pending_scan = library.vault_custody_begin_review_scan()
    assert pending_scan.status == 4 and not any(pending_scan.handle.bytes)
    assert library.vault_native_cancel_handle(first.handle) == 0
    second = library.vault_custody_begin_review_scan()
    assert second.status == 0 and bytes(second.handle.bytes) != bytes(first.handle.bytes)
    assert library.vault_native_cancel_handle(first.handle) == 2
    assert library.vault_native_cancel_handle(second.handle) == 0
    assert call({"op": "vaultreviewscan"}) == {"ok": False, "error": "invalid_json"}

    def native_begin():
        binding = native_review()
        result = library.vault_native_begin(binding)
        assert result.status == 0 and bytes(result.lease.bytes) != bytes(32)
        return binding, result.lease

    def finish(lease, wrong_account=False, length=80, null=False):
        # Public synthetic fixture only; never accept production material here.
        allocation = max(length, 80)
        authenticated = (ctypes.c_uint8 * allocation)()
        source = wrong_account_payload if wrong_account else payload
        ctypes.memmove(authenticated, source, len(source))
        try:
            result = library.vault_native_finish(lease, None if null else authenticated, length)
            try:
                if result.status == 0:
                    assert result.response.data and 0 < result.response.len <= CAP
                    return result.status, ctypes.string_at(result.response.data, result.response.len)
                assert not result.response.data and result.response.len == 0
                return result.status, b""
            finally:
                library.vault_mobile_free(result.response)
        finally:
            ctypes.memset(authenticated, 0, ctypes.sizeof(authenticated))

    def render(lease, response, null=False):
        source = (ctypes.c_uint8 * len(response)).from_buffer_copy(response)
        result = library.vault_native_render_response(lease, None if null else source, len(response))
        try:
            if result.status == 0:
                assert result.display.data and 0 < result.display.len <= 96 * 1024
                return result.status, ctypes.string_at(result.display.data, result.display.len)
            assert not result.display.data and result.display.len == 0
            return result.status, b""
        finally:
            library.vault_mobile_free(result.display)
            ctypes.memset(source, 0, ctypes.sizeof(source))

    try:
        binding = native_review()
        wrong = Binding.from_buffer_copy(binding)
        wrong.handle.bytes[0] ^= 1
        rejected = library.vault_native_begin(wrong)
        assert rejected.status == 2 and bytes(rejected.lease.bytes) == bytes(32)
        assert call({"op": "review", "handle": bytes(binding.handle.bytes).hex()})["ok"] is True
        assert call({"op": "reset"}) == {"ok": True}
        for field in ("request_digest", "review_hash", "effect_hash"):
            binding = native_review()
            getattr(binding, field)[0] ^= 1
            rejected = library.vault_native_begin(binding)
            assert rejected.status == 3 and bytes(rejected.lease.bytes) == bytes(32)
            assert call({"op": "review", "handle": bytes(binding.handle.bytes).hex()})["ok"] is False

        binding, lease = native_begin()
        assert library.vault_native_status(lease) == 0
        assert library.vault_native_begin(binding).status == 4
        wrong = Token.from_buffer_copy(lease)
        wrong.bytes[0] ^= 1
        assert library.vault_native_status(wrong) == 6
        assert library.vault_native_abort(wrong, 1) == 6
        assert finish(wrong) == (6, b"")
        assert library.vault_native_status(lease) == 0
        for reason in (0, 4, 0xffffffff):
            assert library.vault_native_abort(lease, reason) == 1
            assert library.vault_native_status(lease) == 0
        assert library.vault_native_abort(lease, 1) == 0
        for reason in (2, 3):
            _, lease = native_begin()
            assert library.vault_native_abort(lease, reason) == 0
            assert finish(lease) == (6, b"")

        for length, null in ((32, False), (64, False), (79, False), (81, False), (80, True), (0, True)):
            _, lease = native_begin()
            assert finish(lease, length=length, null=null) == (1, b"")
            assert library.vault_native_status(lease) == 6
        _, lease = native_begin()
        assert finish(lease, wrong_account=True) == (3, b"")
        assert finish(lease) == (6, b"")

        binding, lease = native_begin()
        status, response = finish(lease)
        assert status == 0
        response_path = ROOT / "artifacts/mobile-response.cbor"
        response_path.parent.mkdir(exist_ok=True)
        response_path.write_bytes(response)
        assert finish(lease) == (6, b"")
        assert library.vault_native_begin(binding).status == 2
        wrong = Token.from_buffer_copy(lease)
        wrong.bytes[0] ^= 1
        assert library.vault_native_abort(wrong, 1) == 6
        pending_scan = library.vault_custody_begin_review_scan()
        assert pending_scan.status == 4 and not any(pending_scan.handle.bytes)
        assert render(lease, b"", null=True) == (1, b"")
        assert render(lease, response, null=True) == (1, b"")
        assert render(lease, bytes(70 * 1024 + 1)) == (10, b"")
        assert render(wrong, response) == (6, b"")
        changed = bytes([response[0] ^ 1]) + response[1:]
        assert render(lease, changed) == (3, b"")
        rendered_status, display = render(lease, response)
        assert rendered_status == 0
        value = json.loads(display)
        assert set(value) == {"ok", "kind", "protocolVersion", "requestId", "accountCommitment", "requestDigest", "reviewHash", "effectHash", "frames"}
        assert value["ok"] is True and value["kind"] == "signingResponse" and value["protocolVersion"] == 1
        assert value["requestDigest"] == bytes(binding.request_digest).hex()
        assert value["reviewHash"] == bytes(binding.review_hash).hex()
        assert value["effectHash"] == bytes(binding.effect_hash).hex()
        (ROOT / "artifacts/mobile-response-display.json").write_bytes(display)
        assert render(lease, response) == (6, b"")
        pending_scan = library.vault_custody_begin_review_scan()
        assert pending_scan.status == 4 and not any(pending_scan.handle.bytes)
        assert library.vault_native_abort(lease, 1) == 0
        _, newer = native_begin()
        assert library.vault_native_abort(lease, 1) == 6
        assert finish(lease) == (6, b"")
        assert library.vault_native_status(newer) == 0
    finally:
        assert call({"op":"reset"}) == {"ok":True}
        assert library.vault_viewing_invalidate() == 0
        assert library.vault_viewing_status() == 14
        unavailable = library.vault_custody_begin_review_scan()
        assert unavailable.status == 14 and bytes(unavailable.handle.bytes) == bytes(32)

    destination = ROOT / "artifacts/mobile-abi.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "result": "passed",
        "librarySha256": hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),
        "networkSetup": {"cold": "mainnet", "selected": "testnet", "requiresRead": 1,
                         "epochBefore": initial_network.epoch, "epochAfter": selected_network.epoch},
        "scope": "actual host C ABI, native BIP39 vault and one-use signing with public synthetic bytes; no OS authentication, app E2E or device execution",
        "checks": ["exact frozen native review and three hashes", "64-hex opaque handle",
                   "immutable repeat review", "duplicate exclusion", "forbidden operations",
                   "cancel and stale rejection", "bounded response, explicit free",
                   "fixed native layouts and exact bindings", "terminal denied/unavailable access",
                   "invalid plaintext pointer/length rejection", "wrong account rejection",
                   "real canonical response once", "stale lease preserves newer operation",
                   "24-word checksum/range/length", "draft exclusion and stable challenge",
                   "bounded backup check, correct third and one-use save",
                   "exhaustion and stale checks preserve replacement", "canonical real account export",
                   "payload metadata/entropy/account corruption", "raw seed rejected",
                   "exact completed-response hash/lease and original deadline",
                   "one-use bounded QR display, explicit free and retained response owner",
                   "null/oversized/substituted response rejection without owner reset",
                   "process viewing unavailable and staged-not-ready rejection",
                   "prepare plaintext cleared before commit", "cancelled install stale commit",
                   "viewing invalidation/generation and replacement-owner preservation",
                   "payload-free vault review scan with no signing authority",
                   "removed JSON admission rejected without changing the live owner"],
    }, indent=2) + "\n")
    print("Mobile C ABI: frozen review, vault-derived scan handles, BIP39 vault and direct native one-use signing passed.")


if __name__ == "__main__":
    main()
