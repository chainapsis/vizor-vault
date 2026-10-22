#!/usr/bin/env python3
"""Exercise the native address ABI with the public confirmed vault fixture."""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[1]
TYPES = runpy.run_path(str(ROOT / "scripts/check-mobile-abi.py"))
Token, Binding, QrLifetimeLeaseResult = (
    TYPES[name] for name in ("Token", "Binding", "QrLifetimeLeaseResult"))
Buffer, FinishResult, LeaseResult = (TYPES[name] for name in ("Buffer", "FinishResult", "LeaseResult"))
ViewingInstallResult = TYPES["ViewingInstallResult"]


class AddressResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("ownership", ctypes.c_uint32),
                ("address_len", ctypes.c_uint32), ("canonical_address", ctypes.c_uint8 * 128)]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", type=Path)
    parser.add_argument("--target-dir", type=Path)
    args = parser.parse_args()
    if args.library is not None and args.target_dir is not None:
        parser.error("use either --library or --target-dir")
    output = ROOT / "artifacts/mobile-address-abi.json"
    output.unlink(missing_ok=True)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    target_dir = args.target_dir
    if target_dir is None and args.library is None:
        configured = os.environ.get("CARGO_TARGET_DIR")
        target_dir = Path(configured) if configured else ROOT / "target"
    if target_dir is not None and not target_dir.is_absolute():
        target_dir = ROOT / target_dir
    library_path = args.library or target_dir / "debug" / ("libvault_mobile" + suffix)
    library = ctypes.CDLL(str(library_path))
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_mobile_call": ([pointer, ctypes.c_size_t], Buffer),
        "vault_mobile_free": ([Buffer], None),
        "vault_address_scan_begin": ([], QrLifetimeLeaseResult),
        "vault_address_validate_candidate": ([pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_custody_verify_address": ([Token, pointer, ctypes.c_size_t], AddressResult),
        "vault_viewing_install_begin": ([], ViewingInstallResult),
        "vault_custody_viewing_install_prepare": ([Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_viewing_install_commit": ([Token], ctypes.c_uint32),
        "vault_viewing_install_cancel": ([Token], ctypes.c_uint32),
        "vault_viewing_invalidate": ([], ctypes.c_uint32),
        "vault_viewing_status": ([], ctypes.c_uint32),
        "vault_native_cancel_handle": ([Token], ctypes.c_uint32),
        "vault_native_begin": ([Binding], LeaseResult),
        "vault_custody_create": ([], LeaseResult),
        "vault_custody_restore": ([pointer, ctypes.c_size_t], LeaseResult),
        "vault_custody_challenge": ([Token], FinishResult),
        "vault_custody_confirm": ([Token, pointer, ctypes.c_size_t], FinishResult),
        "vault_custody_abort": ([Token], ctypes.c_uint32),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(AddressResult) == 140 and AddressResult.canonical_address.offset == 12
    assert ctypes.sizeof(QrLifetimeLeaseResult) == 44

    def bytes_array(data):
        return (ctypes.c_uint8 * len(data)).from_buffer_copy(data)

    def call(command):
        encoded = json.dumps(command).encode()
        source = bytes_array(encoded)
        result = library.vault_mobile_call(source, len(source))
        try:
            assert result.data and 0 < result.len <= 256 * 1024
            return json.loads(ctypes.string_at(result.data, result.len))
        finally:
            library.vault_mobile_free(result)
            ctypes.memset(source, 0, len(source))

    def take(result):
        try:
            assert result.status == 0 and result.response.data and 0 < result.response.len <= 80
            return ctypes.string_at(result.response.data, result.response.len)
        finally:
            library.vault_mobile_free(result.response)

    def begin():
        result = library.vault_address_scan_begin()
        assert result.status == 0 and any(result.lease.bytes)
        assert result.lifetime_kind == 2 and result.remaining_ms == 0
        return result.lease

    def verify(handle, address):
        source = bytes_array(address)
        try:
            return library.vault_custody_verify_address(handle, source, len(source))
        finally:
            ctypes.memset(source, 0, len(source))

    def prepare_viewing(install, data):
        # Match the native platform boundary: protected plaintext is erased
        # before the staged viewing identity is published as process Ready.
        source = bytes_array(data)
        try:
            return library.vault_custody_viewing_install_prepare(install, source, len(source))
        finally:
            ctypes.memset(source, 0, len(source))

    def install_viewing(data):
        begun = library.vault_viewing_install_begin()
        assert begun.status == 0 and any(begun.install.bytes)
        assert library.vault_viewing_status() == 4
        assert prepare_viewing(begun.install, data) == 0
        assert library.vault_viewing_status() == 4
        assert library.vault_viewing_install_commit(begun.install) == 0
        assert library.vault_viewing_status() == 0
        return begun.install

    def failed(result, expected):
        assert result.status == expected and result.ownership == 0 and result.address_len == 0
        assert not any(result.canonical_address)

    assert call({"op":"reset"}) == {"ok":True}
    words = bytes_array(b"\0\0" * 23 + b"\0\x66")
    payload = None
    results = []
    try:
        draft = library.vault_custody_restore(words, len(words))
        assert draft.status == 0
        occupied = library.vault_address_scan_begin()
        assert occupied.status == 4 and not any(occupied.lease.bytes)
        positions = take(library.vault_custody_challenge(draft.lease))
        assert len(positions) == 3
        answers = bytes_array(b"".join(bytes(words[position * 2:position * 2 + 2]) for position in positions))
        try:
            payload = bytes_array(take(library.vault_custody_confirm(draft.lease, answers, len(answers))))
        finally:
            ctypes.memset(answers, 0, len(answers))
        assert len(payload) == 80
        address_without_view = begin()
        unavailable_address = json.loads((ROOT / "fixtures/native-vault/receive-addresses.json").read_text())["cases"][0]["address"].encode()
        failed(verify(address_without_view, unavailable_address), 14)
        assert library.vault_native_cancel_handle(address_without_view) == 2
        install_viewing(bytes(payload))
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
            assert library.vault_address_validate_candidate(source, len(source)) == 0
            ctypes.memset(source, 0, len(source))
            # An address handle must never acquire spending authority.
            binding = Binding()
            binding.handle = handle
            assert library.vault_native_begin(binding).status == 2
            assert library.vault_custody_create().status == 4
            result = verify(handle, encoded)
            assert result.status == 0 and result.ownership == {"external":1,"internal":2,"not_owned":3}[expected[case["name"]]]
            assert bytes(result.canonical_address[:result.address_len]) == encoded
            assert not any(result.canonical_address[result.address_len:])
            failed(verify(handle, encoded), 4)
            assert not call({"op":"verifyaddress","handle":bytes(handle.bytes).hex(),"address":case["address"]})["ok"]
            assert library.vault_native_cancel_handle(handle) == 0
            ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
            results.append({"name":case["name"],"ownership":case["ownership"]})
        address = vectors["cases"][0]["address"].encode()
        malformed = [b"", b"a" * 128, b"a" * 129, b"\xff", address.upper(), b" " + address, address + b"\n", b"zcash:" + address]
        unsupported = json.loads((ROOT / "fixtures/receive-addresses.json").read_text())
        malformed += [case["address"].encode() for case in unsupported["invalid"] if case["expected_error"] != "address_not_owned"]
        for raw in malformed:
            source = bytes_array(raw)
            assert library.vault_address_validate_candidate(source, len(source)) == 1
            ctypes.memset(source, 0, len(source))
            handle = begin()
            failed(verify(handle, raw), 1)
            assert library.vault_native_cancel_handle(handle) == 0
        handle = begin()
        failed(library.vault_custody_verify_address(handle, None, 110), 1)
        assert library.vault_native_cancel_handle(handle) == 0

        invalidated = begin()
        assert library.vault_viewing_invalidate() == 0
        assert library.vault_viewing_status() == 14
        failed(verify(invalidated, address), 14)
        assert library.vault_native_cancel_handle(invalidated) == 2
        install_viewing(bytes(payload))

        pending = library.vault_viewing_install_begin()
        assert pending.status == 0
        assert prepare_viewing(pending.install, bytes(payload)) == 0
        assert library.vault_viewing_install_cancel(pending.install) == 0
        assert library.vault_viewing_install_commit(pending.install) == 15
        assert library.vault_viewing_status() == 0

        stale = begin()
        assert library.vault_native_cancel_handle(stale) == 0
        current = begin()
        failed(verify(stale, address), 2)
        assert library.vault_native_cancel_handle(stale) == 2
        result = verify(current, address)
        assert result.status == 0 and result.ownership == 1
        ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
        assert library.vault_native_cancel_handle(current) == 0
    finally:
        if payload is not None:
            ctypes.memset(payload, 0, len(payload))
        ctypes.memset(words, 0, len(words))
        assert call({"op":"reset"}) == {"ok":True}
        assert library.vault_viewing_invalidate() == 0
        assert library.vault_viewing_status() == 14
    output.parent.mkdir(exist_ok=True)
    output.write_text(json.dumps({"schema":"seal.mobile-address-abi.v1","result":"passed","syntheticOnly":True,
        "librarySha256":hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),"cases":results,
        "fixtureSha256":hashlib.sha256((ROOT / "fixtures/native-vault/receive-addresses.json").read_bytes()).hexdigest(),
        "checks":["fixed C layout and zero failure shape","canonical plain-UA bounds before protected access",
                  "confirmed public vault, exact returned address and external/internal/not-owned distinction",
                  "one-use address ownership without spending authority","draft exclusion and forbidden JSON command",
                  "process viewing unavailable and staged-not-ready rejection",
                  "prepare plaintext cleared before commit","cancelled install stale commit",
                  "viewing invalidation and payload-free address verification",
                  "stale cancellation/verification preserve replacement"],
        "notEstablished":["platform protected retrieval","actual app camera/result flow","OS custody/authentication","private Vizor or physical camera exchange"]},indent=2)+"\n")
    print("Native address C ABI passed for default/rotated/internal/not-owned cases; app and physical acceptance remain separate.")


if __name__ == "__main__":
    main()
