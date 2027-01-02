#!/usr/bin/env python3
"""Exercise the native address ABI with the public confirmed vault fixture."""
if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import sys

ROOT = Path(__file__).resolve().parents[1]
TYPES = runpy.run_path(str(ROOT / "scripts/check-mobile-abi.py"))
Token, Buffer, FinishResult, LeaseResult = (
    TYPES[name] for name in ("Token", "Buffer", "FinishResult", "LeaseResult"))
ViewingInstallResult = TYPES["ViewingInstallResult"]
AddressFlow = TYPES["AddressFlow"]
NetworkStateResult = TYPES["NetworkStateResult"]
NetworkSwitchResult = TYPES["NetworkSwitchResult"]


class AddressClassification(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint32) for name in
                ("status", "category", "detected_network", "address_kind", "receiver_mask")]


class AddressResult(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint32) for name in
                ("status", "verdict", "address_kind", "active_network", "detected_network",
                 "receiver_mask", "orchard_state", "sapling_state", "transparent_state", "unsupported_mask",
                 "search_limit", "orchard_keys", "address_len")]
    _fields_.append(("original_address", ctypes.c_uint8 * 2628))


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
    library_path = args.library or target_dir / "debug" / ("libvizor_vault_mobile" + suffix)
    library = ctypes.CDLL(str(library_path))
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_mobile_call": ([pointer, ctypes.c_size_t], Buffer),
        "vault_mobile_free": ([Buffer], None),
        "vault_unified_scan_adopt_address": ([ctypes.c_uint64], ctypes.c_uint32),
        "vault_address_classify_candidate": ([pointer, ctypes.c_size_t], AddressClassification),
        "vault_address_verify": ([ctypes.c_uint64], AddressResult),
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
    assert ctypes.sizeof(AddressResult) == 2680 and AddressResult.original_address.offset == 52
    assert ctypes.sizeof(LeaseResult) == 36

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
        flow = AddressFlow(library)
        assert flow.start() == 0 and flow.state() == (flow.SCANNING, 0)
        flow.start_camera()
        return flow

    def check(flow):
        assert flow.state() == (flow.CANDIDATE, 0)
        assert flow.event(flow.VERIFY).status == 0 and flow.state() == (flow.VERIFYING, 0)
        result = library.vault_address_verify(flow.ticket)
        failed(library.vault_address_verify(flow.ticket), 2)
        assert flow.event(flow.WORK_DONE).status == 0
        assert flow.state() == ((flow.PRESENTING, 0) if result.status == 0 else (flow.CLOSING, result.status))
        return result

    def verify(flow, address):
        assert flow.scan(address) == flow.CAMERA_CLOSE
        flow.close_camera()
        assert flow.event(flow.CAMERA_CLOSED).status == 0
        return check(flow)

    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    constants = dict(re.findall(r"^#define VAULT_(\w+) (\d+)u$", header, re.M))
    hybrid = json.loads((ROOT / "fixtures/native-vault/hybrid-receive-addresses.json").read_text())
    assert hybrid["syntheticOnly"] is True

    def check_hybrid(network, code):
        encoded = hybrid[network].encode("ascii")
        assert len(encoded) == int(constants[f"{network.upper()}_HYBRID_ADDRESS_BYTES"])
        flow = begin()
        result = verify(flow, encoded)
        try:
            assert (result.status, result.verdict, result.active_network, result.detected_network,
                    result.receiver_mask) == (0, 1, code, code, int(constants["ADDRESS_RECEIVER_PQ_HYBRID_IRONWOOD"]))
            assert result.address_len == len(encoded)
            assert bytes(result.original_address[:result.address_len]) == encoded
            assert not any(result.original_address[result.address_len:])
        finally:
            flow.close()
            ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))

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
        assert AddressFlow(library).start() == 4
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
        address_without_view.close()
        install_viewing(bytes(payload))
        initial_network = library.vault_network_state()
        assert (initial_network.status, initial_network.network, initial_network.epoch) == (0, 1, 1)
        check_hybrid("mainnet", 1)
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
        check_hybrid("testnet", 2)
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
            assert library.vault_custody_create().status == 4
            result = verify(handle, encoded)
            state = {"external": 1, "internal": 2, "not_owned": 3}[expected[case["name"]]]
            verdict = {"external": 1, "internal": 2, "not_owned": 4}[expected[case["name"]]]
            assert (result.status, result.verdict, result.address_kind, result.active_network,
                    result.detected_network, result.receiver_mask, result.orchard_state,
                    result.sapling_state, result.transparent_state, result.unsupported_mask,
                    result.search_limit) == (0, verdict, 1, 2, 2, 1, state, 0, 0, 0, 0)
            # These vectors come from the canonical UFVK key, never the switched one.
            assert result.orchard_keys == (0 if state == 3 else 1)
            assert bytes(result.original_address[:result.address_len]) == encoded
            assert not any(result.original_address[result.address_len:])
            assert not call({"op":"verifyaddress","handle":"00" * 32,"address":case["address"]})["ok"]
            handle.close()
            ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
            results.append({"name":case["name"],"ownership":case["ownership"]})
        address = vectors["cases"][0]["address"].encode()
        flow = AddressFlow(library, kind=4)
        started = flow.event(47)
        assert started.status == 0
        flow.start_camera()
        uri = b"zcash:" + address
        guidance = flow.scan_receipt(uri)
        assert (guidance.status, guidance.effects, guidance.dirty_owners) == (0, 0, 1 << 12)  # VAULT_DIRTY_UNIFIED_FLOW
        assert flow.state() == (1, 0)
        assert flow.scan(address) == flow.CAMERA_CLOSE
        flow.close_camera()
        assert flow.event(49).status == 0
        adopted = library.vault_unified_scan_adopt_address(flow.ticket)
        assert adopted == 0
        result = check(flow)
        assert result.status == 0 and result.verdict == 1
        flow.end()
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
            assert handle.scan(raw) == 0 and handle.state() == (handle.SCANNING, 0)
            handle.close()
        handle = begin()
        assert library.vault_flow_fragment(handle.ticket, None, address_len).effects == 0
        assert handle.state() == (handle.SCANNING, 0)
        handle.close()

        invalidated = begin()
        assert library.vault_viewing_invalidate() == 0
        assert library.vault_viewing_status() == 14
        assert invalidated.scan(address) & invalidated.CAMERA_CLOSE == invalidated.CAMERA_CLOSE
        assert invalidated.state() == (invalidated.CLOSING, 2)
        invalidated.close()
        install_viewing(bytes(payload))

        pending = library.vault_viewing_install_begin()
        assert pending.status == 0
        assert prepare_viewing(pending.install, bytes(payload)) == 0
        assert library.vault_viewing_install_cancel(pending.install) == 0
        assert library.vault_viewing_install_commit(pending.install) == 15
        assert library.vault_viewing_status() == 0

        stale = begin()
        stale.close()
        current = begin()
        assert stale.scan(address) == 0 and stale.event(stale.VERIFY).status == 2
        failed(library.vault_address_verify(stale.ticket), 2)
        result = verify(current, address)
        assert result.status == 0 and result.verdict == 1
        ctypes.memset(ctypes.addressof(result), 0, ctypes.sizeof(result))
        current.close()
    finally:
        if payload is not None:
            ctypes.memset(payload, 0, len(payload))
        ctypes.memset(words, 0, len(words))
        assert call({"op":"reset"}) == {"ok":True}
        assert library.vault_viewing_invalidate() == 0
        assert library.vault_viewing_status() == 14
    output.parent.mkdir(exist_ok=True)
    output.write_text(json.dumps({"schema":"vault.mobile-address-abi.v3","result":"passed","syntheticOnly":True,
        "librarySha256":hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),"cases":results,
        "fixtureSha256":hashlib.sha256(vector_path.read_bytes()).hexdigest(),
        "checks":["fixed C2680 verifier and C20 classifier zero-failure shapes","bounded address classification before viewing verification",
                  "mainnet and testnet hybrid address lengths and receiver mask match the generated C header",
                  "confirmed public vault, exact returned address and external/internal/not-owned distinction",
                  "one-use address ownership with no exported handle","draft exclusion and forbidden JSON command",
                  "process viewing unavailable and staged-not-ready rejection",
                  "prepare plaintext cleared before commit","cancelled install stale commit",
                  "viewing invalidation and payload-free address verification",
                  "neutral invalid-input preservation and fresh exact address transfer",
                  "stale cancellation/verification preserve replacement"],
        "notEstablished":["platform protected retrieval","actual app camera/result flow","OS custody/authentication","private Vizor or physical camera exchange"]},indent=2)+"\n")
    print("Native address C ABI passed for default/rotated/internal/not-owned cases; app and physical acceptance remain separate.")


if __name__ == "__main__":
    main()
