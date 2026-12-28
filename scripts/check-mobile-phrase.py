#!/usr/bin/env python3
"""Prevent reintroduction of post-setup word disclosure in the mobile ABI."""

if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]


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
    library = ctypes.CDLL(str(args.library or target / "debug" / ("libvizor_vault_mobile" + suffix)))
    for symbol in ("vault_phrase_reveal_begin", "vault_custody_reveal_phrase"):
        if hasattr(library, symbol):
            raise SystemExit(f"Retired recovery export present: {symbol}")
    for symbol in ("vault_setup_begin", "vault_setup_action", "vault_setup_work_done"):
        if not hasattr(library, symbol):
            raise SystemExit(f"Missing setup export: {symbol}")
    report.parent.mkdir(exist_ok=True)
    report.write_text(json.dumps({
        "schema": "vault.mobile-phrase-abi.v2", "result": "passed",
        "librarySha256": hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),
        "checks": ["setup ABI present", "post-setup phrase exports absent"],
    }, indent=2) + "\n")
    print("Verified setup-only recovery ABI.")


if __name__ == "__main__":
    main()
