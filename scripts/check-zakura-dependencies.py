#!/usr/bin/env python3
"""Require one coordinated Zakura source family in the workspace and WASM example.

The nu9 branch uses exact Git revisions until the Common 8 crates.io RC.
Check both Cargo's requested rev and resolved commit in each source ID.
"""

from pathlib import Path
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
COMMON_REV = "d13e42e5da085e49c42656e322e450e571b7eaca"
WALLET_REV = "00184698c5ec0afdeaef6d122cc3110169f07c63"
COMMON = f"git+https://github.com/zakura-core/common.git?rev={COMMON_REV}#{COMMON_REV}"
WALLET = f"git+https://github.com/zakura-core/wallet-libraries.git?rev={WALLET_REV}#{WALLET_REV}"

COMMON_VERSIONS = {
    f"zakura-{name}": "8.0.0-alpha.10"
    for name in (
        "address", "bellman", "bls12-381", "equihash", "halo2-gadgets",
        "halo2-poseidon", "halo2-proofs", "jubjub", "keys", "note-encryption",
        "orchard", "orchard-legacy", "pairing", "pasta-curves", "primitives",
        "proofs", "protocol", "reddsa", "redjubjub", "sapling-crypto",
        "sinsemilla", "transparent", "zip321",
    )
}
COMMON_VERSIONS.update({"zakura-hinoki": "0.6.0", "zakura-zcash-script": "0.0.5"})
WALLET_VERSIONS = {
    "zakura-transaction-wire": "0.1.0",
    "zakura-client-backend": "0.3.0-alpha.1",
    "zakura-client-sqlite": "0.3.0-alpha.1",
    "zakura-filters": "0.0.1-rc2",
    "zakura-one-time-ivk": "0.3.0-alpha.1",
    "zakura-pczt": "0.3.0-alpha.1",
    "zakura-pir-protocol": "0.3.0-alpha.1",
    "zakura-pq-keys": "0.3.0-alpha.1",
}
REGISTRY_VERSIONS = {
    "zpq-blake2-144": "0.1.0-alpha.1",
    "zpq-blake2-160": "0.5.0-alpha.2",
    "zpq-blake2-core": "0.1.0-alpha.1",
}
EXPECTED = {
    name: (source, version)
    for source, versions in (
        (COMMON, COMMON_VERSIONS), (WALLET, WALLET_VERSIONS), (CRATES_IO, REGISTRY_VERSIONS),
    )
    for name, version in versions.items()
}


def violations(lock, third_party_exists):
    errors = []
    if third_party_exists:
        errors.append("third_party must be absent")
    seen = set()
    for package in lock["packages"]:
        name = package["name"]
        if not name.startswith(("zakura-", "zpq-")):
            continue
        if name in seen:
            errors.append(f"duplicate family member: {name}")
        seen.add(name)
        if name not in EXPECTED:
            errors.append(f"unknown family member: {name}")
            continue
        source, version = EXPECTED[name]
        if package.get("source") != source:
            errors.append(f"uncoordinated source: {name} {package['version']}")
        if package["version"] != version:
            errors.append(f"unexpected version: {name} {package['version']}")
    for required in ("zakura-protocol", "zakura-primitives", "zakura-pczt", "zakura-keys"):
        if required not in seen:
            errors.append(f"missing family member: {required}")
    return errors


def main():
    errors = []
    for workspace in (ROOT, ROOT / "examples/wasm"):
        lock = json.loads(subprocess.check_output(
            ["cargo", "metadata", "--locked", "--format-version", "1"], cwd=workspace, text=True,
        ))
        for error in violations(lock, (workspace / "third_party").exists()):
            errors.append(f"{workspace.relative_to(ROOT)}/Cargo.lock: {error}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Zakura dependency family: one coordinated Common/wallet-libraries pair; no vendored patches.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
