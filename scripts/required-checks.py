#!/usr/bin/env python3
"""Required-check execution evidence, independent of baseline equivalence."""

from datetime import datetime, timezone
import argparse
from collections import Counter, defaultdict
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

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
    identity = {"id": check_id, "argv": argv, "cwd": str(cwd), "started": utc_now(),
                "executable": shutil.which(argv[0]),
                "environment": {key: os.environ.get(key) for key in (
                    "PATH", "JAVA_HOME", "GRADLE_USER_HOME", "CARGO_TARGET_DIR", "RUSTUP_TOOLCHAIN",
                    "DEVELOPER_DIR", "FLUTTER_ROOT", "CARGO_BUILD_JOBS")}}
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
            if actual != str(root / "target"):
                return False
        elif expected == "@third-party-target":
            if actual != str(root / "target/third-party"):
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
        elif expected == "@output":
            if Path(actual).exists():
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
    if manifest["root"] != str(root):
        raise ValueError("run belongs to another checkout")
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
    if specification.get("format") == "flutter" and (directory / "flutter-events.jsonl").exists():
        raise ValueError("Flutter reporter path must be new")
    if specification.get("format") == "xcresult" and Path(argv[argv.index("-resultBundlePath") + 1]).exists():
        raise ValueError("xcresult bundle path must be new")
    receipt = execute_step(directory, check_id, argv, cwd)
    try:
        artifacts = []
        if specification.get("format") == "flutter":
            artifacts = [directory / "flutter-events.jsonl"]
        elif specification.get("format") == "junit":
            variant = "testE2eUnitTest" if check_id.endswith("e2e") else "testDebugUnitTest"
            locations = [root / "app/build/app/test-results" / variant,
                         root / "app/android/app/build/test-results" / variant]
            available = [path for path in locations if list(path.glob("TEST-*.xml"))]
            if len(available) != 1:
                raise ValueError("missing or ambiguous JVM output directory")
            destination = directory / (check_id + ".xml")
            destination.mkdir()
            for path in sorted(available[0].glob("TEST-*.xml")):
                if path.stat().st_mtime < datetime.fromisoformat(receipt["started"]).timestamp():
                    raise ValueError("stale JVM report: " + path.name)
                target = destination / path.name
                shutil.copyfile(path, target)
                artifacts.append(target)
        elif specification.get("format") == "xcresult":
            bundle = argv[argv.index("-resultBundlePath") + 1]
            for kind in ("summary", "tests"):
                path = directory / (check_id + "." + kind + ".json")
                value = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", kind,
                                                 "--path", bundle, "--compact"])
                path.write_bytes(value)
                artifacts.append(path)
        receipt["artifacts"] = {str(path.relative_to(directory)): digest(path) for path in artifacts}
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        receipt["collectorError"] = str(error)
    write_json(directory / (check_id + ".json"), receipt)
    return receipt


def parse_flutter(path):
    suites, tests, finished, errors = {}, {}, {}, defaultdict(list)
    terminal, gaps = False, []
    for line in path.read_text().splitlines():
        event = json.loads(line)
        kind = event["type"]
        if terminal:
            raise ValueError("Flutter event after terminal done")
        if kind == "suite":
            suite = event["suite"]
            if suite["id"] in suites:
                raise ValueError("duplicate Flutter suite ID")
            name = suite["path"].replace("\\", "/")
            name = name.rsplit("/app/", 1)[-1]
            if not name.startswith("test/"):
                raise ValueError("Flutter suite is outside app/test")
            suites[suite["id"]] = name
        elif kind == "testStart":
            test = event["test"]
            if test["id"] in tests or test["suiteID"] not in suites:
                raise ValueError("duplicate test ID or unknown Flutter suite")
            tests[test["id"]] = test
        elif kind == "testDone":
            key = event["testID"]
            if key not in tests or key in finished:
                raise ValueError("duplicate testDone or unknown Flutter test")
            finished[key] = event
        elif kind == "error":
            key = event.get("testID")
            if key not in tests:
                gaps.append("runner_error_without_test")
            errors[key].append(str(event.get("error", "")) + "\n" + str(event.get("stackTrace", "")))
        elif kind == "done":
            terminal = True
    outcomes = []
    for key, test in tests.items():
        done = finished.get(key)
        status = "NOT_RUN"
        if done:
            if done.get("result") in ("failure", "error") or errors[key]:
                status = "FAILED"
            elif done.get("skipped") or test.get("metadata", {}).get("skip"):
                status = "SKIPPED"
            elif done.get("result") == "success":
                status = "PASSED"
        if status == "NOT_RUN":
            gaps.append("unfinished_test:" + str(key))
        # Hidden load/setUp events still participate in completeness. Public
        # test identity and multiplicity are kept separately for comparisons.
        name = test["name"]
        if name.startswith("loading "):
            name = "loading " + suites[test["suiteID"]]
        outcomes.append({"id": suites[test["suiteID"]] + ": " + name,
                         "status": status, "cause": "\n".join(errors[key]),
                         "hidden": bool(done and done.get("hidden"))})
    if not terminal:
        gaps.append("missing_terminal_done")
    if not outcomes:
        gaps.append("zero_tests")
    return {"outcomes": outcomes, "complete": not gaps, "gaps": gaps}


def parse_junit(paths, variant):
    outcomes, gaps = [], []
    for path in paths:
        root = ET.parse(path).getroot()
        suites = [root] if root.tag == "testsuite" else list(root.iter("testsuite"))
        if not suites:
            gaps.append("missing_testsuite:" + path.name)
        for suite in suites:
            cases = list(suite.findall("testcase"))
            counts = Counter()
            for case in cases:
                bad = list(case.findall("failure")) + list(case.findall("error"))
                skipped = case.find("skipped") is not None
                if bad and skipped:
                    raise ValueError("JUnit case both failed and skipped")
                status = "FAILED" if bad else "SKIPPED" if skipped else "PASSED"
                counts["failures"] += len(case.findall("failure"))
                counts["errors"] += len(case.findall("error"))
                counts["skipped"] += skipped
                outcomes.append({"id": variant + ":" + case.attrib["classname"] + "/" + case.attrib["name"],
                                 "status": status,
                                 "cause": "\n".join(item.get("message", "") + "\n" + "".join(item.itertext()) for item in bad)})
            counts["tests"] = len(cases)
            for key in ("tests", "failures", "errors", "skipped"):
                if key not in suite.attrib or int(suite.attrib[key]) != counts[key]:
                    gaps.append("count_mismatch:" + path.name + ":" + key)
    if not outcomes:
        gaps.append("zero_tests")
    return {"outcomes": outcomes, "complete": not gaps, "gaps": gaps}


def parse_rust(raw):
    outcomes, gaps = [], []
    binary, pending, summaries = "unknown", [], 0
    for line in raw.splitlines():
        stripped = line.strip()
        if stripped.startswith(("Running ", "Doc-tests ")):
            if pending:
                gaps.append("missing_summary:" + binary)
                pending = []
            binary = stripped.split(" (", 1)[0]
        match = re.fullmatch(r"test (.+?) \.\.\. (ok|FAILED|ignored)(?:,.*)?", stripped)
        if match:
            name, result = match.groups()
            row = {"id": binary + "::" + name, "status": {"ok": "PASSED", "FAILED": "FAILED", "ignored": "SKIPPED"}[result], "cause": ""}
            outcomes.append(row)
            pending.append(row)
        summary = re.search(r"test result: .*? (\d+) passed; (\d+) failed; (\d+) ignored; (\d+) measured; (\d+) filtered out", stripped)
        if summary:
            passed, failed, ignored, measured, filtered = map(int, summary.groups())
            observed = Counter(row["status"] for row in pending)
            if (passed, failed, ignored) != (observed["PASSED"], observed["FAILED"], observed["SKIPPED"]):
                gaps.append("summary_mismatch:" + binary)
            if filtered or measured:
                gaps.append("filtered_or_measured_tests:" + binary)
            pending = []
            summaries += 1
    if pending or not summaries:
        gaps.append("missing_terminal_summary")
    if not outcomes:
        gaps.append("zero_tests")
    # Rust's failure block is retained verbatim as the cause. This deliberately
    # avoids normalizing away assertion values or timeout diagnostics.
    failure = raw.partition("failures:\n")[2].partition("\ntest result:")[0]
    for row in outcomes:
        if row["status"] == "FAILED":
            row["cause"] = failure
    return {"outcomes": outcomes, "complete": not gaps, "gaps": gaps}


def compare_outcomes(before, after):
    def index(rows):
        result = defaultdict(Counter)
        for row in rows:
            result[row["id"]][(row["status"], row.get("cause", ""))] += 1
        return result
    base, head = index(before), index(after)
    removed, added, changed = [], [], []
    for key in sorted(base.keys() | head.keys()):
        lost, gained = base[key] - head[key], head[key] - base[key]
        if key not in head or sum(head[key].values()) < sum(base[key].values()):
            removed.append(key)
        if key not in base:
            added.append(key)
        if lost and gained:
            changed.append(key)
    new_failures = sorted(key for key in head if any(status == "FAILED" and count > base[key][(status, cause)]
                                                    for (status, cause), count in head[key].items()))
    new_skips = sorted(key for key in head if sum(count for (status, _), count in head[key].items() if status == "SKIPPED") >
                       sum(count for (status, _), count in base[key].items() if status == "SKIPPED"))
    unfinished = sorted(key for key in head if any(status == "NOT_RUN" for status, _ in head[key]))
    # A verified failing-to-passing transition is an improvement. Other changed
    # causes, statuses, removed multiplicities and new skips stay visible.
    regressions = [key for key in changed if any(status != "PASSED" for status, _ in (head[key] - base[key]))]
    return {"status": "FAILED" if removed or new_failures or new_skips or unfinished or regressions else "PASSED",
            "removed": removed, "added": added, "changed": changed, "newFailures": new_failures,
            "newSkips": new_skips, "unfinished": unfinished}


def parse_xcresult(summary, tree):
    """Extract actual XCTest failures even when the success validator aborted.

    This inventory collector does not replace verify-ios-native-vault.py's
    required suites, skip policy, attachments or original-input validation.
    """
    cases, gaps = {}, []
    causes = defaultdict(list)
    for failure in summary.get("testFailures", []):
        causes[failure["testIdentifierString"]].append(failure["failureText"])

    def visit(value):
        if isinstance(value, list):
            for child in value:
                visit(child)
        elif isinstance(value, dict):
            if value.get("nodeType") == "Test Case":
                key = value["nodeIdentifier"]
                if key in cases:
                    raise ValueError("duplicate XCTest ID: " + key)
                result = value.get("result")
                status = {"Passed": "PASSED", "Failed": "FAILED", "Skipped": "SKIPPED"}.get(result, "NOT_RUN")
                cases[key] = {"id": key, "status": status, "cause": "\n".join(causes[key])}
                if status == "NOT_RUN":
                    gaps.append("unfinished_test:" + key)
            for key in ("children", "testNodes"):
                visit(value.get(key, []))
    visit(tree)
    counts = Counter(row["status"] for row in cases.values())
    for key, status in (("passedTests", "PASSED"), ("failedTests", "FAILED"), ("skippedTests", "SKIPPED")):
        if summary.get(key) != counts[status]:
            gaps.append("summary_mismatch:" + key)
    if summary.get("totalTestCount") != len(cases):
        gaps.append("summary_mismatch:totalTestCount")
    if not cases:
        gaps.append("zero_tests")
    return {"outcomes": list(cases.values()), "complete": not gaps, "gaps": gaps}


def collect_step(directory, check_id, specification, receipt):
    if receipt.get("collectorError"):
        raise ValueError(receipt["collectorError"])
    for name, expected in receipt.get("artifacts", {}).items():
        path = (directory / name).resolve()
        if not path.is_relative_to(directory.resolve()) or digest(path) != expected:
            raise ValueError("artifact hash mismatch: " + name)
    kind = specification.get("format", "exit")
    if kind == "exit":
        return None
    raw = (directory / receipt["log"]).read_text(errors="replace")
    if kind == "flutter":
        if "flutter-events.jsonl" not in receipt.get("artifacts", {}):
            raise ValueError("missing fresh Flutter artifact")
        return parse_flutter(directory / "flutter-events.jsonl")
    if kind == "junit":
        files = [directory / path for path in receipt.get("artifacts", {}) if path.endswith(".xml")]
        return parse_junit(files, "e2e" if check_id.endswith("e2e") else "debug")
    if kind == "xcresult":
        names = [check_id + ".summary.json", check_id + ".tests.json"]
        if not set(names).issubset(receipt.get("artifacts", {})):
            raise ValueError("missing xcresult inventory")
        return parse_xcresult(*(json.loads((directory / name).read_text()) for name in names))
    if kind == "rust":
        return parse_rust(raw)
    if kind == "unittest":
        totals = re.findall(r"Ran (\d+) tests? in ", raw)
        complete = bool(totals and int(totals[-1]) > 0 and re.search(r"^(OK|FAILED)\b", raw, re.MULTILINE))
        return {"outcomes": [], "complete": complete, "gaps": [] if complete else ["missing_unittest_summary"],
                "testCount": int(totals[-1]) if totals else 0, "evidenceLevel": "unfiltered_unittest_summary"}
    raise ValueError("unknown artifact format: " + kind)


def finish_run(directory, manifest, parent_exit, current_source):
    expected, receipts, inventories = dict(manifest["expected"]), {}, {}
    source_matches = current_source == manifest["source"]
    expected["source.integrity"] = {}
    expected["lane.execution"] = {}
    receipts["lane.execution"] = {"status": "PASSED" if parent_exit == 0 else "FAILED",
                                   "exitCode": parent_exit, "reason": "original_lane_exit"}
    receipts["source.integrity"] = {"status": "PASSED" if source_matches else "FAILED",
                                    "reason": "source_unchanged" if source_matches else "source_changed_during_run"}
    expected["registry.mapping"] = {}
    receipts["registry.mapping"] = {"status": "FAILED" if manifest["unmappedPaths"] else "PASSED",
                                    "unmappedPaths": manifest["unmappedPaths"], "delta": manifest["registryDelta"]}
    for check_id, specification in manifest["expected"].items():
        collector_id = check_id + ".collector"
        expected[collector_id] = {"required": specification.get("required", True)}
        try:
            receipt = read_step(directory, check_id)
            if not receipt:
                continue
            receipts[check_id] = receipt
            if receipt["status"] == "NOT_RUN":
                continue
            result = collect_step(directory, check_id, specification, receipt)
            if not source_matches:
                if receipt["status"] == "PASSED":
                    receipts[check_id] = {**receipt, "status": "NOT_RUN", "reason": "source_changed_during_run"}
                raise ValueError("artifact belongs to a source that changed during execution")
            receipts[collector_id] = {"status": "PASSED" if result is None or result["complete"] else "FAILED",
                                      "gaps": result["gaps"] if result else []}
            if result is None:
                continue
            inventories[check_id] = result
            coverage_id = check_id + ".coverage"
            expected[coverage_id] = {"required": specification.get("required", True)}
            rows = result["outcomes"]
            coverage = check_coverage(rows, []) if specification.get("format") != "unittest" else {"status": "PASSED"}
            if not result["complete"]:
                coverage = {"status": "NOT_RUN", "reason": "incomplete_evidence", "gaps": result["gaps"]}
            elif any(row["status"] == "FAILED" for row in rows):
                coverage["status"] = "FAILED"
            receipts[coverage_id] = coverage
            for index, suffix in enumerate(specification.get("anchorSuffixes", [])):
                anchor_id = coverage_id + ".anchor-" + str(index)
                expected[anchor_id] = {"required": specification.get("required", True)}
                actual = [row for row in rows if row["id"].endswith(suffix)]
                receipts[anchor_id] = {**check_coverage(actual, [row["id"] for row in actual]), "anchorSuffix": suffix}
            write_json(directory / (check_id + ".outcomes.json"), result)
        except (ValueError, OSError, KeyError, ET.ParseError) as error:
            # A corrupt collector never supplies a synthetic passing execution.
            if receipts.get(check_id, {}).get("status") != "FAILED":
                receipts[check_id] = {"status": "NOT_RUN", "reason": "unusable_evidence"}
            receipts[collector_id] = {"status": "FAILED", "reason": str(error)}
    expected["comparison.failure-names"] = {}
    receipts["comparison.failure-names"] = {"status": "NOT_RUN", "reason": "baseline_not_imported"}
    report = {**build_report(expected, receipts), "parentExitCode": parent_exit,
              "source": manifest["source"], "sourceAtFinish": current_source,
              "ended": utc_now(), "baseSha": manifest.get("baseSha"), "inventories": inventories}
    write_json(directory / "report.json", report)
    lines = ["# Required checks", "", "Parent exit: " + str(parent_exit), "",
             "Complete: " + str(report["complete"]).lower(), "",
             "| Check | Required | Result | Reason |", "| --- | --- | --- | --- |"]
    for name, row in report["checks"].items():
        reason = str(row.get("reason", "")).replace("|", "\\|").replace("\n", " ")
        lines.append(f"| {name} | {row['required']} | {row['status']} | {reason} |")
    (directory / "report.md").write_text("\n".join(lines) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    init = commands.add_parser("init")
    init.add_argument("--run", type=Path, required=True)
    init.add_argument("--base", required=True)
    init.add_argument("--lane", choices=("host", "android", "android-e2e", "ios", "ios-tests", "signing-ui", "all"), required=True)
    resume = commands.add_parser("resume")
    resume.add_argument("--run", type=Path, required=True)
    step = commands.add_parser("step")
    step.add_argument("--run", type=Path, required=True)
    step.add_argument("--id", required=True)
    step.add_argument("--cwd", type=Path, required=True)
    step.add_argument("argv", nargs=argparse.REMAINDER)
    finish = commands.add_parser("finish")
    finish.add_argument("--run", type=Path, required=True)
    finish.add_argument("--parent-exit", type=int, required=True)
    args = parser.parse_args()
    directory = args.run.resolve()
    if args.command == "init":
        initialize(ROOT, directory, args.base, args.lane)
    elif args.command == "resume":
        manifest = json.loads((directory / "run.json").read_text())
        if manifest["root"] != str(ROOT) or manifest["source"] != source_identity(ROOT):
            raise ValueError("run source/checkout differs from current source")
    elif args.command == "step":
        argv = args.argv[1:] if args.argv[:1] == ["--"] else args.argv
        receipt = run_registered(ROOT, directory, args.id, argv, args.cwd.resolve())
        return receipt["exitCode"] if receipt["exitCode"] >= 0 else 128 - receipt["exitCode"]
    else:
        manifest = json.loads((directory / "run.json").read_text())
        report = finish_run(directory, manifest, args.parent_exit, source_identity(ROOT))
        print("Required-check report: " + str(directory / "report.md"))
        return 0 if report["complete"] else 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        print("Required-check evidence error: " + str(error), file=sys.stderr)
        sys.exit(125)
