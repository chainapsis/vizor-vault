#!/usr/bin/env python3
"""Check Vault's shared cryptography, grapheme and Flutter build pins offline."""
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"
GRAPHEME_PAIR = ("1.12.0", "1.4.1")


def only(values, label):
    if len(values) != 1:
        raise ValueError(f"expected one {label}, found {len(values)}")
    return values[0]


def cargo_pin(packages, crate, name):
    package = only([p for p in packages if p["name"] == crate], crate)
    dep = only([d for d in package["dependencies"]
                if d["name"] == name and d["kind"] is None], f"{crate}/{name}")
    if not re.fullmatch("=" + VERSION, dep["req"]):
        raise ValueError(f"{crate}/{name} needs an exact version, got {dep['req']}")
    return dep["req"][1:]


def section(text, key, indent=0):
    """Accept only the block mapping form used by pub and reject ambiguous keys."""
    lines = text.splitlines()
    prefix = " " * indent + key + ":"
    start = only([i for i, line in enumerate(lines) if line.startswith(prefix)], key)
    if lines[start].rstrip() != prefix:
        raise ValueError(f"expected block for {key}")
    body = []
    for line in lines[start + 1:]:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line.startswith(" " * (indent + 1)):
            break
        body.append(line)
    return "\n".join(body)


def pub_pin(text, key, indent):
    prefix = " " * indent + key + ":"
    line = only([s for s in text.splitlines() if s.startswith(prefix)], key)
    match = re.fullmatch(r"""\s+(['"]?)(""" + VERSION + r""")\1\s*""", line[len(prefix):])
    if not match:
        raise ValueError(f"{key} needs an exact version")
    return match[2]


def check(packages, manifest, lock):
    pins = {crate: cargo_pin(packages, crate, "secp256k1")
            for crate in ("vault-core", "vault-store", "vault-test-host")}
    if len(set(pins.values())) != 1:
        raise ValueError(f"secp256k1 mismatch {pins}")
    deps = section(manifest, "dependencies")
    pair = (cargo_pin(packages, "vault-store", "unicode-segmentation"),
            pub_pin(deps, "characters", 2))
    if pair != GRAPHEME_PAIR:
        raise ValueError(f"unicode-segmentation/characters expected {GRAPHEME_PAIR}, got {pair}")
    resolved = section(lock, "packages")
    for name in ("flutter_scene", "hooks"):
        expected = pub_pin(deps, name, 2)
        actual = pub_pin(section(resolved, name, 2), "version", 4)
        if actual != expected:
            raise ValueError(f"{name} pinned to {expected}, locked at {actual}")


def inputs():
    metadata = subprocess.check_output(
        ["cargo", "metadata", "--locked", "--offline", "--no-deps", "--format-version", "1"],
        cwd=ROOT,
    )
    return (json.loads(metadata)["packages"], (ROOT / "app/pubspec.yaml").read_text(),
            (ROOT / "app/pubspec.lock").read_text())


if __name__ == "__main__":
    try:
        check(*inputs())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"dependency pins failed: {error}") from error
    print("Vault dependency pins match (P08-P14)")
