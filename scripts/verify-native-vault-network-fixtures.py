#!/usr/bin/env python3
"""Verify the shared protocol-v1 native producer corpus for both networks."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import stat


ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "fixtures" / "native-producer-roundtrip"
INDEX_SHA256 = "75a7498c65098e034ee3d8e4781f9183647ccb4df4ee009ac3835a31d6f8432f"
EXPECTED_FIXTURES = {
    "testnet": {
        "testnet-ordinary", "testnet-self-payment", "testnet-maximum-no-change",
    },
    "mainnet": {
        "mainnet-ordinary", "mainnet-self-payment", "mainnet-maximum-no-change",
    },
}
def digest_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def regular_bytes(path: Path, maximum: int = 64 * 1024 * 1024) -> bytes:
    descriptor = path.open("rb")
    try:
        before = path.lstat()
        if (not stat.S_ISREG(before.st_mode) or path.is_symlink()
                or before.st_nlink != 1 or not 0 < before.st_size <= maximum):
            raise ValueError(f"invalid fixture file: {path}")
        value = descriptor.read(maximum + 1)
        after = path.lstat()
    finally:
        descriptor.close()
    identity = lambda info: (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
    if len(value) != before.st_size or len(value) > maximum or identity(before) != identity(after):
        raise ValueError(f"fixture changed while reading: {path}")
    return value


def load(path: Path) -> tuple[dict, bytes]:
    raw = regular_bytes(path, 4 * 1024 * 1024)
    try:
        value = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f"invalid fixture JSON: {path}") from error
    if not isinstance(value, dict):
        raise ValueError(f"expected object: {path}")
    return value, raw


def resolve_entry(root: Path, entry: dict, label: str) -> Path:
    if (not isinstance(entry, dict) or set(entry) != {"path", "bytes", "sha256"}
            or not isinstance(entry["path"], str)
            or type(entry["bytes"]) is not int or entry["bytes"] <= 0
            or not isinstance(entry["sha256"], str) or len(entry["sha256"]) != 64
            or any(character not in "0123456789abcdef" for character in entry["sha256"])):
        raise ValueError(f"invalid {label} commitment")
    relative = Path(entry["path"])
    if relative.is_absolute() or ".." in relative.parts:
        raise ValueError(f"unbounded {label} path")
    if not root.is_dir() or root.is_symlink():
        raise ValueError(f"invalid {label} root")
    path = root / relative
    current = root
    for part in relative.parts:
        current /= part
        if current.is_symlink():
            raise ValueError(f"symlinked {label} path")
    data = regular_bytes(path)
    if len(data) != entry["bytes"] or digest_bytes(data) != entry["sha256"]:
        raise ValueError(f"{label} commitment mismatch")
    return path


def validate_case(index_entry: dict) -> dict:
    if set(index_entry) != {"fixture", "manifest", "network"}:
        raise ValueError("invalid native producer index entry")
    fixture = index_entry["fixture"]
    network = index_entry["network"]
    if (not isinstance(fixture, str) or fixture not in EXPECTED_FIXTURES.get(network, set())
            or not fixture.startswith(network + "-")):
        raise ValueError("native producer fixture/network identity changed")
    case_root = CATALOG / fixture
    manifest_path = resolve_entry(case_root, index_entry["manifest"], "case manifest")
    if manifest_path != case_root / "manifest.json":
        raise ValueError("case manifest path changed")
    manifest, _ = load(manifest_path)
    account_ur_type = manifest.get("account_ur_type")
    request_ur_type = manifest.get("request_ur_type")
    if (manifest.get("schema") != "vizor.native-vault-roundtrip.fixture.v1"
            or manifest.get("fixture") != fixture or manifest.get("network") != network
            or not isinstance(account_ur_type, str)
            or "request_kind" in manifest or "pairing_derivation" in manifest
            or not isinstance(manifest.get("account_export_derivation"), dict)):
        raise ValueError("native producer protocol-v1 identity changed")
    namespace = account_ur_type.removesuffix("-account")
    if (not 3 <= len(namespace) <= 8
            or any(character not in "abcdefghijklmnopqrstuvwxyz0123456789-"
                   for character in namespace)
            or account_ur_type != f"{namespace}-account"
            or request_ur_type != f"{namespace}-sign-request"):
        raise ValueError("native producer UR family pair changed")
    files = manifest.get("files")
    if not isinstance(files, dict) or not {"account", "request", "response", "original"} <= set(files):
        raise ValueError("native producer file inventory is incomplete")
    if (not isinstance(files["account"], dict)
            or files["account"].get("path") != "account-export.cbor"):
        raise ValueError("native producer does not use the semantic account export")
    for name, entry in files.items():
        resolve_entry(case_root, entry, f"{fixture} {name}")
    return manifest


def load_catalog() -> dict[str, dict]:
    if not CATALOG.is_dir() or CATALOG.is_symlink():
        raise ValueError("shared native producer catalog is not a real directory")
    index_path = CATALOG / "INDEX.json"
    index, raw = load(index_path)
    if digest_bytes(raw) != INDEX_SHA256:
        raise ValueError("shared native producer index changed")
    if (set(index) != {"fixtures", "account_export_derivation", "proof_mode", "schema", "source"}
            or index["schema"] != "vizor.native-vault-roundtrip.index.v1"
            or index["proof_mode"] is not True
            or not isinstance(index["account_export_derivation"], dict)):
        raise ValueError("shared native producer index identity changed")
    fixtures = index["fixtures"]
    if not isinstance(fixtures, list) or len(fixtures) != sum(map(len, EXPECTED_FIXTURES.values())):
        raise ValueError("shared native producer fixture count changed")
    result = {}
    for entry in fixtures:
        manifest = validate_case(entry)
        fixture = entry["fixture"]
        if fixture in result:
            raise ValueError("duplicate native producer fixture")
        result[fixture] = manifest
    if set(result) != set().union(*EXPECTED_FIXTURES.values()):
        raise ValueError("shared native producer fixture set changed")
    ur_pairs = {(manifest["account_ur_type"], manifest["request_ur_type"])
                for manifest in result.values()}
    if len(ur_pairs) != 1:
        raise ValueError("native producer fixtures disagree on the SDK UR namespace")
    return result


def verify_testnet() -> None:
    manifests = load_catalog()
    if {name for name in manifests if manifests[name]["network"] == "testnet"} != EXPECTED_FIXTURES["testnet"]:
        raise ValueError("Testnet native producer corpus changed")


def verify_mainnet() -> None:
    manifests = load_catalog()
    if {name for name in manifests if manifests[name]["network"] == "mainnet"} != EXPECTED_FIXTURES["mainnet"]:
        raise ValueError("Mainnet native producer corpus changed")


def main() -> None:
    manifests = load_catalog()
    print(f"Native producer protocol-v1 fixtures: {len(manifests)} exact Mainnet/Testnet cases passed.")


if __name__ == "__main__":
    main()
