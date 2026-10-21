#!/usr/bin/env python3
"""Verify the immutable public native-vault fixtures for both derived transaction networks."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "fixtures" / "native-vault-v2"
HISTORICAL = ROOT / "fixtures" / "native-vault"
TESTNET_HASHES = {
    "account-export.cbor": "dc0f7301851bd3c0f6a8416d182afb0551337d15b578bda45f023f6a2c751292",
    "request.cbor": "52fd28cb1fbd4ccccbabc9984f5f71c1e85d2ae7e2c804a3b34dc1c092dd72fa",
    "request-frames.json": "c6d3e9fd092f8bcb57113e393df36fd8f8c06fb5b3d47d8e6203f3b3c2f19a01",
    "receive-addresses.json": "2049ee26f1a4c450ae79810f7951af19e5859622c679ab33741d95c048c63fd2",
    "manifest.json": "07b37fcbb0fcdbccb323a239f6bdec9453f5772f8f650756b670e11e8e5d4774",
}
MAINNET_FILES = {
    "mainnet-account-export.cbor",
    "mainnet-request.cbor",
    "mainnet-request-frames.json",
    "mainnet-receive-addresses.json",
    "mainnet-response.cbor",
    "mainnet-base.pczt",
    "mainnet-proven.pczt",
    "mainnet-review.json",
    "mainnet-transaction.bin",
}
# The introduction included source overlays on this base; generation metadata
# describes historical inputs, not reproducibility by the current worktree.
MAINNET_MANIFEST_SHA256 = "44db3f15e3f91643b03882ef400706e088682f6dd2b187f6aaf0449661170e07"
CANONICAL_BASE_COMMIT = "dbdafeb5419b0bbb1dc967c52db28bff3eb4e5e8"


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load(path: Path) -> dict:
    value = json.loads(path.read_text())
    if not isinstance(value, dict):
        raise ValueError(f"expected object: {path}")
    return value


def resolve_entry(manifest_path: Path, entry: dict) -> Path:
    if set(entry) != {"path", "bytes", "sha256"}:
        raise ValueError(f"invalid file commitment in {manifest_path}")
    relative = Path(entry["path"])
    if relative.is_absolute() or ".." in relative.parts and not str(relative).startswith("../../native-vault/"):
        raise ValueError(f"unbounded fixture path: {relative}")
    path = (manifest_path.parent / relative).resolve()
    if not path.is_relative_to(ROOT / "fixtures") or not path.is_file() or path.is_symlink():
        raise ValueError(f"invalid fixture file: {relative}")
    data = path.read_bytes()
    if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
        raise ValueError(f"fixture commitment mismatch: {relative}")
    return path


def verify_testnet() -> None:
    for name, expected in TESTNET_HASHES.items():
        if digest(HISTORICAL / name) != expected:
            raise ValueError(f"historical Testnet fixture changed: {name}")
    manifest_path = CATALOG / "testnet" / "testnet-manifest.json"
    manifest = load(manifest_path)
    if set(manifest) != {
        "files", "historical_fixture", "historical_manifest", "network", "schema", "synthetic_only"
    }:
        raise ValueError("unexpected Testnet catalog fields")
    if manifest["schema"] != "seal.native-vault-network-fixture.v2" or manifest["network"] != "testnet":
        raise ValueError("invalid Testnet catalog identity")
    if manifest["synthetic_only"] is not True or manifest["historical_fixture"] is not True:
        raise ValueError("Testnet catalog must bind the public historical fixture")
    if set(manifest["files"]) != set(TESTNET_HASHES) - {"manifest.json"}:
        raise ValueError("Testnet catalog file set differs")
    for entry in [manifest["historical_manifest"], *manifest["files"].values()]:
        resolve_entry(manifest_path, entry)


def verify_mainnet() -> None:
    manifest_path = CATALOG / "mainnet" / "mainnet-manifest.json"
    manifest = load(manifest_path)
    if manifest.get("schema") != "seal.native-vault-network-fixture.v2" or manifest.get("network") != "mainnet":
        raise ValueError("invalid Mainnet catalog identity")
    if manifest.get("synthetic_only") is not True or manifest.get("entropy_hex") != "00" * 32:
        raise ValueError("Mainnet catalog is not the public entropy-zero fixture")
    if manifest.get("canonical_base_commit") != CANONICAL_BASE_COMMIT:
        raise ValueError("Mainnet canonical source base differs")
    if set(manifest.get("files", {})) != MAINNET_FILES:
        raise ValueError("Mainnet catalog file set differs")
    if digest(manifest_path) != MAINNET_MANIFEST_SHA256:
        raise ValueError("immutable Mainnet manifest changed")
    for entry in manifest["files"].values():
        resolve_entry(manifest_path, entry)
    sources = manifest.get("generator_sources")
    expected_sources = {"fixture.rs", "receive_fixture.rs", "signed_fixture.rs", "vault_fixture.rs", "Cargo.lock"}
    if not isinstance(sources, dict) or set(sources) != set(expected_sources):
        raise ValueError("Mainnet generator source set differs")
    for name in expected_sources:
        entry = sources[name]
        if set(entry) != {"bytes", "sha256"} or type(entry["bytes"]) is not int or entry["bytes"] <= 0 or \
                not isinstance(entry["sha256"], str) or len(entry["sha256"]) != 64 or \
                any(character not in "0123456789abcdef" for character in entry["sha256"]):
            raise ValueError(f"invalid historical Mainnet generator metadata: {name}")


def main() -> None:
    verify_testnet()
    verify_mainnet()
    print("Native-vault network fixtures: exact Testnet history and immutable historical Mainnet corpus passed; current-generator reproducibility is not asserted.")


if __name__ == "__main__":
    main()
