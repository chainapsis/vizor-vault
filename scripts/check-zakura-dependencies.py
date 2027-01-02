#!/usr/bin/env python3
"""Require one coordinated Zakura source family in the workspace and WASM example.

Check both the requested wallet-libraries revision and the commit Cargo resolved.
Only the test host uses the transaction wire crate.
"""

from pathlib import Path
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
WIRE = "zakura-transaction-wire"
WALLET_REV = "402b11dd864b03ee5e500e0eb9309d25e6218914"
WALLET_SOURCE = f"git+https://github.com/zakura-core/wallet-libraries?rev={WALLET_REV}"

REGISTRY_VERSIONS = {
    f"zakura-{name}": "8.0.0-alpha.14"
    for name in (
        "address", "bellman", "bls12-381", "equihash", "halo2-gadgets",
        "halo2-poseidon", "halo2-proofs", "jubjub", "keys", "note-encryption",
        "orchard", "orchard-legacy", "pairing", "pasta-curves", "primitives",
        "proofs", "protocol", "reddsa", "redjubjub", "sapling-crypto",
        "sinsemilla", "transparent", "zip321",
    )
}
WALLET_VERSIONS = {
    f"zakura-{name}": "0.3.0-alpha.2"
    for name in (
        "client-backend", "client-sqlite", "one-time-ivk", "pczt", "pir-protocol", "pq-keys",
    )
}
WALLET_VERSIONS.update({WIRE: "0.1.0", "zakura-filters": "0.0.1-rc2"})
REGISTRY_VERSIONS.update({
    "zakura-hinoki": "0.8.0",
    "zakura-zcash-script": "0.0.5",
    "zpq-blake2-144": "0.1.0-alpha.1",
    "zpq-blake2-160": "0.5.0-alpha.2",
    "zpq-blake2-core": "0.1.0-alpha.1",
})
EXPECTED = {name: (CRATES_IO, version) for name, version in REGISTRY_VERSIONS.items()}
EXPECTED.update({
    name: (f"{WALLET_SOURCE}#{WALLET_REV}", version) for name, version in WALLET_VERSIONS.items()
})


def manifest_violations(package):
    errors = []
    is_host = package["name"] == "vizor-vault-test-host"
    if is_host and not any(d["name"] == WIRE for d in package["dependencies"]):
        errors.append("test host must pin transaction wire")
    for dep in package["dependencies"]:
        name = dep["name"]
        if name == WIRE and not is_host:
            errors.append(f"unexpected transaction wire dependency: {package['name']}")
        if name in WALLET_VERSIONS:
            if dep["source"] != WALLET_SOURCE:
                errors.append(f"expected exact wallet-libraries revision: {package['name']}/{name}")
        elif name in REGISTRY_VERSIONS:
            if dep["source"] != CRATES_IO or dep["req"] != "=" + REGISTRY_VERSIONS[name]:
                errors.append(f"expected exact crates.io pin: {package['name']}/{name}")
    return errors


def violations(lock, third_party_exists):
    errors = []
    if third_party_exists:
        errors.append("third_party must be absent")
    seen = set()
    has_host = False
    for package in lock["packages"]:
        if package["id"] in lock["workspace_members"]:
            errors.extend(manifest_violations(package))
            has_host |= package["name"] == "vizor-vault-test-host"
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
    for required in (
        "zakura-protocol", "zakura-primitives", "zakura-pczt", "zakura-keys",
        "zakura-hinoki", "zakura-zcash-script",
    ):
        if required not in seen:
            errors.append(f"missing family member: {required}")
    if (WIRE in seen) != has_host:
        errors.append("transaction wire must be present only with the test host")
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
