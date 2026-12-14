#!/usr/bin/env python3
"""Require one coordinated Zakura source family throughout the workspace lock."""

from pathlib import Path
import json
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
COMMON = "2f2ab0f3b9bc133db0ef0f9d9e93b286983718c9"
LIBRARIES = "baf6b11fcaec46606827bd251d0d29fc4ee477a3"
SOURCES = {
    f"git+https://github.com/zakura-core/common.git?rev={COMMON}#{COMMON}",
    f"git+https://github.com/zakura-core/wallet-libraries.git?rev={LIBRARIES}#{LIBRARIES}",
}


def violations(lock, third_party_exists):
    errors = []
    if third_party_exists:
        errors.append("third_party must be absent")
    seen = set()
    for package in lock["packages"]:
        name = package["name"]
        if not name.startswith("zakura-"):
            continue
        if name in seen:
            errors.append(f"duplicate family member: {name}")
        seen.add(name)
        if package.get("source") not in SOURCES:
            errors.append(f"uncoordinated source: {name} {package['version']}")
        if package["version"].startswith("5.4.") or "rc9." in package["version"]:
            errors.append(f"old family member: {name} {package['version']}")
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
