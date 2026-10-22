#!/usr/bin/env python3
"""Link synthetic host frames through the actual native scan-to-review C ABI."""

import ctypes
import importlib.util
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("mobile_abi", ROOT / "scripts/check-mobile-abi.py")
mobile_abi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mobile_abi)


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
    try:
        for order, sequence in (("ordered", frames), ("reversed", list(reversed(frames)))):
            begun = call({"op": "scanbegin", "account": account})
            assert begun["ok"] and begun["status"] == "scanning"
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
    finally:
        assert call({"op": "reset"}) == {"ok": True}
    record = {"result": "passed", "frame_count": len(frames), "cases": cases,
              "scope": "synthetic host frames -> real native reassembly -> frozen immutable review and hashes; no camera/device/signing"}
    (ROOT / "artifacts/qr-abi.json").write_text(json.dumps(record, indent=2) + "\n")
    print("QR native ABI: exact frozen review/bindings, duplicates, order, cancellation and stale frames passed.")


if __name__ == "__main__":
    main()
