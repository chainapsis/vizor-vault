#!/usr/bin/env python3
"""Required-check execution evidence, independent of baseline equivalence."""

from datetime import datetime, timezone
import argparse
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]

VALID_STATUSES = {"PASSED", "FAILED", "NOT_RUN"}


def build_report(expected, receipts):
    """Summarize normalized receipts; collectors validate raw artifacts first.

    Missing receipts remain visible even after an earlier command aborts. A
    baseline comparison is metadata, never a replacement for execution status.
    """
    unknown = set(receipts) - set(expected)
    if unknown:
        raise ValueError("receipts for unknown checks: " + ", ".join(sorted(unknown)))
    rows = {}
    for name, specification in expected.items():
        required = specification.get("required", True)
        if type(required) is not bool:
            raise ValueError("required must be a boolean: " + name)
        receipt = dict(receipts.get(name, {}))
        status = receipt.get("status", "NOT_RUN")
        if status not in VALID_STATUSES:
            raise ValueError("invalid check status: " + name)
        exit_code = receipt.get("exitCode")
        if exit_code is not None and type(exit_code) is not int:
            raise ValueError("exitCode must be an integer: " + name)
        # Keep observed child failures even if a collector or baseline claimed
        # success. Coverage may be NOT_RUN while its execution row is FAILED.
        if exit_code is not None and exit_code != 0:
            status = "FAILED"
        if status == "NOT_RUN":
            receipt.setdefault("reason", "no_invocation" if required else "not_selected")
        rows[name] = {**receipt, "required": required, "status": status}
        if not required:
            rows[name]["selectionReason"] = specification.get("selectionReason", "not_selected")
    failed = [name for name, row in rows.items() if row["required"] and row["status"] == "FAILED"]
    missing = [name for name, row in rows.items() if row["required"] and row["status"] == "NOT_RUN"]
    return {"checks": rows, "failedChecks": failed, "notRunChecks": missing,
            "complete": not failed and not missing}


def utc_now():
    return datetime.now(timezone.utc).isoformat()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path, value):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    temporary.replace(path)


def validate_id(check_id):
    if not re.fullmatch(r"[a-z0-9][a-z0-9_.-]*", check_id):
        raise ValueError("invalid check id: " + check_id)


def execute_step(directory, check_id, argv, cwd):
    """Execute one owned child, retaining its original exit and combined log.

    A start marker is exclusive and written before spawning. An interrupted
    process cannot leave a success receipt, and an old ID cannot be reused.
    """
    validate_id(check_id)
    directory.mkdir(parents=True, exist_ok=True)
    started = directory / (check_id + ".started.json")
    receipt_path = directory / (check_id + ".json")
    if receipt_path.exists():
        raise ValueError("duplicate step: " + check_id)
    identity = {"id": check_id, "argv": argv, "cwd": str(cwd), "started": utc_now()}
    try:
        with started.open("x") as output:
            json.dump(identity, output)
    except FileExistsError as error:
        raise ValueError("duplicate step: " + check_id) from error
    log = directory / (check_id + ".log")
    before = time.monotonic()
    with log.open("xb") as output:
        try:
            with subprocess.Popen(argv, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
                for chunk in iter(lambda: child.stdout.read1(65536), b""):
                    output.write(chunk)
                    output.flush()
                    sys.stdout.buffer.write(chunk)
                    sys.stdout.buffer.flush()
                exit_code = child.wait()
        except OSError as error:
            output.write((str(error) + "\n").encode())
            exit_code = 127
    receipt = {**identity, "ended": utc_now(), "elapsedSeconds": time.monotonic() - before,
               "exitCode": exit_code, "status": "PASSED" if exit_code == 0 else "FAILED",
               "log": log.name, "logSha256": digest(log)}
    write_json(receipt_path, receipt)
    return receipt


def read_step(directory, check_id):
    validate_id(check_id)
    receipt = directory / (check_id + ".json")
    started = directory / (check_id + ".started.json")
    if not receipt.exists():
        return {"status": "NOT_RUN", "reason": "interrupted_or_incomplete"} if started.exists() else None
    value = json.loads(receipt.read_text())
    start = json.loads(started.read_text())
    for key in ("id", "argv", "cwd", "started"):
        if value.get(key) != start.get(key):
            raise ValueError("receipt start mismatch: " + check_id)
    if value.get("id") != check_id or not value.get("ended") or type(value.get("exitCode")) is not int:
        raise ValueError("incomplete receipt: " + check_id)
    log = directory / (check_id + ".log")
    if value.get("log") != log.name or value.get("logSha256") != digest(log):
        raise ValueError("receipt log mismatch: " + check_id)
    return value


def check_coverage(outcomes, anchors):
    """Check actual test outcomes, never command success or a suite count."""
    missing, failed = [], []
    for anchor in anchors:
        found = [row for row in outcomes if row["id"] == anchor]
        if any(row["status"] == "FAILED" for row in found):
            failed.append(anchor)
        elif not found or any(row["status"] != "PASSED" for row in found):
            missing.append(anchor)
    if not outcomes and not anchors:
        missing.append("nonempty_test_selection")
    return {"status": "FAILED" if failed else "NOT_RUN" if missing else "PASSED",
            "missing": missing, "failed": failed}


def validate_registry(registry):
    if registry.get("schema") != 1:
        raise ValueError("unsupported registry schema")
    rows = registry["checks"]
    ids = [row["id"] for row in rows]
    if len(set(ids)) != len(ids):
        raise ValueError("duplicate registry check id")
    seen = set()
    for row in rows:
        validate_id(row["id"])
        if not isinstance(row.get("argv"), list) or not row["argv"]:
            raise ValueError("missing check argv: " + row["id"])
        if any(not isinstance(arg, str) or not arg for arg in row["argv"]):
            raise ValueError("invalid argv: " + row["id"])
        if not set(row.get("prerequisites", [])).issubset(seen):
            raise ValueError("unknown or later prerequisite: " + row["id"])
        if not set(row.get("contracts", [])).issubset(registry["contracts"]):
            raise ValueError("unknown check contract: " + row["id"])
        seen.add(row["id"])
    return registry


def registry_delta(base, head):
    before = {row["id"]: row for row in base["checks"]}
    after = {row["id"]: row for row in head["checks"]}
    return {"removed": sorted(before.keys() - after.keys()),
            "added": sorted(after.keys() - before.keys()),
            "changed": sorted(key for key in before.keys() & after.keys() if before[key] != after[key])}


def git(root, *args):
    return subprocess.check_output(["git", *args], cwd=root)


def source_identity(root):
    files = git(root, "ls-files", "--cached", "--others", "--exclude-standard", "-z").split(b"\0")
    hashes = {}
    for raw in sorted(set(files) - {b""}):
        path = root / os.fsdecode(raw)
        if path.is_symlink():
            value = ("symlink:" + os.readlink(path)).encode()
        elif path.is_file():
            value = path.read_bytes()
        else:
            value = b"missing"
        hashes[os.fsdecode(raw)] = hashlib.sha256(value).hexdigest()
    return {"sha": git(root, "rev-parse", "HEAD").decode().strip(),
            "tree": git(root, "rev-parse", "HEAD^{tree}").decode().strip(),
            "filesSha256": hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()}


def load_registry(root):
    return validate_registry(json.loads((root / "scripts/required-checks.json").read_text()))


def match_argv(template, argv, root, directory):
    if len(template) != len(argv):
        return False
    for expected, actual in zip(template, argv):
        if expected == "@artifact":
            path = Path(actual).resolve()
            if not path.is_relative_to((root / "artifacts").resolve()):
                return False
        elif expected == "@target":
            if actual != str(root / "target") and actual != str(root / "target/third-party"):
                return False
        elif expected == "@flutter-reporter":
            if actual != "json:" + str(directory / "flutter-events.jsonl"):
                return False
        elif expected == "@destination":
            if not re.fullmatch(r"platform=iOS Simulator,id=[0-9A-Fa-f-]{36}", actual):
                return False
        elif expected == "@config":
            if not Path(actual).is_file():
                return False
        elif expected != actual:
            return False
    return True


def initialize(root, directory, base, lane):
    if directory.exists():
        raise ValueError("run directory must be new: " + str(directory))
    registry = load_registry(root)
    base_sha = git(root, "rev-parse", "--verify", base + "^{commit}").decode().strip()
    try:
        old = json.loads(git(root, "show", base_sha + ":scripts/required-checks.json"))
        validate_registry(old)
    except subprocess.CalledProcessError:
        old = {"schema": 1, "checks": [], "contracts": {}}
    changed = set(os.fsdecode(name) for name in git(root, "diff", "--name-only", "-z", base_sha, "--").split(b"\0") if name)
    changed.update(os.fsdecode(name) for name in git(root, "ls-files", "--others", "--exclude-standard", "-z").split(b"\0") if name)
    contracts = {**old["contracts"], **registry["contracts"]}
    # Keep both sides of changed mappings, rather than letting the new mapping
    # silently exempt a contract required by the base registry.
    for key, patterns in old["contracts"].items():
        contracts[key] = sorted(set(patterns) | set(contracts.get(key, [])))
    selected = sorted(key for key, patterns in contracts.items()
                      if any(fnmatch.fnmatchcase(path, pattern) for path in changed for pattern in patterns))
    by_id = {row["id"]: row for row in old["checks"]}
    for row in registry["checks"]:
        previous = by_id.get(row["id"], {})
        by_id[row["id"]] = {**row,
            "contracts": sorted(set(previous.get("contracts", [])) | set(row.get("contracts", []))),
            "anchorSuffixes": sorted(set(previous.get("anchorSuffixes", [])) | set(row.get("anchorSuffixes", [])))}
    expected = {}
    for check_id, row in by_id.items():
        required = lane == "all" or row["lane"] == lane or bool(set(row.get("contracts", [])) & set(selected))
        expected[check_id] = {**row, "required": required,
                              "selectionReason": "requested_lane_or_changed_contract" if required else "outside_selected_scope"}
    unmapped = sorted(path for path in changed
                      if path.startswith(("app/lib/", "app/ios/", "app/android/", "crates/", "third_party/"))
                      and not any(fnmatch.fnmatchcase(path, pattern) for patterns in contracts.values() for pattern in patterns))
    manifest = {"schema": 1, "started": utc_now(), "root": str(root), "lane": lane,
                "baseSha": base_sha, "source": source_identity(root),
                "registrySha256": digest(root / "scripts/required-checks.json"),
                "registryDelta": registry_delta(old, registry), "changedPaths": sorted(changed),
                "contracts": selected, "unmappedPaths": unmapped, "expected": expected}
    directory.mkdir(parents=True)
    write_json(directory / "run.json", manifest)
    return manifest


def run_registered(root, directory, check_id, argv, cwd):
    manifest = json.loads((directory / "run.json").read_text())
    if manifest["source"] != source_identity(root):
        raise ValueError("source changed since run initialization")
    specification = manifest["expected"][check_id]
    expected_cwd = specification.get("cwd", ".")
    correct_cwd = cwd.resolve() == (root / expected_cwd).resolve()
    if expected_cwd == "@third-party":
        correct_cwd = cwd.resolve().is_relative_to((root / "artifacts").resolve()) and cwd.name == "zakura-protocol-5.4.0"
    if not correct_cwd or not match_argv(specification["argv"], argv, root, directory):
        raise ValueError("command/cwd differs from registry: " + check_id)
    for prerequisite in specification.get("prerequisites", []):
        prior = read_step(directory, prerequisite)
        if not prior or prior["status"] != "PASSED":
            raise ValueError("prerequisite did not pass: " + prerequisite)
    return execute_step(directory, check_id, argv, cwd)
