#!/usr/bin/env python3
"""Read the same Flutter build input used by Dart, without exposing other flags."""

import base64
import argparse
import binascii
import os
import sys


def signer_network(defines: str, *, require_explicit: bool = False) -> str:
    if len(defines) > 16 * 1024:
        raise ValueError("Invalid Flutter build inputs")
    entries = defines.split(",") if defines else []
    if len(entries) > 64:
        raise ValueError("Invalid Flutter build inputs")
    selected = None
    for entry in entries:
        try:
            decoded = base64.b64decode(entry, validate=True).decode("utf-8")
        except (binascii.Error, UnicodeDecodeError, ValueError) as error:
            raise ValueError("Invalid Flutter build inputs") from error
        key, separator, value = decoded.partition("=")
        if not separator:
            raise ValueError("Invalid Flutter build inputs")
        if key == "SEAL_SIGNER_NETWORK":
            if selected is not None or value not in {"mainnet", "testnet"}:
                raise ValueError("Invalid signing network build input")
            selected = value
    if selected is None and require_explicit:
        raise ValueError("Release builds require an explicit SEAL_SIGNER_NETWORK")
    return selected or "testnet"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-explicit", action="store_true")
    args = parser.parse_args()
    try:
        print(signer_network(os.environ.get("DART_DEFINES", ""), require_explicit=args.require_explicit))
    except ValueError as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
