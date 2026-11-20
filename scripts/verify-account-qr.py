#!/usr/bin/env python3
"""Decode actual Flutter QR pixels and independently verify the public account."""
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "artifacts/account-qr"


def run(command, cwd=ROOT):
    subprocess.run(command, cwd=cwd, check=True, timeout=300)


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    (OUTPUT / "report.json").unlink(missing_ok=True)
    expected = OUTPUT / "expected"
    run(["cargo", "test", "--locked", "-p", "vault-mobile", "display::tests::account_display_is_bounded_and_contains_exact_encoded_qr_modules"])
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "account-qr-fixture", str(expected)])
    run(["fvm", "flutter", "test", "--no-pub", "--reporter", "expanded", "test/account_screen_test.dart"], ROOT / "app")
    for width in (308, 342, 272):
        rendered = OUTPUT / f"flutter-{width}"
        shutil.copyfile(expected / "frames.json", rendered / "frames.json")
        run(["swift", str(ROOT / "scripts/decode-qr-raster.swift"), str(rendered)])
        run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-account-frames", str(rendered / "decoded-frames.json")])
    (OUTPUT / "report.json").write_text(json.dumps({
        "schema": "vault.flutter-account-qr.v1", "status": "pass", "synthetic": True,
        "logicalWidths": [308, 342, 272], "framesPerWidth": 1,
        "verified": ["current Rust display matches frozen public DTO",
                     "actual Flutter widget raster", "macOS Vision QR decoding", "exact original public account CBOR"],
        "notEstablished": ["camera scan reliability", "paired Vizor integration", "physical privacy protection"],
    }, indent=2) + "\n")
    print("Public account QR pixels verified at three display widths; camera and companion remain unverified.")


if __name__ == "__main__":
    main()
