"""Verify the two Vault packages and check their crates.io release provenance."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tarfile
import time
import urllib.request

REPO = "chainapsis/vizor-vault"
PROTOCOL = "vizor-vault-protocol"
CORE = "vizor-vault-core"
PACKAGES = (PROTOCOL, CORE)


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def github(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"]))


def access():
    env = os.environ
    require(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_EVENT_NAME"] == "workflow_dispatch"
            and env["GITHUB_REF"] == "refs/heads/develop" and env["GITHUB_REF_PROTECTED"] == "true",
            "Dispatch from protected develop in the Vault repository")
    allowed = env.get("CRATE_PUBLISHERS", "").split()
    require(env["GITHUB_ACTOR"] in allowed and env["GITHUB_TRIGGERING_ACTOR"] in allowed,
            "Both the original dispatcher and rerun actor must be release maintainers")
    require(github("git/ref/heads/develop")["object"]["sha"] == env["GITHUB_SHA"],
            "develop moved, review and dispatch the new commit")
    path = "environments/crates-io"
    config = github(path)
    require(config.get("can_admins_bypass") is False and any(
        rule["type"] == "required_reviewers" and rule.get("prevent_self_review") and rule.get("reviewers")
        for rule in config["protection_rules"]
    ), "Require an independent environment reviewer and disable administrator bypass")
    rules = github(path + "/deployment-branch-policies")
    require(config["deployment_branch_policy"] == {"custom_branch_policies": True, "protected_branches": False}
            and rules["total_count"] == 1
            and [(p["type"], p["name"]) for p in rules["branch_policies"]] == [("branch", "develop")],
            "Allow only the develop branch in the crates-io environment")


def release_version(packages):
    public = {p["name"]: p for p in packages if p["publish"] != []}
    require(set(public) == set(PACKAGES) and all(p["publish"] == ["crates-io"] for p in public.values()),
            "Only protocol and core may publish, exclusively to crates.io")
    version = public[PROTOCOL]["version"]
    require(public[CORE]["version"] == version and any(
        d["name"] == PROTOCOL and d["kind"] is None and d["req"] == "=" + version
        for d in public[CORE]["dependencies"]
    ), "Bump both packages and the exact core-to-protocol dependency together")
    return version


def archive_hash(archive, package, version, commit):
    prefix = f"{package}-{version}/"
    allowed = {"Cargo.toml", "Cargo.toml.orig", "Cargo.lock", ".cargo_vcs_info.json", "README.md"}
    if package == PROTOCOL:
        allowed.add("PROTOCOL.md")
    with tarfile.open(archive, "r:gz") as tar:
        for item in tar:
            path = item.name.removeprefix(prefix)
            require(item.isfile() and item.name.startswith(prefix) and ".." not in Path(path).parts
                    and (path in allowed or path.startswith("src/")), f"Unexpected public file: {item.name}")
        info = json.load(tar.extractfile(prefix + ".cargo_vcs_info.json"))
        require(info["git"]["sha1"] == commit and not info["git"].get("dirty"), "Unreviewed source")
    return hashlib.sha256(archive.read_bytes()).hexdigest()


def package(verify):
    metadata = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--no-deps"]))
    version = release_version(metadata["packages"])
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    require(commit == os.environ.get("GITHUB_SHA", commit), "Checkout differs from dispatch")
    target = Path(metadata["target_directory"]) / "package"
    if verify:
        # The pinned Cargo leaves dry-run archives under package/tmp-crate.
        command = ["cargo", "publish", "--dry-run"]
        target /= "tmp-crate"
    else:
        command = ["cargo", "package", "--no-verify"]
    subprocess.run([*command, "--locked", "--registry", "crates-io", "-p", PROTOCOL, "-p", CORE], check=True)
    hashes = {name: archive_hash(target / f"{name}-{version}.crate", name, version, commit)
              for name in PACKAGES}
    return {"sha": commit, "version": version, "checksums": hashes}


def registry(name, version):
    request = urllib.request.Request(f"https://crates.io/api/v1/crates/{name}",
                                     headers={"User-Agent": f"Vault release (https://github.com/{REPO})"})
    # Each package must already exist. A 404 here means bootstrap is incomplete.
    with urllib.request.urlopen(request, timeout=15) as response:
        versions = json.load(response)["versions"]
    return next((v for v in versions if v["num"] == version), None)


def pending(receipt):
    missing = []
    for name in PACKAGES:
        record = registry(name, receipt["version"])
        if record is None:
            missing.append(name)
        else:
            trusted = record.get("trustpub_data") or {}
            require(not record["yanked"] and record["checksum"] == receipt["checksums"][name]
                    and trusted.get("provider") == "github" and trusted.get("repository") == REPO
                    and str(trusted.get("run_id")) == os.environ["GITHUB_RUN_ID"]
                    and trusted.get("sha") == receipt["sha"], f"Unexpected publication of {name}")
            print(f"Confirmed {name} {receipt['version']} at {receipt['sha']}")
        if name == PROTOCOL:
            time.sleep(1)
    require(missing != [PROTOCOL], "Core exists without its matching protocol")
    return {2: "both", 1: "core", 0: "none"}[len(missing)]


def output(key, value):
    print(f"{key}={value}")
    if "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
            print(f"{key}={value}", file=stream)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["access", "verify", "prepare", "confirm"])
    action = parser.parse_args().action
    if action == "access":
        access()
    elif action == "verify":
        output("receipt", json.dumps(package(True), separators=(",", ":")))
    else:
        receipt = json.loads(os.environ["VERIFIED_RECEIPT"])
        require(receipt["sha"] == os.environ["GITHUB_SHA"], "Wrong release commit")
        if action == "prepare":
            require(package(False) == receipt, "Package bytes differ from the verified archives")
            output("pending", pending(receipt))
        else:
            for attempt in range(6):
                remaining = pending(receipt)
                if remaining == "none":
                    return
                if attempt < 5:
                    time.sleep(10)
            raise ValueError(f"Publication incomplete ({remaining} pending), inspect before rerunning")


if __name__ == "__main__":
    main()
