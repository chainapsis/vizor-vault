#!/usr/bin/env python3
"""Link synthetic host frames through the actual native scan-to-review C ABI."""

import ctypes
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("mobile_abi", ROOT / "scripts/check-mobile-abi.py")
mobile_abi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mobile_abi)


def check_lifetime(value, *, timed):
    if timed:
        assert set(value) == {"kind", "remainingMs"}, value
        assert value["kind"] == "timed"
        assert type(value["remainingMs"]) is int and 0 < value["remainingMs"] <= 120000
    else:
        assert value == {"kind": "untimed"}, value


def select_public_testnet_fixture(library):
    """Use the native platform sequence with only the fixed public BIP39 fixture."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_network_state": ([], mobile_abi.NetworkStateResult),
        "vault_network_bind_current": ([pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_network_switch_begin": ([ctypes.c_uint32, pointer, ctypes.c_size_t], mobile_abi.NetworkSwitchResult),
        "vault_network_switch_prepare": ([mobile_abi.Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_network_switch_commit": ([mobile_abi.Token], ctypes.c_uint32),
        "vault_viewing_install_begin": ([], mobile_abi.ViewingInstallResult),
        "vault_custody_viewing_install_prepare": ([mobile_abi.Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_viewing_install_commit": ([mobile_abi.Token], ctypes.c_uint32),
        "vault_custody_restore": ([pointer, ctypes.c_size_t], mobile_abi.LeaseResult),
        "vault_custody_complete_restore": ([mobile_abi.Token], mobile_abi.FinishResult),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    cold = library.vault_network_state()
    assert (cold.status, cold.network, cold.epoch) == (0, 1, 1)
    words = (ctypes.c_uint8 * 48).from_buffer_copy(bytes(46) + b"\x00\x66")
    generation = (ctypes.c_uint8 * 32).from_buffer_copy(bytes([1]) * 32)
    payload = None
    try:
        restored = library.vault_custody_restore(words, len(words))
        assert restored.status == 0
        completed = library.vault_custody_complete_restore(restored.lease)
        try:
            assert completed.status == 0 and completed.response.data and completed.response.len == 80
            payload = (ctypes.c_uint8 * 80).from_buffer_copy(
                ctypes.string_at(completed.response.data, completed.response.len),
            )
        finally:
            library.vault_mobile_free(completed.response)
        install = library.vault_viewing_install_begin()
        assert install.status == 0
        assert library.vault_custody_viewing_install_prepare(install.install, payload, len(payload)) == 0
        assert library.vault_viewing_install_commit(install.install) == 0
        assert library.vault_network_bind_current(generation, len(generation)) == 0
        switch = library.vault_network_switch_begin(2, generation, len(generation))
        assert switch.status == 0 and switch.requires_read == 1
        assert library.vault_network_switch_commit(switch.token) == 4
        assert library.vault_network_state().network == 1
        assert library.vault_network_state().epoch == cold.epoch
        assert library.vault_network_switch_prepare(switch.token, payload, len(payload)) == 0
        ctypes.memset(payload, 0, len(payload))
        assert library.vault_network_state().network == 1
        assert library.vault_network_state().epoch == cold.epoch
        assert library.vault_network_switch_commit(switch.token) == 0
        assert library.vault_network_switch_commit(switch.token) == 6
        selected = library.vault_network_state()
        assert (selected.status, selected.network, selected.epoch) == (0, 2, cold.epoch + 1)
    finally:
        ctypes.memset(words, 0, len(words))
        ctypes.memset(generation, 0, len(generation))
        if payload is not None:
            ctypes.memset(payload, 0, len(payload))


def main():
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "artifacts/qr-fixture/frames.json"
    frames = json.loads(source.read_text())["frames"]
    assert 1 < len(frames) <= 128
    assert all(isinstance(frame, str) and len(frame.encode()) <= 4096 for frame in frames)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    library = ctypes.CDLL(str(ROOT / "target/debug" / ("libvault_mobile" + suffix)))
    library.vault_mobile_call.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_mobile_call.restype = mobile_abi.Buffer
    library.vault_mobile_free.argtypes = [mobile_abi.Buffer]
    library.vault_mobile_free.restype = None
    library.vault_qr_lifetime_policy_set.argtypes = [ctypes.c_uint32]
    library.vault_qr_lifetime_policy_set.restype = mobile_abi.QrLifetimePolicyResult

    def call(command):
        encoded = json.dumps(command, separators=(",", ":")).encode()
        assert len(encoded) <= mobile_abi.CAP
        payload = (ctypes.c_uint8 * len(encoded)).from_buffer_copy(encoded)
        result = library.vault_mobile_call(payload, len(encoded))
        try:
            assert result.data and 0 < result.len <= 128 * 1024
            return json.loads(ctypes.string_at(result.data, result.len))
        finally:
            library.vault_mobile_free(result)

    fixture = ROOT / "fixtures/ordinary-send"
    account = (fixture / "account-export.cbor").read_bytes().hex()
    manifest = json.loads((fixture / "manifest.json").read_text())
    review = json.loads((fixture / "review.json").read_text())
    cases = []
    assert call({"op": "reset"}) == {"ok": True}
    assert call({"op": "scanbegin", "account": account}) == {"ok": False, "error": "wrong_network"}
    select_public_testnet_fixture(library)
    try:
        # Prototype JSON scans are transport/review checks, not custody signing.
        for order, sequence in (("ordered", frames), ("reversed", list(reversed(frames)))):
            begun = call({"op": "scanbegin", "account": account})
            assert begun["ok"] and begun["status"] == "scanning"
            check_lifetime(begun["lifetime"], timed=False)
            handle = begun["handle"]
            assert re.fullmatch("[0-9a-f]{64}", handle)
            assert call({"op": "scanbegin", "account": account})["error"] == "session_pending"
            assert call({"op": "scanframe", "handle": "0" * 64, "fragment": sequence[0]})["error"] == "invalid_handle"
            for index, fragment in enumerate(sequence):
                result = call({"op": "scanframe", "handle": handle, "fragment": fragment})
                assert result["ok"] and result["handle"] == handle
                if index == 0:
                    duplicate = call({"op": "scanframe", "handle": handle, "fragment": fragment})
                    assert duplicate["status"] == "duplicate"
                    assert duplicate["uniqueFragments"] == result["uniqueFragments"]
            assert result["review"] == review
            check_lifetime(result["lifetime"], timed=False)
            for native, frozen in (("reviewHash", "review_hash"), ("requestDigest", "request_digest"), ("effectHash", "effect_hash")):
                assert result[native] == manifest[frozen]
            assert call({"op": "review", "handle": handle}) == result
            assert call({"op": "scanframe", "handle": handle, "fragment": sequence[0]})["ok"] is False
            assert call({"op": "review", "handle": handle}) == result
            assert call({"op": "cancel", "handle": handle}) == {"ok": True}
            assert call({"op": "scanframe", "handle": handle, "fragment": sequence[0]})["error"] == "invalid_handle"
            cases.append(order)
        handle = call({"op": "scanbegin", "account": account})["handle"]
        assert call({"op": "scanframe", "handle": handle, "fragment": "not a UR"})["ok"] is False
        assert call({"op": "scanframe", "handle": handle, "fragment": frames[0]})["error"] == "invalid_handle"
        cases.append("malformed-frame-invalidates")
        assert library.vault_qr_lifetime_policy_set(1).status == 0
        timed = call({"op": "scanbegin", "account": account})
        assert timed["ok"] and timed["status"] == "scanning"
        check_lifetime(timed["lifetime"], timed=True)
        handle = timed["handle"]
        assert library.vault_qr_lifetime_policy_set(2).status == 0
        for fragment in frames:
            result = call({"op": "scanframe", "handle": handle, "fragment": fragment})
            assert result["ok"]
            check_lifetime(result["lifetime"], timed=True)
        assert result["review"] == review
        assert call({"op": "cancel", "handle": handle}) == {"ok": True}
        cases.append("captured-timed-lifetime-camel-case")
    finally:
        assert call({"op": "reset"}) == {"ok": True}
        assert library.vault_qr_lifetime_policy_set(2).status == 0
    record = {"result": "passed", "frame_count": len(frames), "cases": cases,
              "librarySha256": hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),
              "scope": "synthetic host frames -> real native reassembly -> frozen immutable review and hashes; no camera/device/signing"}
    (ROOT / "artifacts/qr-abi.json").write_text(json.dumps(record, indent=2) + "\n")
    print("QR native ABI: exact frozen review/bindings, duplicates, order, cancellation and stale frames passed.")


if __name__ == "__main__":
    main()
