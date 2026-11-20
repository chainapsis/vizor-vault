#!/usr/bin/env python3
"""Decode fresh native response QR matrices and verify the original PCZT."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "artifacts/response-qr"


def run(command):
    subprocess.run(command, cwd=ROOT, check=True, timeout=300)


def raster(frame):
    if not isinstance(frame, dict) or set(frame) != {"size", "modules"}:
        raise RuntimeError("Invalid native QR frame")
    size, modules = frame["size"], frame["modules"]
    if type(size) is not int or not 21 <= size <= 117 or size % 4 != 1:
        raise RuntimeError("Invalid native QR dimensions")
    if not isinstance(modules, str) or len(modules) != size * size or set(modules) - {"0", "1"}:
        raise RuntimeError("Invalid native QR modules")
    scale, quiet = 4, 4
    width = (size + 2 * quiet) * scale
    pixels = bytearray([255]) * (width * width)
    for y in range(size):
        for x in range(size):
            if modules[y * size + x] == "1":
                for row in range(scale):
                    start = ((y + quiet) * scale + row) * width + (x + quiet) * scale
                    pixels[start:start + scale] = bytes(scale)
    return f"P5\n{width} {width}\n255\n".encode() + pixels


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    (OUTPUT / "report.json").unlink(missing_ok=True)
    run(["cargo", "build", "--locked", "-p", "vault-mobile"])
    run(["python3", "scripts/check-mobile-abi.py"])
    response = ROOT / "artifacts/mobile-response.cbor"
    display = ROOT / "artifacts/mobile-response-display.json"
    if not 0 < response.stat().st_size <= 1536 or not 0 < display.stat().st_size <= 96 * 1024:
        raise RuntimeError("Missing or oversized native response/display")
    source = response.read_bytes()
    presentation = display.read_bytes()
    value = json.loads(presentation)
    if set(value) != {"ok", "kind", "protocolVersion", "requestId", "accountCommitment", "requestDigest", "reviewHash", "effectHash", "frames"}:
        raise RuntimeError("Invalid native display fields")
    if value["ok"] is not True or value["kind"] != "signingResponse" or type(value["protocolVersion"]) is not int or value["protocolVersion"] != 1:
        raise RuntimeError("Invalid native display identity")
    frames = value["frames"]
    if not isinstance(frames, list) or not 1 <= len(frames) <= 6:
        raise RuntimeError("Invalid native frame count")
    captured = OUTPUT / "response.cbor"
    captured.write_bytes(source)
    expected = OUTPUT / "expected"
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "response-qr-fixture", str(captured), str(expected)])
    rendered = OUTPUT / "native-matrices"
    rendered.mkdir(exist_ok=True)
    expected_frames = json.loads((expected / "frames.json").read_text())["frames"]
    if len(expected_frames) != len(frames):
        raise RuntimeError("Native/independent host frame counts differ")
    shutil.copyfile(expected / "frames.json", rendered / "frames.json")
    for index, frame in enumerate(frames):
        (rendered / f"frame-{index:03}.png").unlink(missing_ok=True)
        (rendered / f"frame-{index:03}.pgm").write_bytes(raster(frame))
    run(["swift", "scripts/decode-qr-raster.swift", str(rendered)])
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-response-frames", str(rendered / "decoded-frames.json"), str(captured)])
    if response.read_bytes() != source or display.read_bytes() != presentation or captured.read_bytes() != source:
        raise RuntimeError("Native input identity changed during verification")
    (OUTPUT / "report.json").write_text(json.dumps({
        "schema": "vault.native-response-qr.v1", "status": "pass", "synthetic": True,
        "frames": len(frames), "responseSha256": hashlib.sha256(source).hexdigest(),
        "displaySha256": hashlib.sha256(presentation).hexdigest(),
        "verified": ["fresh native C ABI signing and exact completed-lease conversion",
                     "actual native QR matrices rasterized with square modules and a quiet zone",
                     "independent Vision decoding and exact-original CBOR reassembly",
                     "independent original-PCZT signatures, proofs, finalization and effects"],
        "notEstablished": ["Flutter response rendering", "platform response buffer transfer",
                           "whole-app signing E2E", "camera exchange", "OS authentication", "private Vizor integration"],
    }, indent=2) + "\n")
    print("Fresh native response QR decoded and independently verified; app signing and camera remain unverified.")


if __name__ == "__main__":
    main()
