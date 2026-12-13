#!/usr/bin/env python3
"""Synthetic sources that check-native-status-table.py must pass or refuse."""

import importlib.util
from pathlib import Path
import sys
import tempfile

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("status_table", HERE / "check-native-status-table.py")
status_table = importlib.util.module_from_spec(spec)
spec.loader.exec_module(status_table)

RUST = """pub enum VaultNativeStatus {
    Ok = 0,
    Unavailable = 7,
    ViewingUnavailable = 14,
    SaplingNewFunds = 29,
    MixedPurpose = 30,
    ExpiryOutOfRange = 31,
}
"""
HEADER = "enum { VAULT_STATUS_OK = 0, VAULT_STATUS_UNAVAILABLE = 7, VAULT_STATUS_VIEWING_UNAVAILABLE = 14,\n" \
         "       VAULT_STATUS_SAPLING_NEW_FUNDS = 29, VAULT_STATUS_MIXED_PURPOSE = 30,\n" \
         "       VAULT_STATUS_EXPIRY_OUT_OF_RANGE = 31 };\n"
KOTLIN = """fun failure(status: Int) = when (status) {
    7, 14 -> VaultFailureCode.UNAVAILABLE
    29 -> VaultFailureCode.SAPLING_NEW_FUNDS
    30 -> VaultFailureCode.MIXED_PURPOSE
    31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
    else -> null
}
"""
SWIFT = """static func refusal(_ status: UInt32) -> Self? {
    switch status {
    case 29: return .saplingNewFunds
    case 30: return .mixedPurpose
    case 31: return .expiryOutOfRange
    default: return nil
    }
}
"""


def run(rust=RUST, header=HEADER, kotlin=KOTLIN, swift=SWIFT):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for path, text in ((status_table.RUST, rust), (status_table.HEADER, header),
                           (status_table.KOTLIN / "Status.kt", kotlin), (status_table.SWIFT / "Status.swift", swift)):
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_text(text)
        try:
            return status_table.check(root)
        except ValueError as error:
            return [str(error)]


def expect(label, errors, fragment):
    if fragment is None:
        assert errors == [], f"{label}: {errors}"
    else:
        assert any(fragment in error for error in errors), f"{label}: {errors}"
    print("ok:", label)


expect("consistent tables pass", run(), None)
expect("two Rust statuses on one number",
       run(rust=RUST.replace("ExpiryOutOfRange = 31", "ExpiryOutOfRange = 30")), "Rust status 30 is both")
expect("header disagrees with Rust",
       run(header=HEADER.replace("EXPIRY_OUT_OF_RANGE = 31", "EXPIRY_OUT_OF_RANGE = 30")),
       "VAULT_STATUS_EXPIRY_OUT_OF_RANGE = 30, Rust says 31")
expect("merged Kotlin table lists 30 twice",
       run(kotlin=KOTLIN.replace("    31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE",
                                 "    30 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE")),
       "status 30 is listed twice")
expect("Swift table keeps another branch's number",
       run(swift=SWIFT.replace("case 30: return .mixedPurpose\n", "").replace("case 31: return .expiry",
                                                                             "case 30: return .expiry")),
       "status 30 (MixedPurpose) maps to expiryOutOfRange, which is Rust status 31")
expect("a status folded into a broader failure passes",
       run(kotlin=KOTLIN.replace("7, 14 ->", "14 ->")), None)
expect("header leaves out a Rust status",
       run(header=HEADER.replace(",\n       VAULT_STATUS_EXPIRY_OUT_OF_RANGE = 31", "")),
       "header has no VAULT_STATUS_EXPIRY_OUT_OF_RANGE (Rust status 31)")
sys.exit(0)
