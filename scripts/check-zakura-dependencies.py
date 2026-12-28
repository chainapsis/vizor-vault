#!/usr/bin/env python3
"""Require one coordinated Zakura source family across the workspace and WASM example."""

from pathlib import Path
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
VERSIONS = {
    "zakura-client-backend": "0.2.0-rc.14",
    "zakura-client-sqlite": "0.2.0-rc.14",
    "zakura-one-time-ivk": "0.2.0-rc.7",
    "zakura-pczt": "0.2.0-rc.9",
    "zakura-pir-protocol": "0.2.0-rc.7",
    "zakura-pq-keys": "0.2.0-rc.11",
    "zakura-zcash-script": "0.0.4",
    "zpq-blake2-160": "0.4.0",
    # Independently versioned transitive dependencies.
    "zakura-bento": "0.1.0",
    "zakura-bento-core": "0.1.0",
    "zakura-bento-macros": "0.1.0",
    "zakura-filters": "0.0.1-rc2",
    "zakura-sensei": "0.2.0-rc.1",
    "zakura-sensei-artifacts": "0.3.0-rc.1",
    "zakura-sensei-macros": "0.1.2-rc.1",
    "zakura-sensei-shared": "0.3.0-rc.1",
    "zakura-udon": "0.4.0-rc.1",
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
        if package.get("source") != CRATES_IO:
            errors.append(f"uncoordinated source: {name} {package['version']}")
        common = "7.0.1-rc.3" if name.startswith("zakura-") else None
        if package["version"] != VERSIONS.get(name, common):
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
