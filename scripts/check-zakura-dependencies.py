#!/usr/bin/env python3
"""Require one coordinated Zakura source family throughout the workspace lock."""

from pathlib import Path
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
VERSIONS = {
    "zakura-client-backend": "0.2.0-rc.2",
    "zakura-client-sqlite": "0.2.0-rc.2",
    "zakura-one-time-ivk": "0.2.0-rc.2",
    "zakura-pczt": "0.2.0-rc.2",
    "zakura-pir-protocol": "0.2.0-rc.2",
    "zakura-pq-keys": "0.2.0-rc.2",
    "zakura-zcash-script": "0.0.4",
    "zpq-blake2-160": "0.4.0",
    # Independently versioned transitive dependencies.
    "zakura-bento": "0.1.0",
    "zakura-bento-core": "0.1.0",
    "zakura-bento-macros": "0.1.0",
    "zakura-filters": "0.0.1-rc1",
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
        if not name.startswith("zakura-") and name != "zpq-blake2-160":
            continue
        if name in seen:
            errors.append(f"duplicate family member: {name}")
        seen.add(name)
        if package.get("source") != CRATES_IO:
            errors.append(f"uncoordinated source: {name} {package['version']}")
        if package["version"] != VERSIONS.get(name, "7.0.0"):
            errors.append(f"unexpected version: {name} {package['version']}")
    for required in ("zakura-protocol", "zakura-primitives", "zakura-pczt", "zakura-keys"):
        if required not in seen:
            errors.append(f"missing family member: {required}")
    return errors


def main():
    lock = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--format-version", "1"], cwd=ROOT, text=True,
    ))
    errors = violations(lock, (ROOT / "third_party").exists())
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Zakura dependency family: one coordinated Common/wallet-libraries pair; no vendored patches.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
