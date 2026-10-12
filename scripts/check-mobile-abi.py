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


def main():
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    library = ctypes.CDLL(str(ROOT / "target/debug" / ("libseal_mobile" + suffix)))
    library.seal_mobile_call.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.seal_mobile_call.restype = Buffer
    library.seal_mobile_free.argtypes = [Buffer]
    library.seal_mobile_free.restype = None

    def call(command):
        encoded = json.dumps(command, separators=(",", ":")).encode()
        payload = (ctypes.c_uint8 * len(encoded)).from_buffer_copy(encoded)
        response = library.seal_mobile_call(payload, len(encoded))
        try:
            assert response.data and 0 < response.len <= CAP
            return json.loads(ctypes.string_at(response.data, response.len))
        finally:
            library.seal_mobile_free(response)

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
    destination = ROOT / "artifacts/mobile-abi.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "result": "passed",
        "scope": "actual host C ABI, frozen synthetic account/request; no device execution",
        "checks": ["exact G1 review and three hashes", "64-hex opaque handle",
                   "immutable repeat review", "duplicate exclusion", "forbidden operations",
                   "cancel and stale rejection", "bounded response, explicit free"],
    }, indent=2) + "\n")
    print("Mobile C ABI: actual frozen review, bindings, lifecycle and operation boundary passed.")


if __name__ == "__main__":
    main()
