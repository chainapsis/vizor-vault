#!/usr/bin/env python3
"""Check that every vendored crate equals its crates.io tarball plus our patch.

usage: check-third-party-patches.py [CRATE_DIR]

CRATE_DIR holds the published <name>-<version>.crate files. Without it, each file
comes from Cargo's registry cache or, when it is not there, from
https://static.crates.io/crates/<name>/<name>-<version>.crate. Cargo does not
download them for the workspace because the workspace patches them to a path.

For each entry in third_party/SHA256SUMS, the tarball must match its SHA-256,
third_party/patches/<name>-<version>.patch must apply without offset, and the
result must equal third_party/<name>-<version> exactly: same files, bytes and
executable bits, and no special files.
"""

import hashlib
import io
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from typing import Optional

THIRD_PARTY = Path(__file__).resolve().parent.parent / "third_party"


def extract(data: bytes, package: str, parent: Path) -> None:
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        for member in archive.getmembers():
            parts = member.name.split("/")
            if parts[0] != package or ".." in parts or ".git" in parts:
                raise SystemExit(f"{package}: unexpected tarball member {member.name!r}")
            if member.isdir():
                continue
            if not member.isfile():
                raise SystemExit(f"{package}: special tarball member {member.name!r}")
            # Written by hand: Python 3.9 has no safe extraction filter.
            path = parent.joinpath(*parts)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(archive.extractfile(member).read())
            path.chmod(0o755 if member.mode & 0o111 else 0o644)


def apply_patch(package: str, parent: Path) -> None:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(
        GIT_CONFIG_GLOBAL="/dev/null",
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CEILING_DIRECTORIES=str(parent.parent),
    )
    patch = THIRD_PARTY / "patches" / f"{package}.patch"
    result = subprocess.run(
        ["git", "apply", "--verbose", f"--directory={package}", str(patch)],
        cwd=parent,
        env=env,
        capture_output=True,
        text=True,
    )
    output = result.stdout + result.stderr
    if result.returncode or re.search(r"\b(offset|fuzz)\b", output):
        raise SystemExit(f"{package}: patch did not apply exactly\n{output}")


def snapshot(root: Path) -> dict[str, tuple]:
    entries = {}
    for path in root.rglob("*"):
        mode = path.lstat().st_mode
        if stat.S_ISREG(mode):
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            value = ("file", digest, bool(mode & 0o111))
        elif stat.S_ISDIR(mode):
            continue
        else:
            value = ("special", stat.S_IFMT(mode))
        entries[path.relative_to(root).as_posix()] = value
    return entries


def published(package: str, crates: Optional[Path]) -> bytes:
    file = f"{package}.crate"
    if crates is not None:
        return (crates / file).read_bytes()
    cargo_home = Path(os.environ.get("CARGO_HOME") or Path.home() / ".cargo")
    for cached in sorted((cargo_home / "registry" / "cache").glob(f"*/{file}")):
        return cached.read_bytes()
    match = re.fullmatch(r"(.+)-(\d+\.\d+\.\d+.*)", package)
    if match is None:
        raise SystemExit(f"{package}: cannot tell its name from its version")
    name, version = match.groups()
    url = f"https://static.crates.io/crates/{name}/{name}-{version}.crate"
    with urllib.request.urlopen(url, timeout=60) as response:
        return response.read()


def check(package: str, expected_sha256: str, crates: Optional[Path]) -> None:
    data = published(package, crates)
    actual = hashlib.sha256(data).hexdigest()
    if actual != expected_sha256:
        raise SystemExit(f"{package}: tarball SHA-256 {actual}, expected {expected_sha256}")
    with tempfile.TemporaryDirectory(prefix="third-party-") as temporary:
        parent = Path(temporary).resolve()
        extract(data, package, parent)
        apply_patch(package, parent)
        expected = snapshot(parent / package)
    vendored = snapshot(THIRD_PARTY / package)
    differing = sorted(
        name
        for name in expected.keys() | vendored.keys()
        if expected.get(name) != vendored.get(name)
    )
    if differing:
        raise SystemExit(f"{package}: differs from tarball + patch: {differing}")
    print(f"{package}: {len(expected)} files match the published tarball plus its patch")


def main() -> None:
    if len(sys.argv) > 2:
        raise SystemExit(__doc__)
    crates = Path(sys.argv[1]) if len(sys.argv) == 2 else None
    sums = {}
    for line in (THIRD_PARTY / "SHA256SUMS").read_text().splitlines():
        digest, name = line.split()
        sums[name.removesuffix(".crate")] = digest
    vendored = {p.name for p in THIRD_PARTY.iterdir() if p.is_dir()} - {"patches"}
    patched = {p.stem for p in (THIRD_PARTY / "patches").glob("*.patch")}
    if not sums or not sums.keys() == vendored == patched:
        raise SystemExit("third_party: SHA256SUMS, patches and vendored crates disagree")
    for package in sorted(sums):
        check(package, sums[package], crates)


if __name__ == "__main__":
    main()
