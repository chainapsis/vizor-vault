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
    "vault-test-host",
}
FORBIDDEN_FEATURES = {"circuit", "circuits", "prover", "tx-extractor", "local-prover"}


def main():
    command = [
        "cargo", "tree", "--locked", "-p", "vault-core", "--no-default-features",
        "--edges", "normal,build", "--prefix", "none", "--format", "{p}|{f}",
    ]
    output = subprocess.check_output(command, cwd=ROOT, text=True)
    violations = []
    packages = set()
    for line in output.splitlines():
        package, features = line.split("|", 1)
        name = package.split()[0]
        enabled = set(features.removesuffix(" (*)").split(",")) - {""}
        packages.add(name)
        forbidden = sorted(enabled & (FORBIDDEN_FEATURES | {"native-vault", "test-authorization"}))
        if name in FORBIDDEN_PACKAGES or forbidden:
            violations.append({"package": name, "features": forbidden})
    destination = ROOT / "artifacts" / "signer-boundary.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "command": command,
        "scope": "normal and build dependency graph, signer selected independently",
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
