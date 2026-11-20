#!/usr/bin/env python3
"""Decode fresh Flutter response pixels for the public synthetic fixture."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "artifacts/flutter-response-qr"
CASES = ("390-1.0-dark", "320-1.6-dark", "390-1.0-light")


def run(command, cwd=ROOT):
    subprocess.run(command, cwd=cwd, check=True, timeout=300)


def source_identity():
    files = [path for folder in ("app/lib", "app/assets", "app/test", "fixtures/native-vault")
             for path in (ROOT / folder).rglob("*") if path.is_file()]
    files += [ROOT / name for name in (".fvmrc", "app/pubspec.yaml", "app/pubspec.lock",
                                      "scripts/verify-flutter-response-qr.py", "Cargo.lock")]
    return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(files)}


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    (OUTPUT / "report.json").unlink(missing_ok=True)
    captures = {case: ROOT / f"artifacts/flutter-captures/signed-response-{case}.png" for case in CASES}
    for path in captures.values():
        path.unlink(missing_ok=True)
    source = source_identity()
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    run(["fvm", "flutter", "test", "--no-pub", "test/request_screen_test.dart"], ROOT / "app")
    response = ROOT / "fixtures/native-vault/response-display.cbor"
    expected = OUTPUT / "expected"
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "response-qr-fixture", str(response), str(expected)])
    frames = json.loads((expected / "frames.json").read_text())["frames"]
    if len(frames) != 1:
        raise RuntimeError("This widget capture lane requires the one-frame ordinary response fixture")
    evidence = {}
    for case, capture in captures.items():
        if not capture.is_file() or not 0 < capture.stat().st_size <= 16 * 1024 * 1024:
            raise RuntimeError("Missing or oversized fresh Flutter capture")
        pixels = capture.read_bytes()
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Flutter capture is not PNG")
        destination = OUTPUT / case
        destination.mkdir(exist_ok=True)
        shutil.copyfile(expected / "frames.json", destination / "frames.json")
        (destination / "frame-000.pgm").unlink(missing_ok=True)
        (destination / "frame-000.png").write_bytes(pixels)
        run(["swift", "scripts/decode-qr-raster.swift", str(destination)])
        run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-response-frames",
             str(destination / "decoded-frames.json"), str(response)])
        if capture.read_bytes() != pixels:
            raise RuntimeError("Capture changed during independent verification")
        evidence[case] = hashlib.sha256(pixels).hexdigest()
    if source_identity() != source or subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() != head:
        raise RuntimeError("Source identity changed during widget verification")
    (OUTPUT / "report.json").write_text(json.dumps({
        "schema": "vault.flutter-response-qr.v1", "status": "pass", "synthetic": True, "head": head,
        "sourceIdentity": source, "captures": evidence,
        "responseSha256": hashlib.sha256(response.read_bytes()).hexdigest(),
        "verified": ["fresh actual Flutter payment approval, response, scan acknowledgement and hidden-frame cleanup widgets",
                     "dark/light and narrow large-text QR pixels independently decoded",
                     "exact public response CBOR and original-PCZT signatures/proofs/finalization/effects"],
        "notEstablished": ["whole-app native signing composition", "fresh native key access in this widget lane",
                           "physical camera or OS authentication", "private Vizor integration"],
    }, indent=2) + "\n")
    print("Fresh Flutter response QR pixels independently verified; native app signing remains a separate lane.")


if __name__ == "__main__":
    main()
