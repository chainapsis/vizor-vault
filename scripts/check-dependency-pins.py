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
    if dep.get("source") != "registry+https://github.com/rust-lang/crates.io-index" or dep.get("path") or dep.get("registry"):
        raise ValueError(f"{crate}/{name} must come directly from crates.io")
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


def check_cargo_source(text):
    # No patches are currently approved. Include quoted tables and dotted keys.
    if re.search(r"""(?m)^\s*\[*\s*["']?(?:patch|replace)["']?\s*[.\]=]""", text):
        raise ValueError("Cargo source overrides are not approved")


def check(packages, manifest, lock):
    if re.search(r"""(?m)^\s*['"]?dependency_overrides['"]?\s*:""", manifest):
        raise ValueError("pub dependency_overrides are not approved")
    for text in (manifest, lock):
        if re.search(r"""(?m)^\s*(?:<<:|['"](?:characters|flutter_scene|hooks|source|description|name|url|version)['"]\s*:)""", text):
            raise ValueError("ambiguous pub mapping")
    pins = {crate: cargo_pin(packages, crate, "secp256k1")
            for crate in ("vizor-vault-core", "vizor-vault-store", "vizor-vault-test-host")}
    if len(set(pins.values())) != 1:
        raise ValueError(f"secp256k1 mismatch {pins}")
    deps = section(manifest, "dependencies")
    pair = (cargo_pin(packages, "vizor-vault-store", "unicode-segmentation"),
            pub_pin(deps, "characters", 2))
    if pair != GRAPHEME_PAIR:
        raise ValueError(f"unicode-segmentation/characters expected {GRAPHEME_PAIR}, got {pair}")
    resolved = section(lock, "packages")
    for name in ("characters", "flutter_scene", "hooks"):
        expected = pub_pin(deps, name, 2)
        entry = section(resolved, name, 2)
        actual = pub_pin(entry, "version", 4)
        description = section(entry, "description", 4)
        if (only([s for s in entry.splitlines() if s.startswith("    source:")], name) != "    source: hosted"
                or not re.fullmatch(r"      name: " + name + r'\n      sha256: "?[a-f0-9]{64}"?\n      url: "https://pub\.dev"', description)):
            raise ValueError(f"{name} must be hosted on pub.dev")
        if actual != expected:
            raise ValueError(f"{name} pinned to {expected}, locked at {actual}")


# Pin the registry artifact too. Cargo metadata --no-deps only describes requirements.
LOCKED = {
    "secp256k1": ("0.33.1", "d7f404a8dab7a7a5a631e741d8699aa9c8e1d689fc26ccf897c7187565490b69"),
    "unicode-segmentation": ("1.12.0", "f6ccf251212114b54433ec949fd6a7841275f9ada20dddd2f29e9ceea4501493"),
}


def check_resolution(root):
    # This workspace has no approved Cargo config, including extensionless config.
    for name in ("config", "config.toml"):
        path = root / ".cargo" / name
        if path.exists() or path.is_symlink():
            raise ValueError(f"unapproved workspace Cargo config: {path}")
    blocks = (root / "Cargo.lock").read_text().split("[[package]]")
    for name, (version, checksum) in LOCKED.items():
        block = only([b for b in blocks if b.strip().startswith(f'name = "{name}"')], name)
        for field, value in (("version", version), ("checksum", checksum),
                             ("source", "registry+https://github.com/rust-lang/crates.io-index")):
            if re.findall(rf'(?m)^{field} = "([^"]*)"$', block) != [value]:
                raise ValueError(f"{name}: unexpected locked {field}")


def inputs():
    check_resolution(ROOT)
    if (ROOT / "app/pubspec_overrides.yaml").exists():
        raise ValueError("pubspec_overrides.yaml is not approved")
    for manifest in [ROOT / "Cargo.toml", *ROOT.glob("crates/*/Cargo.toml")]:
        check_cargo_source(manifest.read_text())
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
