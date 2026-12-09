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
Token, QrLifetimeLeaseResult = (
    TYPES[name] for name in ("Token", "QrLifetimeLeaseResult"))
Buffer, FinishResult, LeaseResult = (TYPES[name] for name in ("Buffer", "FinishResult", "LeaseResult"))
ViewingInstallResult = TYPES["ViewingInstallResult"]
NetworkStateResult = TYPES["NetworkStateResult"]
NetworkSwitchResult = TYPES["NetworkSwitchResult"]


class AddressClassification(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint32) for name in
                ("status", "category", "detected_network", "address_kind", "receiver_mask")]


class AddressResult(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint32) for name in
                ("status", "verdict", "address_kind", "active_network", "detected_network",
                 "receiver_mask", "orchard_state", "sapling_state", "transparent_state", "unsupported_mask",
                 "search_limit", "address_len")]
    _fields_.append(("original_address", ctypes.c_uint8 * 512))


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
        "vault_unified_scan_begin": ([], QrLifetimeLeaseResult),
        "vault_unified_scan_adopt_address": ([Token, pointer, ctypes.c_size_t], QrLifetimeLeaseResult),
        "vault_address_classify_candidate": ([pointer, ctypes.c_size_t], AddressClassification),
        "vault_custody_verify_address": ([Token, pointer, ctypes.c_size_t], AddressResult),
        "vault_viewing_install_begin": ([], ViewingInstallResult),
        "vault_custody_viewing_install_prepare": ([Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_viewing_install_commit": ([Token], ctypes.c_uint32),
        "vault_viewing_install_cancel": ([Token], ctypes.c_uint32),
        "vault_viewing_invalidate": ([], ctypes.c_uint32),
        "vault_viewing_status": ([], ctypes.c_uint32),
        "vault_network_state": ([], NetworkStateResult),
        "vault_network_bind_current": ([pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_network_switch_begin": ([ctypes.c_uint32, pointer, ctypes.c_size_t, pointer, ctypes.c_size_t], NetworkSwitchResult),
        "vault_network_switch_prepare": ([Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_network_switch_commit": ([Token], ctypes.c_uint32),
        "vault_native_cancel_handle": ([Token], ctypes.c_uint32),
        "vault_round_approve": ([Token, pointer, ctypes.c_size_t], QrLifetimeLeaseResult),
        "vault_signer_network": ([], ctypes.c_uint32),
        "vault_custody_create": ([], LeaseResult),
        "vault_custody_restore": ([pointer, ctypes.c_size_t], LeaseResult),
        "vault_custody_complete_restore": ([Token], FinishResult),
        "vault_custody_abort": ([Token], ctypes.c_uint32),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(AddressClassification) == 20
    assert ctypes.sizeof(AddressResult) == 560 and AddressResult.original_address.offset == 48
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

    def prepare_switch(token, data):
        source = bytes_array(data)
        try:
            return library.vault_network_switch_prepare(token, source, len(source))
        finally:
            ctypes.memset(source, 0, len(source))

    def failed(result, expected):
        assert result.status == expected
        assert all(getattr(result, name) == 0 for name, _ in AddressResult._fields_[1:-1])
        assert not any(result.original_address)

    assert call({"op":"reset"}) == {"ok":True}
    assert library.vault_signer_network() == 1
    words = bytes_array(b"\0\0" * 23 + b"\0\x66")
    payload = None
    results = []
    try:
        draft = library.vault_custody_restore(words, len(words))
        assert draft.status == 0
        occupied = library.vault_address_scan_begin()
        assert occupied.status == 4 and not any(occupied.lease.bytes)
        payload = bytes_array(take(library.vault_custody_complete_restore(draft.lease)))
        assert len(payload) == 80
        address_without_view = begin()
        fixture = ROOT / "fixtures/native-vault"
        vector_path = fixture / "receive-addresses.json"
        manifest_path = fixture / "manifest.json"
        unavailable_address = json.loads((
            ROOT / "fixtures/native-vault-v2/mainnet/mainnet-receive-addresses.json"
        ).read_text())["cases"][0]["address"].encode()
        failed(verify(address_without_view, unavailable_address), 14)
        assert library.vault_native_cancel_handle(address_without_view) == 2
        install_viewing(bytes(payload))
        initial_network = library.vault_network_state()
        assert (initial_network.status, initial_network.network, initial_network.epoch) == (0, 1, 1)
        generation, authorization = TYPES["authorize_public_testnet_fixture"](library)
        switch = library.vault_network_switch_begin(2, generation, len(generation), authorization.bytes, 32)
        ctypes.memset(authorization.bytes, 0, 32)
        assert switch.status == 0 and switch.requires_read == 1
        assert library.vault_network_switch_commit(switch.token) == 4
        assert library.vault_network_state().network == 1
        assert library.vault_network_state().epoch == initial_network.epoch
        assert prepare_switch(switch.token, bytes(payload)) == 0
        assert library.vault_network_state().network == 1
        assert library.vault_network_state().epoch == initial_network.epoch
        assert library.vault_network_switch_commit(switch.token) == 0
        assert library.vault_network_switch_commit(switch.token) == 6
        selected_network = library.vault_network_state()
        assert (selected_network.status, selected_network.network) == (0, 2)
        assert selected_network.epoch == initial_network.epoch + 1
        ctypes.memset(generation, 0, len(generation))
        vectors = json.loads(vector_path.read_text())
        manifest = json.loads(manifest_path.read_text())
        assert vectors["syntheticOnly"] is True and vectors["network"] == "testnet" and vectors["accountIndex"] == 0
        assert vectors["accountCommitment"] == manifest["account_commitment"]
        expected = {"default_external":"external", "rotated_external":"external",
                    "maximum_diversifier":"external", "internal_change":"internal",
                    "other_account":"not_owned", "same_seed_account_one":"not_owned"}
        assert vectors["schema"] == "seal.native-vault-receive.v1" and len(vectors["cases"]) == len(expected)
        assert {case["name"]:case["ownership"] for case in vectors["cases"]} == expected
        assert len({case["address"] for case in vectors["cases"]}) == len(expected)
        address_len = len(vectors["cases"][0]["address"].encode("ascii"))
        assert address_len == 110
        assert all(len(case["address"].encode("ascii")) == address_len for case in vectors["cases"])
        for case in vectors["cases"]:
            handle = begin()
            encoded = case["address"].encode()
            source = bytes_array(encoded)
            classified = library.vault_address_classify_candidate(source, len(source))
            assert (classified.status, classified.category, classified.detected_network,
                    classified.address_kind, classified.receiver_mask) == (0, 1, 2, 1, 1)
            ctypes.memset(source, 0, len(source))
            # An address handle must never acquire spending authority.
            observed = bytes_array(bytes(32))
            denied = library.vault_round_approve(handle, observed, len(observed))
            assert denied.status == 2 and not any(denied.lease.bytes)
            assert library.vault_custody_create().status == 4
            result = verify(handle, encoded)
            state = {"external": 1, "internal": 2, "not_owned": 3}[expected[case["name"]]]
            verdict = {"external": 1, "internal": 2, "not_owned": 4}[expected[case["name"]]]
            assert (result.status, result.verdict, result.address_kind, result.active_network,
                    result.detected_network, result.receiver_mask, result.orchard_state,
                    result.sapling_state, result.transparent_state, result.unsupported_mask,
                    result.search_limit) == (0, verdict, 1, 2, 2, 1, state, 0, 0, 0, 0)
            assert bytes(result.original_address[:result.address_len]) == encoded
            assert not any(result.original_address[result.address_len:])
            failed(verify(handle, encoded), 4)
            assert not call({"op":"verifyaddress","handle":bytes(handle.bytes).hex(),"address":case["address"]})["ok"]
            assert library.vault_native_cancel_handle(handle) == 0
            ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
            results.append({"name":case["name"],"ownership":case["ownership"]})
        address = vectors["cases"][0]["address"].encode()
        unified = library.vault_unified_scan_begin()
        assert unified.status == 0 and any(unified.lease.bytes)
        uri = b"zcash:" + address
        source = bytes_array(uri)
        rejected = library.vault_unified_scan_adopt_address(unified.lease, source, len(source))
        ctypes.memset(source, 0, len(source))
        assert rejected.status == 1 and not any(rejected.lease.bytes)
        source = bytes_array(address)
        adopted = library.vault_unified_scan_adopt_address(unified.lease, source, len(source))
        ctypes.memset(source, 0, len(source))
        assert adopted.status == 0 and any(adopted.lease.bytes)
        assert bytes(adopted.lease.bytes) != bytes(unified.lease.bytes)
        assert library.vault_native_cancel_handle(unified.lease) == 2
        result = verify(adopted.lease, address)
        assert result.status == 0 and result.verdict == 1
        assert library.vault_native_cancel_handle(adopted.lease) == 0
        ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
        malformed = [b"", b"a" * 128, b"a" * 129, b"\xff", address.upper(), b" " + address, address + b"\n", b"zcash:" + address]
        unsupported = json.loads((ROOT / "fixtures/receive-addresses.json").read_text())
        for case in unsupported["invalid"]:
            raw = case["address"].encode()
            source = bytes_array(raw)
            classified = library.vault_address_classify_candidate(source, len(source))
            ctypes.memset(source, 0, len(source))
            assert classified.status == 0 and classified.category == 1
            assert classified.detected_network in (1, 2) and 1 <= classified.address_kind <= 6
            assert 1 <= classified.receiver_mask <= 0x1f
        for raw in malformed:
            source = bytes_array(raw)
            classified = library.vault_address_classify_candidate(source, len(source))
            assert classified.status in (0, 1)
            if classified.status == 0:
                assert classified.category in (3, 4)
                assert (classified.detected_network, classified.address_kind, classified.receiver_mask) == (0, 0, 0)
            ctypes.memset(source, 0, len(source))
            handle = begin()
            failed(verify(handle, raw), 1)
            assert library.vault_native_cancel_handle(handle) == 0
        handle = begin()
        failed(library.vault_custody_verify_address(handle, None, address_len), 1)
        assert library.vault_native_cancel_handle(handle) == 0

        invalidated = begin()
        assert library.vault_viewing_invalidate() == 0
        assert library.vault_viewing_status() == 14
        failed(verify(invalidated, address), 2)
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
        assert result.status == 0 and result.verdict == 1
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
    output.write_text(json.dumps({"schema":"vault.mobile-address-abi.v2","result":"passed","syntheticOnly":True,
        "librarySha256":hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),"cases":results,
        "fixtureSha256":hashlib.sha256(vector_path.read_bytes()).hexdigest(),
        "checks":["fixed C560 verifier and C20 classifier zero-failure shapes","bounded address classification before viewing verification",
                  "confirmed public vault, exact returned address and external/internal/not-owned distinction",
                  "one-use address ownership without spending authority","draft exclusion and forbidden JSON command",
                  "process viewing unavailable and staged-not-ready rejection",
                  "prepare plaintext cleared before commit","cancelled install stale commit",
                  "viewing invalidation and payload-free address verification",
                  "neutral invalid-input preservation and fresh exact address transfer",
                  "stale cancellation/verification preserve replacement"],
        "notEstablished":["platform protected retrieval","actual app camera/result flow","OS custody/authentication","private Vizor or physical camera exchange"]},indent=2)+"\n")
    print("Native address C ABI passed for default/rotated/internal/not-owned cases; app and physical acceptance remain separate.")


if __name__ == "__main__":
    main()
