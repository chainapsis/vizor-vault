#!/usr/bin/env python3
"""Exercise native-only recovery viewing using the public confirmed vault."""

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
Token, Buffer, FinishResult, LeaseResult, PhraseBeginResult, QrLifetimeLeaseResult, RoundScanResult, ViewingInstallResult = (
    TYPES[name] for name in ("Token", "Buffer", "FinishResult", "LeaseResult",
                             "PhraseBeginResult", "QrLifetimeLeaseResult", "RoundScanResult", "ViewingInstallResult"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", type=Path)
    parser.add_argument("--target-dir", type=Path)
    args = parser.parse_args()
    if args.library is not None and args.target_dir is not None:
        parser.error("use either --library or --target-dir")
    report = ROOT / "artifacts/mobile-phrase-abi.json"
    report.unlink(missing_ok=True)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    target = args.target_dir or Path(os.environ.get("CARGO_TARGET_DIR", ROOT / "target"))
    if not target.is_absolute():
        target = ROOT / target
    library = ctypes.CDLL(str(args.library or target / "debug" / ("libvault_mobile" + suffix)))
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_mobile_call": ([pointer, ctypes.c_size_t], Buffer),
        "vault_mobile_free": ([Buffer], None),
        "vault_phrase_reveal_begin": ([], PhraseBeginResult),
        "vault_custody_reveal_phrase": ([Token, pointer, ctypes.c_size_t, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_native_cancel_handle": ([Token], ctypes.c_uint32),
        "vault_round_approve": ([Token, pointer, ctypes.c_size_t], QrLifetimeLeaseResult),
        "vault_round_cancel_intake": ([Token], ctypes.c_uint32),
        "vault_address_scan_begin": ([], QrLifetimeLeaseResult),
        "vault_signer_network": ([], ctypes.c_uint32),
        "vault_custody_create": ([], LeaseResult),
        "vault_custody_restore": ([pointer, ctypes.c_size_t], LeaseResult),
        "vault_custody_complete_restore": ([Token], FinishResult),
        "vault_custody_round_scan_begin": ([], RoundScanResult),
        "vault_viewing_install_begin": ([], ViewingInstallResult),
        "vault_custody_viewing_install_prepare": ([Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_viewing_install_commit": ([Token], ctypes.c_uint32),
        "vault_viewing_invalidate": ([], ctypes.c_uint32),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(PhraseBeginResult) == 36 and PhraseBeginResult.handle.offset == 4
    assert ctypes.sizeof(QrLifetimeLeaseResult) == 44

    def array(data):
        return (ctypes.c_uint8 * len(data)).from_buffer_copy(data)

    def erase(data):
        ctypes.memset(data, 0, ctypes.sizeof(data))

    def call(command):
        source = array(json.dumps(command).encode())
        result = library.vault_mobile_call(source, len(source))
        try:
            assert result.data and 0 < result.len <= 256 * 1024
            return json.loads(ctypes.string_at(result.data, result.len))
        finally:
            library.vault_mobile_free(result)
            erase(source)

    def take(result):
        try:
            assert result.status == 0 and result.response.data and 0 < result.response.len <= 80
            return array(ctypes.string_at(result.response.data, result.response.len))
        finally:
            library.vault_mobile_free(result.response)

    def begin():
        result = library.vault_phrase_reveal_begin()
        assert result.status == 0 and any(result.handle.bytes)
        return result.handle

    def pending():
        result = library.vault_phrase_reveal_begin()
        assert result.status == 4 and not any(result.handle.bytes)

    def reveal(handle, source, expected_status, length=None):
        # Canary bytes establish the exact caller-owned output extent.
        destination = array(b"\xa5" * 50)
        output = ctypes.cast(ctypes.byref(destination, 1), pointer)
        try:
            count = len(source) if length is None and source is not None else length
            status = library.vault_custody_reveal_phrase(handle, source, count, output, 48)
            assert status == expected_status
            assert destination[0] == destination[49] == 0xa5
            if status == 0:
                assert all(destination[index] == words[index - 1] for index in range(1, 49))
                assert all(int.from_bytes(destination[index:index + 2], "big") < 2048 for index in range(1, 49, 2))
            else:
                assert not any(destination[1:49])
        finally:
            erase(destination)

    assert call({"op": "reset"}) == {"ok": True}
    assert library.vault_signer_network() == 1
    words = array(b"\0\0" * 23 + b"\0\x66")
    payload = None
    try:
        draft = library.vault_custody_restore(words, len(words))
        assert draft.status == 0
        pending()
        payload = take(library.vault_custody_complete_restore(draft.lease))
        assert len(payload) == 80
        install = library.vault_viewing_install_begin()
        assert install.status == 0 and any(install.install.bytes)
        assert library.vault_custody_viewing_install_prepare(install.install, payload, len(payload)) == 0
        assert library.vault_viewing_install_commit(install.install) == 0
        handle = begin()
        pending()
        assert library.vault_custody_create().status == 4
        assert library.vault_custody_restore(words, len(words)).status == 4
        assert library.vault_address_scan_begin().status == 4
        observed = array(bytes(32))
        denied = library.vault_round_approve(handle, observed, len(observed))
        assert denied.status == 2 and not any(denied.lease.bytes)
        account = (ROOT / "fixtures/native-vault-v2/mainnet/mainnet-account-export.cbor").read_bytes().hex()
        request = library.vault_custody_round_scan_begin()
        assert request.status == 4 and not any(request.scan.bytes)
        assert call({"op": "scanbegin", "account": account}) == {"ok": False, "error": "invalid_json"}
        pending()
        for operation in ("phrase", "words", "revealphrase", "reveal", "seed", "recover"):
            assert call({"op": operation, "handle": bytes(handle.bytes).hex()}) == {"ok": False, "error": "invalid_json"}
        reveal(Token(), payload, 2)
        reveal(handle, None, 1, 80)
        for count in (0, 79, 81):
            # Wrong lengths are rejected before the protected region is read.
            reveal(handle, payload, 1, count)
        untouched = array(b"\xa5" * 49)
        try:
            assert library.vault_custody_reveal_phrase(handle, payload, len(payload), None, 48) == 1
            for count in (0, 47, 49):
                assert library.vault_custody_reveal_phrase(handle, payload, len(payload), untouched, count) == 1
                assert all(byte == 0xa5 for byte in untouched)
        finally:
            erase(untouched)
        reveal(handle, payload, 0)
        reveal(handle, payload, 4)
        pending()
        assert library.vault_native_cancel_handle(handle) == 0
        reveal(handle, payload, 2)

        for offset in (0, 8, 10, 11, 15, 16, 48, 79):
            bad = array(bytes(payload))
            bad[offset] ^= 1
            handle = begin()
            try:
                reveal(handle, bad, 1)
                reveal(handle, payload, 2)
                assert library.vault_native_cancel_handle(handle) == 2
            finally:
                erase(bad)

        stale = begin()
        assert library.vault_native_cancel_handle(stale) == 0
        current = begin()
        reveal(stale, payload, 2)
        assert library.vault_native_cancel_handle(stale) == 2
        reveal(current, payload, 0)
        assert library.vault_native_cancel_handle(current) == 0
        address = library.vault_address_scan_begin()
        assert address.status == 0
        pending()
        assert library.vault_native_cancel_handle(address.lease) == 0
        request = library.vault_custody_round_scan_begin()
        assert request.status == 0 and any(request.scan.bytes)
        pending()
        assert library.vault_round_cancel_intake(request.scan) == 0
    finally:
        if payload is not None:
            erase(payload)
        erase(words)
        assert call({"op": "reset"}) == {"ok": True}
        assert library.vault_viewing_invalidate() == 0
    report.parent.mkdir(exist_ok=True)
    report.write_text(json.dumps({
        "schema": "vault.mobile-phrase-abi.v1", "result": "passed", "syntheticOnly": True,
        "librarySha256": hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),
        "checks": ["fixed keyless begin layout and exact caller-owned 48-byte output",
                   "actual public confirmed vault and exact 24 BE English indices",
                   "zero failures, output canaries and invalid output preservation",
                   "draft/request/address mutual exclusion without spending authority",
                   "pre-admission rejection preserves one-use owner",
                   "corrupt profile, entropy or commitment consumes the operation",
                   "stale reveal/cancellation preserves replacement", "no JSON phrase getter",
                   "removed JSON scan admission rejected without replacing phrase owner"],
        "notEstablished": ["platform protected retrieval", "native phrase-viewing UI",
                           "JNI runtime delivery", "real OS authentication or capture protection"],
    }, indent=2) + "\n")
    print("Native phrase C ABI passed; native viewing UI and platform acceptance remain separate.")


if __name__ == "__main__":
    main()
