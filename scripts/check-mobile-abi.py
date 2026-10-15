#!/usr/bin/env python3
"""Exercise the real host-built mobile C ABI with frozen synthetic bytes."""

import ctypes
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
CAP = 256 * 1024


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
    _fields_ = [("status", ctypes.c_uint32), ("handle", Token)]


class FinishResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("response", Buffer)]


class DisplayResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("display", Buffer)]


def main():
    for name in ("mobile-abi.json", "mobile-response.cbor", "mobile-response-display.json"):
        (ROOT / "artifacts" / name).unlink(missing_ok=True)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    library = ctypes.CDLL(str(ROOT / "target/debug" / ("libhaze_mobile" + suffix)))
    library.haze_mobile_call.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_mobile_call.restype = Buffer
    library.haze_mobile_free.argtypes = [Buffer]
    library.haze_mobile_free.restype = None
    library.haze_native_begin.argtypes = [Binding]
    library.haze_native_begin.restype = LeaseResult
    library.haze_native_status.argtypes = [Token]
    library.haze_native_status.restype = ctypes.c_uint32
    library.haze_native_cancel_handle.argtypes = [Token]
    library.haze_native_cancel_handle.restype = ctypes.c_uint32
    library.haze_native_abort.argtypes = [Token, ctypes.c_uint32]
    library.haze_native_abort.restype = ctypes.c_uint32
    library.haze_native_finish.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_native_finish.restype = FinishResult
    library.haze_native_render_response.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_native_render_response.restype = DisplayResult
    assert ctypes.sizeof(DisplayResult) == ctypes.sizeof(FinishResult)
    assert DisplayResult.display.offset == FinishResult.response.offset
    for name in ("haze_vault_dictionary",):
        getattr(library, name).argtypes = []
        getattr(library, name).restype = FinishResult
    library.haze_vault_create.argtypes = []
    library.haze_vault_create.restype = LeaseResult
    library.haze_vault_restore.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_vault_restore.restype = LeaseResult
    for name in ("haze_vault_words", "haze_vault_challenge"):
        getattr(library, name).argtypes = [Token]
        getattr(library, name).restype = FinishResult
    library.haze_vault_confirm.argtypes = [Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_vault_confirm.restype = FinishResult
    library.haze_vault_abort.argtypes = [Token]
    library.haze_vault_abort.restype = ctypes.c_uint32
    library.haze_vault_export.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_vault_export.restype = FinishResult
    library.haze_vault_validate.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_vault_validate.restype = ctypes.c_uint32
    library.haze_vault_begin_review_scan.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_vault_begin_review_scan.restype = ScanResult
    assert ctypes.sizeof(ScanResult) == 36

    def take(result):
        try:
            if result.status == 0:
                assert result.response.data and 0 < result.response.len <= CAP
                return result.status, ctypes.string_at(result.response.data, result.response.len)
            assert not result.response.data and result.response.len == 0
            return result.status, b""
        finally:
            library.haze_mobile_free(result.response)

    def secret_call(function, data, *prefix):
        source = (ctypes.c_uint8 * len(data)).from_buffer_copy(data)
        try:
            return function(*prefix, source, len(data))
        finally:
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def call(command):
        encoded = json.dumps(command, separators=(",", ":")).encode()
        payload = (ctypes.c_uint8 * len(encoded)).from_buffer_copy(encoded)
        response = library.haze_mobile_call(payload, len(encoded))
        try:
            assert response.data and 0 < response.len <= CAP
            return json.loads(ctypes.string_at(response.data, response.len))
        finally:
            library.haze_mobile_free(response)

    fixture = ROOT / "fixtures/ordinary-send"
    for name in ("account-export.cbor", "request.cbor"):
        assert (ROOT / "app/assets/synthetic" / name).read_bytes() == (fixture / name).read_bytes()
    command = {
        "op": "open",
        "account": (fixture / "account-export.cbor").read_bytes().hex(),
        "request": (fixture / "request.cbor").read_bytes().hex(),
    }
    manifest = json.loads((fixture / "manifest.json").read_text())
    assert call({"op": "reset"}) == {"ok": True}
    assert call({"op": "reset", "unexpected": True}) == {
        "ok": False, "error": "invalid_json",
    }
    try:
        opened = call(command)
        assert opened["ok"] is True
        assert re.fullmatch("[0-9a-f]{64}", opened["handle"])
        assert opened["review"] == json.loads((fixture / "review.json").read_text())
        for native, frozen in (
            ("reviewHash", "review_hash"),
            ("requestDigest", "request_digest"),
            ("effectHash", "effect_hash"),
        ):
            assert opened[native] == manifest[frozen]
        assert call({"op": "review", "handle": opened["handle"]}) == opened
        assert call(command) == {"ok": False, "error": "session_pending"}
        for operation in ("sign", "authorize", "seed", "recover"):
            assert call({"op": operation}) == {"ok": False, "error": "invalid_json"}
        assert call({"op": "cancel", "handle": opened["handle"]}) == {"ok": True}
        assert call({"op": "review", "handle": opened["handle"]}) == {
            "ok": False, "error": "invalid_handle",
        }
    finally:
        assert call({"op": "reset"}) == {"ok": True}

    fixture = ROOT / "fixtures/native-vault"
    command = {"op": "open", "account": (fixture / "account-export.cbor").read_bytes().hex(),
               "request": (fixture / "request.cbor").read_bytes().hex()}
    word_bytes = bytes(46) + (102).to_bytes(2, "big")
    status, dictionary = take(library.haze_vault_dictionary())
    assert status == 0 and len(dictionary.splitlines()) == 2048
    assert dictionary.splitlines()[0] == b"abandon" and dictionary.splitlines()[102] == b"art"
    for data in (word_bytes[:47], word_bytes + b"\x00", b"\x08\x00" + word_bytes[2:], bytes(48)):
        rejected = secret_call(library.haze_vault_restore, data)
        assert rejected.status == 1 and bytes(rejected.lease.bytes) == bytes(32)
    assert library.haze_vault_restore(None, 48).status == 1

    def confirmed_payload(generate=False):
        result = library.haze_vault_create() if generate else secret_call(library.haze_vault_restore, word_bytes)
        assert result.status == 0
        token = result.lease
        assert library.haze_vault_create().status == 4
        assert call(command) == {"ok":False, "error":"session_pending"}
        status, words = take(library.haze_vault_words(token))
        assert status == 0 and len(words) == 48
        if not generate:
            assert words == word_bytes
        status, positions = take(library.haze_vault_challenge(token))
        assert status == 0 and len(positions) == 3 and len(set(positions)) == 3
        assert all(position < 24 for position in positions)
        assert take(library.haze_vault_challenge(token)) == (0, positions)
        answers = b"".join(words[position*2:position*2+2] for position in positions)
        status, payload = take(secret_call(library.haze_vault_confirm, answers, token))
        assert status == 0 and len(payload) == 80
        assert take(library.haze_vault_words(token)) == (6, b"")
        assert take(secret_call(library.haze_vault_confirm, answers, token)) == (6, b"")
        return payload

    payload = confirmed_payload()
    wrong_account_payload = confirmed_payload(generate=True)
    assert secret_call(library.haze_vault_validate, payload) == 0
    assert library.haze_vault_validate(None, 80) == 1
    for length in (0, 32, 64, 79, 81):
        assert secret_call(library.haze_vault_validate, (payload + bytes(81))[:length]) == 1
    assert take(secret_call(library.haze_vault_export, payload)) == (
        0, (ROOT / "fixtures/native-vault-advanced-account/account-export-advanced.cbor").read_bytes(),
    )
    for index in (0, 8, 10, 11, 15, 16, 48, 79):
        corrupted = bytearray(payload)
        corrupted[index] ^= 1
        assert secret_call(library.haze_vault_validate, corrupted) == 1
        assert take(secret_call(library.haze_vault_export, corrupted)) == (1, b"")
        corrupted[:] = bytes(len(corrupted))
    draft = secret_call(library.haze_vault_restore, word_bytes).lease
    assert take(secret_call(library.haze_vault_confirm, bytes([7, 255])*3, draft)) == (1, b"")
    assert take(library.haze_vault_words(draft)) == (6, b"")
    draft = library.haze_vault_create().lease
    assert call({"op":"reset"}) == {"ok":True}
    newer = library.haze_vault_create().lease
    assert library.haze_vault_abort(draft) == 6
    assert take(library.haze_vault_words(newer))[0] == 0
    assert library.haze_vault_abort(newer) == 0

    for length in (0, 32, 64, 79, 80, 81):
        rejected = library.haze_vault_begin_review_scan(None, length)
        assert rejected.status == 1 and bytes(rejected.handle.bytes) == bytes(32)
    for source in (payload[:79], payload + b"\x00", bytes(80)):
        rejected = secret_call(library.haze_vault_begin_review_scan, source)
        assert rejected.status == 1 and bytes(rejected.handle.bytes) == bytes(32)
    draft = library.haze_vault_create().lease
    rejected = secret_call(library.haze_vault_begin_review_scan, payload)
    assert rejected.status == 4 and bytes(rejected.handle.bytes) == bytes(32)
    assert library.haze_vault_abort(draft) == 0
    first = secret_call(library.haze_vault_begin_review_scan, payload)
    assert first.status == 0 and bytes(first.handle.bytes) != bytes(32)
    assert library.haze_native_status(first.handle) == 6
    invalid_lease = secret_call(library.haze_native_finish, payload, first.handle)
    assert take(invalid_lease) == (6, b"")
    rejected = secret_call(library.haze_vault_begin_review_scan, payload)
    assert rejected.status == 4 and bytes(rejected.handle.bytes) == bytes(32)
    assert library.haze_vault_create().status == 4
    assert call(command) == {"ok": False, "error": "session_pending"}
    assert library.haze_native_cancel_handle(first.handle) == 0
    second = secret_call(library.haze_vault_begin_review_scan, payload)
    assert second.status == 0 and bytes(second.handle.bytes) != bytes(first.handle.bytes)
    assert library.haze_native_cancel_handle(first.handle) == 2
    assert library.haze_native_cancel_handle(second.handle) == 0
    assert call({"op": "vaultreviewscan"}) == {"ok": False, "error": "invalid_json"}

    def native_review():
        opened = call(command)
        assert opened["ok"] is True
        array = ctypes.c_uint8 * 32
        return Binding(Token(array.from_buffer_copy(bytes.fromhex(opened["handle"]))),
                       array.from_buffer_copy(bytes.fromhex(opened["requestDigest"])),
                       array.from_buffer_copy(bytes.fromhex(opened["reviewHash"])),
                       array.from_buffer_copy(bytes.fromhex(opened["effectHash"])))

    def native_begin():
        binding = native_review()
        result = library.haze_native_begin(binding)
        assert result.status == 0 and bytes(result.lease.bytes) != bytes(32)
        return binding, result.lease

    def finish(lease, wrong_account=False, length=80, null=False):
        # Public synthetic fixture only; never accept production material here.
        allocation = max(length, 80)
        authenticated = (ctypes.c_uint8 * allocation)()
        source = wrong_account_payload if wrong_account else payload
        ctypes.memmove(authenticated, source, len(source))
        try:
            result = library.haze_native_finish(lease, None if null else authenticated, length)
            try:
                if result.status == 0:
                    assert result.response.data and 0 < result.response.len <= CAP
                    return result.status, ctypes.string_at(result.response.data, result.response.len)
                assert not result.response.data and result.response.len == 0
                return result.status, b""
            finally:
                library.haze_mobile_free(result.response)
        finally:
            ctypes.memset(authenticated, 0, ctypes.sizeof(authenticated))

    def render(lease, response, null=False):
        source = (ctypes.c_uint8 * len(response)).from_buffer_copy(response)
        result = library.haze_native_render_response(lease, None if null else source, len(response))
        try:
            if result.status == 0:
                assert result.display.data and 0 < result.display.len <= 96 * 1024
                return result.status, ctypes.string_at(result.display.data, result.display.len)
            assert not result.display.data and result.display.len == 0
            return result.status, b""
        finally:
            library.haze_mobile_free(result.display)
            ctypes.memset(source, 0, ctypes.sizeof(source))

    try:
        binding = native_review()
        wrong = Binding.from_buffer_copy(binding)
        wrong.handle.bytes[0] ^= 1
        rejected = library.haze_native_begin(wrong)
        assert rejected.status == 2 and bytes(rejected.lease.bytes) == bytes(32)
        assert call({"op": "review", "handle": bytes(binding.handle.bytes).hex()})["ok"] is True
        assert call({"op": "reset"}) == {"ok": True}
        for field in ("request_digest", "review_hash", "effect_hash"):
            binding = native_review()
            getattr(binding, field)[0] ^= 1
            rejected = library.haze_native_begin(binding)
            assert rejected.status == 3 and bytes(rejected.lease.bytes) == bytes(32)
            assert call({"op": "review", "handle": bytes(binding.handle.bytes).hex()})["ok"] is False

        binding, lease = native_begin()
        assert library.haze_native_status(lease) == 0
        assert library.haze_native_begin(binding).status == 4
        wrong = Token.from_buffer_copy(lease)
        wrong.bytes[0] ^= 1
        assert library.haze_native_status(wrong) == 6
        assert library.haze_native_abort(wrong, 1) == 6
        assert finish(wrong) == (6, b"")
        assert library.haze_native_status(lease) == 0
        for reason in (0, 4, 0xffffffff):
            assert library.haze_native_abort(lease, reason) == 1
            assert library.haze_native_status(lease) == 0
        assert library.haze_native_abort(lease, 1) == 0
        for reason in (2, 3):
            _, lease = native_begin()
            assert library.haze_native_abort(lease, reason) == 0
            assert finish(lease) == (6, b"")

        for length, null in ((32, False), (64, False), (79, False), (81, False), (80, True), (0, True)):
            _, lease = native_begin()
            assert finish(lease, length=length, null=null) == (1, b"")
            assert library.haze_native_status(lease) == 6
        _, lease = native_begin()
        assert finish(lease, wrong_account=True) == (8, b"")
        assert finish(lease) == (6, b"")

        binding, lease = native_begin()
        status, response = finish(lease)
        assert status == 0
        response_path = ROOT / "artifacts/mobile-response.cbor"
        response_path.parent.mkdir(exist_ok=True)
        response_path.write_bytes(response)
        assert finish(lease) == (6, b"")
        assert library.haze_native_begin(binding).status == 2
        wrong = Token.from_buffer_copy(lease)
        wrong.bytes[0] ^= 1
        assert library.haze_native_abort(wrong, 1) == 6
        assert call(command) == {"ok":False, "error":"session_pending"}
        assert render(lease, b"", null=True) == (1, b"")
        assert render(lease, response, null=True) == (1, b"")
        assert render(lease, bytes(1537)) == (10, b"")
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
        assert call(command) == {"ok":False, "error":"session_pending"}
        assert library.haze_native_abort(lease, 1) == 0
        _, newer = native_begin()
        assert library.haze_native_abort(lease, 1) == 6
        assert finish(lease) == (6, b"")
        assert library.haze_native_status(newer) == 0
    finally:
        assert call({"op":"reset"}) == {"ok":True}

    destination = ROOT / "artifacts/mobile-abi.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "result": "passed",
        "scope": "actual host C ABI, native BIP39 vault and one-use signing with public synthetic bytes; no OS authentication, app E2E or device execution",
        "checks": ["exact G1 review and three hashes", "64-hex opaque handle",
                   "immutable repeat review", "duplicate exclusion", "forbidden operations",
                   "cancel and stale rejection", "bounded response, explicit free",
                   "fixed native layouts and exact bindings", "terminal denied/unavailable access",
                   "invalid plaintext pointer/length rejection", "wrong account rejection",
                   "real canonical response once", "stale lease preserves newer operation",
                   "24-word checksum/range/length", "draft exclusion and stable challenge",
                   "one-use backup confirmation", "canonical real account export",
                   "payload metadata/entropy/account corruption", "raw seed rejected",
                   "exact completed-response hash/lease and original deadline",
                   "one-use bounded QR display, explicit free and retained response owner",
                   "null/oversized/substituted response rejection without owner reset"],
    }, indent=2) + "\n")
    print("Mobile C ABI: frozen review, vault-derived scan handles, BIP39 vault and direct native one-use signing passed.")


if __name__ == "__main__":
    main()
