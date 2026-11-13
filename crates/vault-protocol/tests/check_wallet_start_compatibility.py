#!/usr/bin/env python3
"""Run the actual pre-key-22 SDK against current public wallet-start vectors.

This host-only test archives the pinned local Git revision into a fresh output
directory, inserts one probe, and runs only that protocol test offline. It adds
no old decoder, fallback, migration or dependency to the product. The repository
must contain the pinned baseline history; a source-only SDK export cannot run
this historical compatibility test.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parents[3]
BASELINE = "7337dee9d3aae60ad3b76cd543caa37aa2e9c0a7"
FIXTURES = Path(__file__).resolve().parent / "fixtures/account_wallet_start"
PROBE = Path(__file__).resolve().parent / "support/pre_wallet_start_decoder.rs"


def git(*arguments):
    return subprocess.check_output(["git", *arguments], cwd=ROOT, text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True,
                        help="fresh absolute evidence directory under .worktrees")
    args = parser.parse_args()
    output = args.output
    if not output.is_absolute() or output.exists() or output.is_symlink():
        parser.error("output must be a fresh absolute path")
    common_git = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir"))
    worktrees = common_git.parent.parent / ".worktrees"
    try:
        output.resolve().relative_to(worktrees)
    except ValueError:
        parser.error("output must be under the workspace .worktrees directory")
    manifest = json.loads((FIXTURES / "manifest.json").read_text())
    if manifest["baselineCommit"] != BASELINE or git("rev-parse", BASELINE) != BASELINE:
        raise RuntimeError("baseline identity changed")
    tree = git("rev-parse", f"{BASELINE}:crates/vault-protocol")
    if tree != manifest["baselineProtocolTree"]:
        raise RuntimeError("baseline protocol source changed")
    sdk = manifest["publishedSdkPin"]
    sdk_tree = git("rev-parse", f"{sdk}:crates/vault-protocol")
    if git("rev-parse", sdk) != sdk or sdk_tree != manifest["publishedSdkProtocolTree"] or sdk_tree != tree:
        raise RuntimeError("published SDK protocol source differs from baseline")
    for case in manifest["cases"]:
        data = bytes.fromhex((FIXTURES / case["file"]).read_text().strip())
        if hashlib.sha256(data).hexdigest() != case["bodySha256"]:
            raise RuntimeError("public fixture digest changed")
    output.mkdir(parents=True)
    shutil.copyfile(PROBE, output / "probe.rs")
    environment = os.environ.copy()
    environment["CARGO_BUILD_JOBS"] = "2"
    environment["VAULT_WALLET_START_FIXTURES"] = str(FIXTURES)
    with tempfile.TemporaryDirectory(prefix="baseline-", dir=output) as temporary:
        temporary = Path(temporary)
        archive = temporary / "source.tar"
        subprocess.run(["git", "archive", "--format=tar", f"--output={archive}", BASELINE],
                       cwd=ROOT, check=True)
        source = temporary / "source"
        source.mkdir()
        with tarfile.open(archive) as contents:
            for member in contents.getmembers():
                path = PurePosixPath(member.name)
                if path.is_absolute() or ".." in path.parts or not (member.isfile() or member.isdir()):
                    raise RuntimeError("unexpected baseline archive entry")
            contents.extractall(source)
        shutil.copyfile(PROBE, source / "crates/vault-protocol/tests/wallet_start_pre_key22.rs")
        environment["CARGO_TARGET_DIR"] = str(temporary / "target")
        command = ["cargo", "test", "--locked", "--offline", "-p", "vault-protocol",
                   "--test", "wallet_start_pre_key22"]
        with (output / "test.log").open("w") as log:
            result = subprocess.run(command, cwd=source, env=environment,
                                    stdout=log, stderr=subprocess.STDOUT)
        record = {
            "baselineCommit": BASELINE, "baselineProtocolTree": tree,
            "publishedSdkPin": sdk, "publishedSdkProtocolTree": sdk_tree,
            "probeSha256": hashlib.sha256(PROBE.read_bytes()).hexdigest(),
            "fixtureManifestSha256": hashlib.sha256((FIXTURES / "manifest.json").read_bytes()).hexdigest(),
            "command": command, "exitCode": result.returncode,
            "baselineSourceAndTargetRemoved": True, "nativeOrDeviceExecution": False,
        }
    (output / "result.json").write_text(json.dumps(record, indent=2) + "\n")
    if result.returncode:
        raise SystemExit(result.returncode)
    print("PASS: exact pre-key-22 SDK accepts new account bytes and drops only key 22")


if __name__ == "__main__":
    main()
