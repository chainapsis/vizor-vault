#!/usr/bin/env python3
"""Inspect the independently selected signer's resolved dependency features."""

import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN_PACKAGES = {
    "halo2_proofs", "halo2_gadgets", "zakura-halo2-proofs", "zakura-halo2-gadgets",
    "zakura-proofs", "zcash_proofs",
    "zakura-client-backend", "zakura-client-sqlite", "zcash_client_backend",
    "zcash_client_sqlite", "rusqlite", "libsqlite3-sys", "redb", "sqlx",
    "tokio", "tonic", "reqwest", "ureq", "hyper", "hyper-util", "curl",
    "vizor-vault-test-host", "vault_qr_bench", "vault-qr-bench",
}
FORBIDDEN_FEATURES = {"circuit", "circuits", "prover", "tx-extractor", "local-prover", "qr-signing-bench"}

# Mobile intentionally depends on store. Keep these core-only exclusions out of
# FORBIDDEN_PACKAGES, which the mobile graph checker imports.
CORE_FORBIDDEN_DIRECT = {"vizor-vault-store", "getrandom", "bip39", "subtle", "argon2",
                         "chacha20poly1305", "sha2_secret", "poly1305"}
CORE_REMOVED_FEATURES = {"native-vault", "test-authorization"}
# `cargo test -p vizor-vault-core` also builds these dev-dependencies. The normal/build graph below is the
# production gate and never sees them, but the test lane does: vizor-vault-test-host pulls the host, prover,
# network and SQLite graph (and enables prover features on the shared crypto crates) into
# vizor-vault-core's tests. Any new dev-dependency must be added here on purpose, with that cost in mind.
CORE_ALLOWED_DEV_DEPENDENCIES = {"serde_json", "vizor-vault-test-host", "zakura-keys"}


# The Key Switch device prover pulls these two otherwise forbidden packages
# through orchard-legacy. Never admit the normal Halo2 transaction prover.
DEVICE_FEATURES = {
    "zakura-halo2-proofs": {"unstable-hinoki"},
    "zakura-halo2-gadgets": {"unstable-hinoki"},
    "zakura-hinoki": {"device-prover"},
    "zakura-orchard-legacy": {"device-prover", "std"},
    "zakura-orchard": {"backend-halo2", "hardware-wallet", "key-switch-device",
                       "std", "wallet", "zip32-addresses"},
}


def device_only_packages(tree):
    """A partial graph or any extra feature keeps both Halo2 bans active."""
    seen = set()
    for line in tree.splitlines():
        package, features = line.split("|", 1)
        name = package.split()[0]
        if name in DEVICE_FEATURES:
            if set(features.removesuffix(" (*)").split(",")) != DEVICE_FEATURES[name]:
                return set()
            seen.add(name)
    return seen & FORBIDDEN_PACKAGES if seen == DEVICE_FEATURES.keys() else set()


def validate_core_manifest(manifest):
    violations = []
    for name in sorted(set(manifest.get("dependencies", {})) & CORE_FORBIDDEN_DIRECT):
        # Hybrid Ironwood output reconstruction uses only this pinned configuration.
        if name == "chacha20poly1305":
            dep = manifest["dependencies"][name]
            if (dep.get("name") == name and dep.get("rename") is None
                    and dep.get("kind") is None and dep.get("req") == "=0.11.0"
                    and dep.get("uses_default_features") is False and dep.get("features") == ["zeroize"]):
                continue
        violations.append({"package": name, "features": [], "reason": "custody-only direct dependency"})
    for name in sorted(set(manifest.get("features", {})) & CORE_REMOVED_FEATURES):
        violations.append({"package": "vizor-vault-core", "features": [name], "reason": "removed custody feature"})
    for name in sorted(set(manifest.get("dev_dependencies", {})) - CORE_ALLOWED_DEV_DEPENDENCIES):
        violations.append({"package": name, "features": [], "reason": "unreviewed dev-dependency in the signer test lane"})
    return violations


def main():
    command = [
        "cargo", "tree", "--locked", "-p", "vizor-vault-core", "--no-default-features",
        "--edges", "normal,build", "--prefix", "none", "--format", "{p}|{f}",
    ]
    output = subprocess.check_output(command, cwd=ROOT, text=True)
    metadata = json.loads(subprocess.check_output(["cargo", "metadata", "--locked", "--no-deps", "--format-version", "1"], cwd=ROOT, text=True))
    package = next(package for package in metadata["packages"] if package["name"] == "vizor-vault-core")
    # Cargo reports the package identity separately from its local import alias.
    manifest = {
        "dependencies": {
            name: dependency
            for dependency in package["dependencies"]
            for name in (dependency["name"], dependency.get("rename"))
            if name is not None
        },
        "dev_dependencies": {
            dependency["name"]: dependency
            for dependency in package["dependencies"] if dependency.get("kind") == "dev"
        },
        "features": package["features"],
    }
    violations = validate_core_manifest(manifest)
    packages = set()
    banned = FORBIDDEN_PACKAGES - device_only_packages(output)
    for line in output.splitlines():
        package, features = line.split("|", 1)
        name = package.split()[0]
        enabled = set(features.removesuffix(" (*)").split(",")) - {""}
        packages.add(name)
        forbidden = sorted(enabled & (FORBIDDEN_FEATURES | {"native-vault", "test-authorization"}))
        if name in banned or name == "vizor-vault-store" or forbidden:
            violations.append({"package": name, "features": forbidden})
    destination = ROOT / "artifacts" / "signer-boundary.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "command": command,
        "scope": "normal and build dependency graph, signer selected independently; "
                 "dev-dependencies are allowlisted by name and are not part of this graph",
        "direct_dependencies": sorted(manifest.get("dependencies", {})),
        "dev_dependencies": sorted(manifest["dev_dependencies"]),
        "package_count": len(packages),
        "packages": sorted(packages),
        "violations": violations,
        "source_review_required": True,
    }, indent=2) + "\n")
    if violations:
        print(json.dumps(violations, indent=2), file=sys.stderr)
        return 1
    print(f"Signer dependency boundary: {len(packages)} packages; no forbidden package or feature.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
