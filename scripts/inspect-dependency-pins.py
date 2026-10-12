#!/usr/bin/env python3
"""Record lockfile checksums and source revisions, checking cached archives."""

import hashlib
import json
import os
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def main():
    lock = ROOT / "Cargo.lock"
    # Cargo-generated lockfiles use quoted scalar values for these four fields.
    # Keep this check compatible with macOS's Python 3.9 without a TOML package.
    packages = [
        {key: json.loads(value) for key, value in re.findall(
            r'^(name|version|source|checksum) = (".*")$', block, re.MULTILINE
        )}
        for block in re.split(r"(?m)^\[\[package\]\]\s*$", lock.read_text())[1:]
    ]
    cargo_directory = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo"))
    records = []
    for package in packages:
        source = package.get("source")
        if source is None:
            continue
        record = {key: package[key] for key in ("name", "version", "source", "checksum") if key in package}
        archive_name = f'{package["name"]}-{package["version"]}.crate'
        archives = list((cargo_directory / "registry" / "cache").glob(f"*/{archive_name}"))
        record["cached_archive_checked"] = False
        for archive in archives:
            observed = hashlib.sha256(archive.read_bytes()).hexdigest()
            if observed != package.get("checksum"):
                raise RuntimeError(f"Archive checksum mismatch: {archive_name}")
            record["cached_archive_checked"] = True
        vcs_files = (cargo_directory / "registry" / "src").glob(
            f'*/{package["name"]}-{package["version"]}/.cargo_vcs_info.json'
        )
        for vcs_file in vcs_files:
            record["published_source_revision"] = json.loads(vcs_file.read_text())
            break
        records.append(record)
    artifacts = ROOT / "artifacts"
    artifacts.mkdir(exist_ok=True)
    (artifacts / "dependency-pins.json").write_text(json.dumps({
        "lockfile_sha256": hashlib.sha256(lock.read_bytes()).hexdigest(),
        "note": "Cargo verifies registry checksums during acquisition. Uncached target-specific archives were not rehashed here.",
        "dependencies": records,
    }, indent=2) + "\n")
    print(f"Recorded {len(records)} dependency pins; cached registry archive hashes agree with Cargo.lock.")


if __name__ == "__main__":
    main()
