#!/usr/bin/env python3
"""Inspect each mobile target independently of the online proving host."""

import importlib.util
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def validate_mobile_privileges(metadata, reachable_packages):
    """Require exclusive mobile privilege in the selected normal/build graph."""
    consumers = sorted(package["name"] for package in metadata["packages"]
        if package["name"] in reachable_packages
        and any(dependency["name"] == "seal-core" and "native-vault" in dependency["features"]
                for dependency in package["dependencies"]))
    if consumers != ["seal-mobile"]:
        raise AssertionError(consumers)
    return consumers



def validate_bip39_features(enabled):
    # Native passphrase wallets use BIP39 NFKD normalization. The pinned crate's
    # alloc feature enables unicode-normalization; zeroize remains mandatory.
    assert enabled == {"alloc", "unicode-normalization", "zeroize"}, enabled


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--network", choices=("testnet", "mainnet"), default="testnet")
    args = parser.parse_args()
    spec = importlib.util.spec_from_file_location("signer_boundary", ROOT / "scripts/check-signer-boundary.py")
    baseline = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(baseline)
    forbidden = baseline.FORBIDDEN_FEATURES | {"test-authorization"}
    metadata = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--no-deps", "--format-version", "1"],
        cwd=ROOT, text=True))
    records = []
    for target in ("aarch64-linux-android", "aarch64-apple-ios", "aarch64-apple-ios-sim"):
        command = ["cargo", "tree", "--locked", "-p", "seal-mobile", "--target", target,
                   "--no-default-features", "--features", args.network,
                   "--edges", "normal,build", "--prefix", "none", "--format", "{p}|{f}"]
        output = subprocess.check_output(command, cwd=ROOT, text=True)
        packages = set()
        native_vault_seen = False
        for line in output.splitlines():
            package, features = line.split("|", 1)
            name = package.split()[0]
            enabled = set(features.removesuffix(" (*)").split(",")) - {""}
            assert name not in baseline.FORBIDDEN_PACKAGES, (target, name)
            assert not enabled & forbidden, (target, name, enabled & forbidden)
            if "native-vault" in enabled:
                assert name == "seal-core", (target, name)
                native_vault_seen = True
            if name == "bip39":
                validate_bip39_features(enabled)
            packages.add(name)
        assert native_vault_seen, target
        consumers = validate_mobile_privileges(metadata, packages)
        records.append({"target": target, "package_count": len(packages), "command": command,
                        "privileged_core_consumers": consumers})
    name = "mobile-boundary.json" if args.network == "testnet" else "mobile-boundary-mainnet.json"
    destination = ROOT / "artifacts" / name
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({"result": "passed", "network": args.network, "targets": records,
        "privileged_core_consumers": sorted({name for record in records
            for name in record["privileged_core_consumers"]}),
        "scope": "independent normal/build feature graphs; source and final artifacts need separate inspection",
    }, indent=2) + "\n")
    print(f"{args.network} mobile graphs: all three targets exclude prover, database, network client and test authorization.")


if __name__ == "__main__":
    main()
