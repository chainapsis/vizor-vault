#!/usr/bin/env python3
"""Inspect each mobile target independently of the online proving host."""

if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

import importlib.util
import argparse
import json
import re
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


# The standalone Flutter app had its own Cargo workspace, so the mobile
# dependency graph alone could not detect its return to source archives.
BENCH_MARKER = re.compile(
    r"qr[-_]signing[-_]bench|qr[-_]bench|vaultbench|main_bench|benchlibs|(^|/)bench/",
    re.IGNORECASE,
)


def reject_bench_targets(metadata, paths):
    for package in metadata["packages"]:
        names = [package["name"], *package["features"]]
        names.extend(target["name"] for target in package["targets"])
        for name in names:
            if BENCH_MARKER.search(name):
                raise AssertionError(f"QR bench package, feature or target: {name}")
    for path in paths:
        if BENCH_MARKER.search(path):
            raise AssertionError(f"QR bench path: {path}")


def check_product_sources(metadata):
    paths = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=ROOT, text=True,
    )
    reject_bench_targets(metadata, paths.split("\0"))
    # Scan only product inputs. Print matching paths, never payload contents.
    result = subprocess.run(
        ["git", "grep", "--untracked", "-IlEi", BENCH_MARKER.pattern, "--", "Cargo.toml",
         "app", "crates", "scripts/build-mobile-native.sh"],
        cwd=ROOT, text=True, stdout=subprocess.PIPE, check=False,
    )
    if result.returncode != 1:
        raise AssertionError(f"QR bench source check exited {result.returncode}: {result.stdout}")


def validate_mobile_privileges(metadata, reachable_packages):
    """Require mobile as the sole direct store consumer in its normal/build graph."""
    consumers = sorted(package["name"] for package in metadata["packages"]
        if package["name"] in reachable_packages
        and any(dependency["name"] == "vizor-vault-store"
                for dependency in package["dependencies"]))
    if consumers != ["vizor-vault-mobile"]:
        raise AssertionError(consumers)
    return consumers



def validate_bip39_features(enabled):
    # Native passphrase wallets use BIP39 NFKD normalization. The pinned crate's
    # alloc feature enables unicode-normalization; zeroize remains mandatory.
    assert enabled == {"alloc", "unicode-normalization", "zeroize"}, enabled


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args()
    spec = importlib.util.spec_from_file_location("signer_boundary", ROOT / "scripts/check-signer-boundary.py")
    baseline = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(baseline)
    forbidden = baseline.FORBIDDEN_FEATURES | {"native-vault", "test-authorization"}
    metadata = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--no-deps", "--format-version", "1"],
        cwd=ROOT, text=True))
    check_product_sources(metadata)
    records = []
    for target in ("aarch64-linux-android", "aarch64-apple-ios", "aarch64-apple-ios-sim"):
        command = ["cargo", "tree", "--locked", "-p", "vizor-vault-mobile", "--target", target,
                   "--edges", "normal,build", "--prefix", "none", "--format", "{p}|{f}"]
        output = subprocess.check_output(command, cwd=ROOT, text=True)
        packages = set()
        banned = baseline.FORBIDDEN_PACKAGES - baseline.device_only_packages(output)
        store_seen = False
        for line in output.splitlines():
            package, features = line.split("|", 1)
            name = package.split()[0]
            enabled = set(features.removesuffix(" (*)").split(",")) - {""}
            assert name not in banned, (target, name)
            assert not enabled & forbidden, (target, name, enabled & forbidden)
            if name == "vizor-vault-store":
                store_seen = True
            if name == "bip39":
                validate_bip39_features(enabled)
            packages.add(name)
        assert store_seen, target
        consumers = validate_mobile_privileges(metadata, packages)
        records.append({"target": target, "package_count": len(packages), "command": command,
                        "store_consumers": consumers})
    name = "mobile-boundary.json"
    destination = ROOT / "artifacts" / name
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({"result": "passed", "networks": ["mainnet", "testnet"], "targets": records,
        "store_consumers": sorted({name for record in records
            for name in record["store_consumers"]}),
        "scope": "independent normal/build feature graphs; source and final artifacts need separate inspection",
    }, indent=2) + "\n")
    print("Runtime-network mobile graphs: all three targets exclude transaction provers, database, network client and test authorization.")


if __name__ == "__main__":
    main()
