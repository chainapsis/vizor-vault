#!/usr/bin/env python3
"""Inspect each mobile target independently of the online proving host."""

import importlib.util
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    spec = importlib.util.spec_from_file_location("signer_boundary", ROOT / "scripts/check-signer-boundary.py")
    baseline = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(baseline)
    forbidden = baseline.FORBIDDEN_FEATURES | {"test-authorization"}
    records = []
    for target in ("aarch64-linux-android", "aarch64-apple-ios", "aarch64-apple-ios-sim"):
        command = ["cargo", "tree", "--locked", "-p", "seal-mobile", "--target", target,
                   "--edges", "normal,build", "--prefix", "none", "--format", "{p}|{f}"]
        output = subprocess.check_output(command, cwd=ROOT, text=True)
        packages = set()
        for line in output.splitlines():
            package, features = line.split("|", 1)
            name = package.split()[0]
            enabled = set(features.removesuffix(" (*)").split(",")) - {""}
            assert name not in baseline.FORBIDDEN_PACKAGES, (target, name)
            assert not enabled & forbidden, (target, name, enabled & forbidden)
            packages.add(name)
        records.append({"target": target, "package_count": len(packages), "command": command})
    destination = ROOT / "artifacts/mobile-boundary.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({"result": "passed", "targets": records,
        "scope": "independent normal/build feature graphs; source and final artifacts need separate inspection",
    }, indent=2) + "\n")
    print("Mobile graphs: all three targets exclude prover, database, network client and test authorization.")


if __name__ == "__main__":
    main()
