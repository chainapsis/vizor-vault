#!/usr/bin/env python3
"""Exercise the native address ABI with the public confirmed vault fixture."""
import ctypes
import hashlib
import json
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[1]
TYPES = runpy.run_path(str(ROOT / "scripts/check-mobile-abi.py"))
Token, Binding, ScanResult = (TYPES[name] for name in ("Token", "Binding", "ScanResult"))
Buffer, FinishResult, LeaseResult = (TYPES[name] for name in ("Buffer", "FinishResult", "LeaseResult"))


class AddressResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("ownership", ctypes.c_uint32),
                ("address_len", ctypes.c_uint32), ("canonical_address", ctypes.c_uint8 * 128)]


def main():
    output = ROOT / "artifacts/mobile-address-abi.json"
    output.unlink(missing_ok=True)
    library = ctypes.CDLL(str(ROOT / "target/debug" / ("libhaze_mobile.dylib" if sys.platform == "darwin" else "libhaze_mobile.so")))
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "haze_mobile_call": ([pointer, ctypes.c_size_t], Buffer),
        "haze_mobile_free": ([Buffer], None),
        "haze_address_scan_begin": ([], ScanResult),
        "haze_address_validate_candidate": ([pointer, ctypes.c_size_t], ctypes.c_uint32),
        "haze_vault_verify_address": ([Token, pointer, ctypes.c_size_t, pointer, ctypes.c_size_t], AddressResult),
        "haze_native_cancel_handle": ([Token], ctypes.c_uint32),
        "haze_native_begin": ([Binding], LeaseResult),
        "haze_vault_create": ([], LeaseResult),
        "haze_vault_restore": ([pointer, ctypes.c_size_t], LeaseResult),
        "haze_vault_challenge": ([Token], FinishResult),
        "haze_vault_confirm": ([Token, pointer, ctypes.c_size_t], FinishResult),
        "haze_vault_abort": ([Token], ctypes.c_uint32),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(AddressResult) == 140 and AddressResult.canonical_address.offset == 12

    def bytes_array(data):
        return (ctypes.c_uint8 * len(data)).from_buffer_copy(data)

    def call(command):
        encoded = json.dumps(command).encode()
        source = bytes_array(encoded)
        result = library.haze_mobile_call(source, len(source))
        try:
            assert result.data and 0 < result.len <= 256 * 1024
            return json.loads(ctypes.string_at(result.data, result.len))
        finally:
            library.haze_mobile_free(result)
            ctypes.memset(source, 0, len(source))

    def take(result):
        try:
            assert result.status == 0 and result.response.data and 0 < result.response.len <= 80
            return ctypes.string_at(result.response.data, result.response.len)
        finally:
            library.haze_mobile_free(result.response)

    def begin():
        result = library.haze_address_scan_begin()
        assert result.status == 0 and any(result.handle.bytes)
        return result.handle

    def verify(handle, payload, address):
        source = bytes_array(address)
        try:
            return library.haze_vault_verify_address(handle, payload, len(payload), source, len(source))
        finally:
            ctypes.memset(source, 0, len(source))

    def failed(result, expected):
        assert result.status == expected and result.ownership == 0 and result.address_len == 0
        assert not any(result.canonical_address)

    assert call({"op":"reset"}) == {"ok":True}
    words = bytes_array(b"\0\0" * 23 + b"\0\x66")
    payload = None
    results = []
    try:
        draft = library.haze_vault_restore(words, len(words))
        assert draft.status == 0
        occupied = library.haze_address_scan_begin()
        assert occupied.status == 4 and not any(occupied.handle.bytes)
        positions = take(library.haze_vault_challenge(draft.lease))
        assert len(positions) == 3
        answers = bytes_array(b"".join(bytes(words[position * 2:position * 2 + 2]) for position in positions))
        try:
            payload = bytes_array(take(library.haze_vault_confirm(draft.lease, answers, len(answers))))
        finally:
            ctypes.memset(answers, 0, len(answers))
        assert len(payload) == 80
        vectors = json.loads((ROOT / "fixtures/native-vault/receive-addresses.json").read_text())
        manifest = json.loads((ROOT / "fixtures/native-vault/manifest.json").read_text())
        assert vectors["syntheticOnly"] is True and vectors["network"] == "testnet" and vectors["accountIndex"] == 0
        assert vectors["accountCommitment"] == manifest["account_commitment"]
        expected = {"default_external":"external", "rotated_external":"external",
                    "maximum_diversifier":"external", "internal_change":"internal",
                    "other_account":"not_owned", "same_seed_account_one":"not_owned"}
        assert vectors["schema"] == "seal.native-vault-receive.v1" and len(vectors["cases"]) == len(expected)
        assert {case["name"]:case["ownership"] for case in vectors["cases"]} == expected
        assert len({case["address"] for case in vectors["cases"]}) == len(expected)
        assert all(len(case["address"].encode("ascii")) == 110 for case in vectors["cases"])
        for case in vectors["cases"]:
            handle = begin()
            encoded = case["address"].encode()
            source = bytes_array(encoded)
            assert library.haze_address_validate_candidate(source, len(source)) == 0
            ctypes.memset(source, 0, len(source))
            # An address handle must never acquire spending authority.
            binding = Binding()
            binding.handle = handle
            assert library.haze_native_begin(binding).status == 2
            assert library.haze_vault_create().status == 4
            result = verify(handle, payload, encoded)
            assert result.status == 0 and result.ownership == {"external":1,"internal":2,"not_owned":3}[expected[case["name"]]]
            assert bytes(result.canonical_address[:result.address_len]) == encoded
            assert not any(result.canonical_address[result.address_len:])
            failed(verify(handle, payload, encoded), 4)
            assert not call({"op":"verifyaddress","handle":bytes(handle.bytes).hex(),"address":case["address"]})["ok"]
            assert library.haze_native_cancel_handle(handle) == 0
            ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
            results.append({"name":case["name"],"ownership":case["ownership"]})
        address = vectors["cases"][0]["address"].encode()
        malformed = [b"", b"a" * 128, b"a" * 129, b"\xff", address.upper(), b" " + address, address + b"\n", b"zcash:" + address]
        unsupported = json.loads((ROOT / "fixtures/receive-addresses.json").read_text())
        malformed += [case["address"].encode() for case in unsupported["invalid"] if case["expected_error"] != "address_not_owned"]
        for raw in malformed:
            source = bytes_array(raw)
            assert library.haze_address_validate_candidate(source, len(source)) == 1
            ctypes.memset(source, 0, len(source))
            handle = begin()
            failed(verify(handle, payload, raw), 1)
            assert library.haze_native_cancel_handle(handle) == 0
        handle = begin()
        failed(library.haze_vault_verify_address(handle, None, 80, None, 110), 1)
        for count in (79, 81):
            bad_length = bytes_array((bytes(payload) + b"\0")[:count])
            try:
                failed(verify(handle, bad_length, address), 1)
            finally:
                ctypes.memset(bad_length, 0, len(bad_length))
        bad = bytes_array(bytes(payload))
        bad[48] ^= 1
        try:
            failed(verify(handle, bad, address), 1)
            failed(verify(handle, payload, address), 2)
        finally:
            ctypes.memset(bad, 0, len(bad))
        stale = begin()
        assert library.haze_native_cancel_handle(stale) == 0
        current = begin()
        failed(verify(stale, payload, address), 2)
        assert library.haze_native_cancel_handle(stale) == 2
        result = verify(current, payload, address)
        assert result.status == 0 and result.ownership == 1
        ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
        assert library.haze_native_cancel_handle(current) == 0
    finally:
        if payload is not None:
            ctypes.memset(payload, 0, len(payload))
        ctypes.memset(words, 0, len(words))
        assert call({"op":"reset"}) == {"ok":True}
    output.parent.mkdir(exist_ok=True)
    output.write_text(json.dumps({"schema":"seal.mobile-address-abi.v1","result":"passed","syntheticOnly":True,
        "librarySha256":hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),"cases":results,
        "fixtureSha256":hashlib.sha256((ROOT / "fixtures/native-vault/receive-addresses.json").read_bytes()).hexdigest(),
        "checks":["fixed C layout and zero failure shape","canonical plain-UA bounds before protected access",
                  "confirmed public vault, exact returned address and external/internal/not-owned distinction",
                  "one-use address ownership without spending authority","draft exclusion and forbidden JSON command",
                  "corrupted payload terminal rejection","stale cancellation/verification preserve replacement"],
        "notEstablished":["platform protected retrieval","actual app camera/result flow","OS custody/authentication","private Vizor or physical camera exchange"]},indent=2)+"\n")
    print("Native address C ABI passed for default/rotated/internal/not-owned cases; app and physical acceptance remain separate.")


if __name__ == "__main__":
    main()
