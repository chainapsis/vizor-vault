#!/usr/bin/env python3
"""Rebuild this delivery from only versionable source in an empty directory.

Include pending, nonignored source changes alongside tracked files, and record
per-file hashes for the exact source snapshot.
"""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def main():
    artifacts = ROOT / "artifacts"
    artifacts.mkdir(exist_ok=True)
    report = artifacts / "clean-source.json"
    report.unlink(missing_ok=True)
    names = subprocess.check_output([
        "git", "ls-files", "--cached", "--others", "--exclude-standard", "-z",
    ], cwd=ROOT).split(b"\0")
    files = sorted({name.decode() for name in names if name})
    hashes = {}
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="vault-rust-clean-") as directory:
        clean = Path(directory)
        environment = dict(os.environ)
        environment.pop("PYTHONOPTIMIZE", None)
        environment["CARGO_TARGET_DIR"] = str(clean / "target")
        (clean / "artifacts").mkdir(exist_ok=True)
        commands = [
            ["cargo", "test", "--locked", "-p", "vizor-vault-protocol"],
            ["cargo", "test", "--locked", "-p", "vizor-vault-core"],
            ["cargo", "test", "--locked", "-p", "vizor-vault-test-host"],
            ["cargo", "test", "--locked", "-p", "vizor-vault-store", "--features", "test-authorization"],
            ["cargo", "test", "--locked", "-p", "vizor-vault-mobile"],
            ["cargo", "rustc", "--locked", "-p", "vizor-vault-mobile", "--lib", "--crate-type", "cdylib"],
            ["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--bin",
             "package_signing_round_app_e2e", "--", str(clean / "artifacts/round-fixtures")],
            ["python3", "-E", "scripts/check-mobile-abi.py", "--target-dir", str(clean / "target"),
             "--round-fixtures", str(clean / "artifacts/round-fixtures")],
            ["python3", "-E", "scripts/check-mobile-address.py"],
            ["python3", "-E", "scripts/check-mobile-phrase.py"],
            ["python3", "-E", "scripts/check-mobile-boundary.py"],
            ["python3", "-E", "scripts/check-signer-boundary.py"],
        ]
        for name in files:
            source = ROOT / name
            if not source.is_file() or source.is_symlink():
                raise RuntimeError(f"Unexpected source entry: {name}")
            destination = clean / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)
            hashes[name] = hashlib.sha256(source.read_bytes()).hexdigest()
        subprocess.run(["git", "init", "--quiet"], cwd=clean, check=True)
        subprocess.run(["git", "add", "--all"], cwd=clean, check=True)
        git_environment = dict(environment)
        git_environment.update({
            "GIT_AUTHOR_DATE": "2000-01-01T00:00:00Z",
            "GIT_COMMITTER_DATE": "2000-01-01T00:00:00Z",
        })
        subprocess.run([
            "git", "-c", "user.name=Clean Source",
            "-c", "user.email=clean-source@local",
            "commit", "--quiet", "--no-gpg-sign", "-m", "clean source snapshot",
        ], cwd=clean, env=git_environment, check=True)
        for command in commands:
            subprocess.run(command, cwd=clean, env=environment, check=True)
    report.write_text(json.dumps({
        "scope": "clean Rust source snapshot including pending delivery",
        "commands": commands,
        "elapsed_seconds": time.monotonic() - started,
        "shared_inputs": "Rust toolchain and Cargo download cache; separate empty target directory",
        "excluded": "ignored goals, reviews, execution records, secrets, artifacts, build outputs",
        "files_sha256": hashes,
        "result": "passed",
    }, indent=2) + "\n")
    print(f"Clean source verification passed for {len(hashes)} files.")


if __name__ == "__main__":
    main()
