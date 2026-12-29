#!/usr/bin/env python3
"""Required-check execution evidence, independent of baseline equivalence.

verify.sh preserves a failing lane exit and otherwise returns the status of
`finish`. See report.json and report.md under artifacts/required-checks/.
Set VAULT_REQUIRED_CHECK_BASE to an exact review base.
For separately scheduled lanes, initialize one run with --lane all, then pass
that directory as VAULT_REQUIRED_CHECK_RUN to each existing verify.sh invocation.
A shared run returns nonzero while required lanes remain outstanding. Check
parentExitCode for the individual lane and run `finish` for final completeness.

`collect` imports explicitly attributed historical artifacts into a new baseline
bundle; it never executes a platform gate. Preserve the original receipt via
--provenance, label full versus selected scope honestly, and supply actual and
requested source SHAs. Set VAULT_REQUIRED_CHECK_BASELINE to this bundle to compare
individual framework outcomes. Without a bundle, comparison is optional and
reported as NOT_RUN. Once requested, comparison must pass. Baseline equivalence
never changes the original execution exit/status.

`collect-wallet` records an external Wallet peer run, which this script never
executes. It records the Wallet commit, its scripts/vault-e2e/vault-peer.pin,
SDK revision and tree, and the caller's exit, scope and captured output of
scripts/vault-e2e/run.sh. Use Python 3.11+ to read Cargo.toml and Cargo.lock.
Vendored snapshots carry PROVENANCE.json. For Git dependencies, the SDK
commit must be present in this Vault clone.
Set VAULT_REQUIRED_CHECK_WALLET_EVIDENCE to
the recorded file. Without it the report lists external.wallet-peer as NOT_RUN.
Once supplied it is required, and passes only for a full, successful run whose
peer pin has the same tree as the committed Vault source under check. The SDK
revision is recorded and not compared.
"""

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
RUN_ENVIRONMENT = ("PYTHONOPTIMIZE", "VAULT_REQUIRED_CHECK_RUN", "VAULT_REQUIRED_CHECK_BASE", "VAULT_REQUIRED_CHECK_BASELINE",
                   "VAULT_REQUIRED_CHECK_WALLET_EVIDENCE")
WALLET_PEER_PIN = "scripts/vault-e2e/vault-peer.pin"
WALLET_SDK_PROVENANCE = "rust/vendor/vault/PROVENANCE.json"
VAULT_GIT = "https://github.com/chainapsis/vizor-vault.git"
WALLET_SDK_CRATES = {
    "vizor-vault-core": "dependencies",
    "vizor-vault-protocol": "dependencies",
    "vizor-vault-store": "dev-dependencies",
}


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
            child_environment = dict(os.environ)
            for name in RUN_ENVIRONMENT:
                child_environment.pop(name, None)
            with subprocess.Popen(argv, cwd=cwd, env=child_environment,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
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
    if not anchors and not any(row["status"] in ("PASSED", "FAILED") for row in outcomes):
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
        if row.get("format") == "unittest-methods":
            anchors = row.get("anchorSuffixes")
            if not isinstance(anchors, list) or not anchors or "-v" not in row["argv"]:
                raise ValueError("method evidence requires verbose output and anchors: " + row["id"])
            if (any(not isinstance(name, str) or not re.fullmatch(r"\w+/test\w+", name) for name in anchors)
                    or len(set(anchors)) != len(anchors)):
                raise ValueError("invalid method anchors: " + row["id"])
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
        if expected == "--no-daemon" and template[0] == "./gradlew" and actual == "--daemon":
            continue
        if expected == "@artifact":
            path = Path(actual).resolve()
            if not path.is_relative_to((root / "artifacts").resolve()):
                return False
        elif expected == "@derived-data":
            if actual != (os.environ.get("VAULT_IOS_DERIVED_DATA") or str(root / "artifacts/DerivedData-ios")):
                return False
        elif expected == "@target":
            if actual != (os.environ.get("CARGO_TARGET_DIR") or str(root / "target")):
                return False
        elif expected == "@flutter-concurrency":
            if not re.fullmatch(r"--concurrency=[1-9][0-9]*", actual):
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
    if git(root, "ls-tree", "--name-only", base_sha, "--", "scripts/required-checks.json").strip():
        old = json.loads(git(root, "show", base_sha + ":scripts/required-checks.json"))
        validate_registry(old)
    else:
        old = {"schema": 1, "checks": [], "contracts": {}}
    changed = set(os.fsdecode(name) for name in git(root, "diff", "--no-renames", "--name-only", "-z", base_sha, "--").split(b"\0") if name)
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
            "anchorSuffixes": sorted(set(previous.get("anchorSuffixes", [])) | set(row.get("anchorSuffixes", []))),
            "anchorPrefixes": sorted(set(previous.get("anchorPrefixes", [])) | set(row.get("anchorPrefixes", [])))}
    expected = {}
    for check_id, row in by_id.items():
        required = lane == "all" or row["lane"] == lane or bool(set(row.get("contracts", [])) & set(selected))
        expected[check_id] = {**row, "required": required,
                              "selectionReason": "requested_lane_or_changed_contract" if required else "outside_selected_scope"}
    unmapped = sorted(path for path in changed
                      if path.startswith(("app/lib/", "app/ios/", "app/android/", "crates/", "simulator/", "third_party/"))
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
            receipt["testTaskExecution"] = gradle_task_execution(
                (directory / receipt["log"]).read_text(errors="replace"), ":app:" + variant)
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
    terminal, started, gaps = False, False, []
    for line in path.read_text().splitlines():
        event = json.loads(line)
        kind = event["type"]
        if terminal:
            raise ValueError("Flutter event after terminal done")
        if kind == "start":
            if started:
                raise ValueError("duplicate Flutter start")
            started = True
        elif kind == "suite":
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
    if not started:
        gaps.append("missing_start")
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


def parse_mobile_nextest(raw):
    """Keep libtest identities so historical evidence remains comparable."""
    outcomes, gaps, seen = [], [], set()
    start = summary = None
    for line in raw.splitlines():
        line = line.strip()
        header = re.fullmatch(r"Starting (\d+) tests? across (\d+) binar(?:y|ies)(?: \((\d+) tests? skipped\))?", line)
        if header:
            if start is not None:
                gaps.append("duplicate_start")
            start = tuple(int(n or 0) for n in header.groups())
        result = re.fullmatch(r"(PASS|FAIL|SKIP) \[[^]]*\] \([^)]+\) [\w-]+(?:::([\w/-]+))? (\S+)", line)
        if result:
            if not start or summary:
                gaps.append("outcome_outside_run")
            state, target, name = result.groups()
            if target and target.startswith("bin/"):
                binary = "Running unittests src/bin/" + target.removeprefix("bin/") + ".rs"
            elif target:
                binary = "Running tests/" + target + ".rs"
            else:
                binary = "Running unittests src/lib.rs"
            identity = binary + "::" + name
            if identity in seen:
                gaps.append("duplicate:" + identity)
            seen.add(identity)
            outcomes.append({"id": identity, "status": {"PASS": "PASSED", "FAIL": "FAILED", "SKIP": "SKIPPED"}[state],
                             "cause": raw if state == "FAIL" else ""})
        end = re.fullmatch(r"Summary \[[^]]*\] (\d+) tests? run: (\d+) passed(?: \(\d+ slow\))?(?:, (\d+) failed)?, (\d+) skipped", line)
        if end:
            if summary is not None:
                gaps.append("duplicate_summary")
            summary = tuple(int(n or 0) for n in end.groups())
    counts = Counter(row["status"] for row in outcomes)
    ran = counts["PASSED"] + counts["FAILED"]
    if not ran or not start or start[0] != ran or start[2] != counts["SKIPPED"]:
        gaps.append("nextest_count_mismatch")
    if summary != (ran, counts["PASSED"], counts["FAILED"], counts["SKIPPED"]):
        gaps.append("nextest_summary_mismatch")
    return {"outcomes": outcomes, "complete": not gaps, "gaps": gaps}


def parse_rust(raw):
    if "Nextest run ID " in raw:
        return parse_mobile_nextest(raw)
    outcomes, gaps = [], []
    binary, pending, summaries = "unknown", [], 0
    opened, declared = False, None
    doc_session, doc_ids = False, set()
    for line in raw.splitlines():
        stripped = line.strip()
        if stripped.startswith(("Running ", "Doc-tests ")):
            if opened:
                gaps.append("missing_summary:" + binary)
            pending, declared, opened = [], None, True
            binary = stripped.split(" (", 1)[0]
            doc_session, doc_ids = binary.startswith("Doc-tests "), set()
        if stripped.startswith("all doctests ran in "):
            if not doc_session:
                gaps.append("unexpected_doctest_footer:" + binary)
            if opened:
                gaps.append("missing_doctest_group_summary:" + binary)
            doc_session, opened = False, False
        count = re.fullmatch(r"running (\d+) tests?", stripped)
        if count:
            # rustdoc may run compile and compile-fail groups under one
            # Doc-tests header. Each group still needs its own summary.
            if not opened and doc_session:
                opened = True
            if not opened:
                gaps.append("count_without_binary:" + binary)
            if declared is not None:
                gaps.append("duplicate_test_count:" + binary)
            declared = int(count.group(1))
        match = re.fullmatch(r"test (.+?) \.\.\. (ok|FAILED|ignored)(?:,.*)?", stripped)
        if match:
            if not opened:
                gaps.append("outcome_without_binary:" + binary)
            name, result = match.groups()
            if binary.startswith("Doc-tests "):
                if not re.fullmatch(r".+\.rs(?: -(?: .+)?)? \(line [1-9]\d*\)(?: - (?:compile(?: fail)?|should panic))?", name):
                    gaps.append("invalid_doctest_identity:" + name)
                if name in doc_ids:
                    gaps.append("duplicate_doctest_identity:" + name)
                doc_ids.add(name)
            row = {"id": binary + "::" + name, "status": {"ok": "PASSED", "FAILED": "FAILED", "ignored": "SKIPPED"}[result], "cause": ""}
            outcomes.append(row)
            pending.append(row)
        summary = re.search(r"test result: .*? (\d+) passed; (\d+) failed; (\d+) ignored; (\d+) measured; (\d+) filtered out", stripped)
        if summary:
            if not opened:
                gaps.append("summary_without_binary:" + binary)
            passed, failed, ignored, measured, filtered = map(int, summary.groups())
            observed = Counter(row["status"] for row in pending)
            if (passed, failed, ignored) != (observed["PASSED"], observed["FAILED"], observed["SKIPPED"]):
                gaps.append("summary_mismatch:" + binary)
            if filtered or measured:
                gaps.append("filtered_or_measured_tests:" + binary)
            if declared is not None and declared != len(pending):
                gaps.append("declared_count_mismatch:" + binary)
            pending = []
            opened, declared = False, None
            summaries += 1
    if opened or pending or not summaries:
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


def gradle_task_execution(raw, task):
    states = []
    for line in raw.splitlines():
        match = re.fullmatch(r"> Task " + re.escape(task) + r"(?: (\S+))?", line.strip())
        if match:
            states.append(match.group(1) or "EXECUTED")
    if len(states) != 1:
        return {"executed": False, "state": "missing" if not states else "ambiguous"}
    return {"executed": states[0] in ("EXECUTED", "FAILED"), "state": states[0]}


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
        task = ":app:testE2eUnitTest" if check_id.endswith("e2e") else ":app:testDebugUnitTest"
        execution = gradle_task_execution(raw, task)
        if not execution["executed"]:
            raise ValueError("test_task_not_executed:" + execution["state"])
        files = [directory / path for path in receipt.get("artifacts", {}) if path.endswith(".xml")]
        return parse_junit(files, "e2e" if check_id.endswith("e2e") else "debug")
    if kind == "xcresult":
        names = [check_id + ".summary.json", check_id + ".tests.json"]
        if not set(names).issubset(receipt.get("artifacts", {})):
            raise ValueError("missing xcresult inventory")
        return parse_xcresult(*(json.loads((directory / name).read_text()) for name in names))
    if kind == "rust":
        parsed = parse_rust(raw)
        if check_id == "host.doc-vault-mobile" and not any(
                row["status"] == "PASSED" and row["id"].startswith("Doc-tests vizor_vault_mobile::")
                and "src/lib.rs" in row["id"] for row in parsed["outcomes"]):
            parsed["complete"] = False
            parsed["gaps"].append("missing_mobile_doc_example")
        if check_id == "host.doc-vault-store" and not any(
                row["status"] == "PASSED" and row["id"].startswith("Doc-tests vizor_vault_store::")
                and "src/native_operation.rs" in row["id"] and row["id"].endswith(" - compile fail")
                for row in parsed["outcomes"]):
            parsed["complete"] = False
            parsed["gaps"].append("missing_store_compile_fail_doc")
        return parsed
    if kind == "labels":
        labels = re.findall(r"^ok: (.+)$", raw, re.MULTILINE)
        complete = sorted(labels) == sorted(specification["expectedLabels"])
        return {"outcomes": [{"id": label, "status": "PASSED", "cause": ""} for label in labels],
                "complete": complete, "gaps": [] if complete else ["missing_duplicate_or_unknown_labels"]}
    if kind in ("unittest", "unittest-methods"):
        totals = re.findall(r"^Ran (\d+) tests? in ", raw, re.MULTILINE)
        complete = bool(totals and int(totals[-1]) > 0 and re.search(r"^(OK|FAILED)\b", raw, re.MULTILINE))
        outcomes = []
        for name, container, result in re.findall(r"^(test\w+) \(([^)]+)\) \.\.\. (ok|FAIL|ERROR|skipped[^\n]*)$", raw, re.MULTILINE):
            container = container.removeprefix("__main__.").removesuffix("." + name)
            outcomes.append({"id": container + "/" + name,
                             "status": "PASSED" if result == "ok" else "SKIPPED" if result.startswith("skipped") else "FAILED",
                             "cause": raw.partition("======================================================================")[2] if result in ("FAIL", "ERROR") else ""})
        gaps = [] if complete else ["missing_unittest_summary"]
        summary_only = not outcomes
        if kind == "unittest":
            success = re.search(r"^OK(?: \(skipped=(\d+)\))?\s*\Z", raw, re.MULTILINE)
            if len(totals) != 1 or not success:
                gaps.append("ambiguous_or_failed_unittest_summary")
            elif int(success[1] or 0) >= int(totals[0]):
                gaps.append("no_executed_unittest")
            elif summary_only:
                # Dot-mode reports one suite outcome, never individual method coverage.
                outcomes.append({"id": "unittest/summary", "status": "PASSED", "cause": ""})
        if kind == "unittest-methods":
            # A suite summary alone cannot establish which methods actually ran.
            if len(totals) != 1 or len(outcomes) != int(totals[0]):
                gaps.append("unittest_count_mismatch")
            if len({row["id"] for row in outcomes}) != len(outcomes):
                gaps.append("duplicate_unittest_method")
            if not re.search(r"^OK(?: \(skipped=\d+\))?\s*\Z", raw, re.MULTILINE):
                gaps.append("missing_unittest_success")
            for anchor in specification["anchorSuffixes"]:
                if check_coverage(outcomes, [anchor])["status"] != "PASSED":
                    gaps.append("unverified_method:" + anchor)
        return {"outcomes": outcomes, "complete": not gaps, "gaps": gaps,
                "testCount": int(totals[-1]) if totals else 0,
                "evidenceLevel": "unfiltered_unittest_summary" if summary_only else "per_method"}
    raise ValueError("unknown artifact format: " + kind)


def variant_for(check_id, kind):
    return ("e2e" if check_id.endswith("e2e") else "debug") if kind == "junit" else "RunnerTests" if kind == "xcresult" else "host"


def compare_inventory(baseline, candidate, requested_sha, kind, variant):
    if baseline.get("requestedSha") != requested_sha:
        return {"status": "NOT_RUN", "reason": "baseline_source_mismatch"}
    if baseline.get("format") != kind or baseline.get("variant") != variant:
        return {"status": "NOT_RUN", "reason": "baseline_variant_mismatch"}
    if baseline.get("scope") != "full":
        return {"status": "NOT_RUN", "reason": "baseline_scope_partial"}
    before = baseline["result"]
    if not before["complete"] or not candidate["complete"]:
        return {"status": "NOT_RUN", "reason": "incomplete_evidence"}
    return compare_outcomes(before["outcomes"], candidate["outcomes"])


def collect_external(root, check_id, artifact, provenance, source, requested_source, kind, scope, exit_code, output):
    """Import explicitly supplied historical evidence without re-running it.

    Source/scope/exit are the caller's receipt attribution. Keep the original
    receipt and artifact hashes, actual SHA and requested SHA, and independently
    verify any tree-equivalent alias. This never imports a candidate execution.
    """
    specification = next(row for row in load_registry(root)["checks"] if row["id"] == check_id)
    if specification["format"] != kind:
        raise ValueError("external artifact format differs from registry")
    actual = git(root, "rev-parse", source + "^{commit}").decode().strip()
    requested = git(root, "rev-parse", requested_source + "^{commit}").decode().strip()
    actual_tree = git(root, "rev-parse", actual + "^{tree}").decode().strip()
    requested_tree = git(root, "rev-parse", requested + "^{tree}").decode().strip()
    if actual_tree != requested_tree:
        raise ValueError("historical source is not tree-equivalent to requested source")
    paths = [provenance.resolve()]
    if kind == "flutter":
        paths.append(artifact.resolve())
        result = parse_flutter(artifact)
    elif kind == "rust":
        paths.append(artifact.resolve())
        result = parse_rust(artifact.read_text())
    elif kind == "junit":
        files = sorted(artifact.glob("TEST-*.xml"))
        paths.extend(path.resolve() for path in files)
        result = parse_junit(files, variant_for(check_id, kind))
    elif kind == "xcresult":
        values = [json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", part,
                  "--path", str(artifact), "--compact"])) for part in ("summary", "tests")]
        result = parse_xcresult(*values)
        paths.extend(path.resolve() for path in artifact.rglob("*") if path.is_file())
    else:
        raise ValueError("external import requires per-test framework evidence")
    item = {"sourceSha": actual, "sourceTree": actual_tree, "requestedSha": requested,
            "treeEquivalent": True, "aliasedSource": actual != requested,
            "format": kind, "variant": variant_for(check_id, kind),
            "scope": scope, "exitCode": exit_code, "attribution": "caller_supplied_original_receipt",
            "inputs": {str(path): digest(path) for path in paths}, "result": result}
    bundle = json.loads(output.read_text()) if output.exists() else {"schema": 1, "checks": {}}
    if bundle.get("schema") != 1 or check_id in bundle["checks"]:
        raise ValueError("unsupported or duplicate historical evidence")
    bundle["checks"][check_id] = item
    write_json(output, bundle)
    return item


def compare_baseline(root, baseline_path, manifest, inventories):
    bundle = json.loads(baseline_path.read_text())
    if bundle.get("schema") != 1:
        raise ValueError("unsupported baseline schema")
    comparisons = {}
    for check_id, specification in manifest["expected"].items():
        kind = specification.get("format")
        if not specification.get("required", True) or kind not in ("rust", "flutter", "junit", "xcresult"):
            continue
        before, after = bundle["checks"].get(check_id), inventories.get(check_id)
        if not before or not after:
            comparisons[check_id] = {"status": "NOT_RUN", "reason": "missing_baseline" if not before else "candidate_not_run"}
            continue
        for name, expected_hash in before["inputs"].items():
            if digest(Path(name)) != expected_hash:
                raise ValueError("historical artifact changed: " + name)
        actual_tree = git(root, "rev-parse", before["sourceSha"] + "^{tree}").decode().strip()
        requested_tree = git(root, "rev-parse", manifest["baseSha"] + "^{tree}").decode().strip()
        if actual_tree != before["sourceTree"] or actual_tree != requested_tree:
            comparisons[check_id] = {"status": "NOT_RUN", "reason": "baseline_source_mismatch"}
            continue
        comparisons[check_id] = compare_inventory(before, after, manifest["baseSha"], kind, variant_for(check_id, kind))
    statuses = [row["status"] for row in comparisons.values()]
    status = "FAILED" if "FAILED" in statuses else "NOT_RUN" if not statuses or "NOT_RUN" in statuses else "PASSED"
    return {"status": status, "comparisons": comparisons, "baselineSha256": digest(baseline_path)}


def wallet_sdk(checkout, commit):
    """Read the committed SDK inputs without building or fetching Wallet dependencies."""
    try:
        import tomllib
    except ImportError as error:
        raise ValueError("Collecting Wallet SDK evidence requires Python 3.11 or later") from error

    vendored = git(checkout, "ls-tree", "--name-only", commit, "--", WALLET_SDK_PROVENANCE)
    manifest = tomllib.loads(git(checkout, "show", commit + ":rust/Cargo.toml").decode())
    lock = tomllib.loads(git(checkout, "show", commit + ":rust/Cargo.lock").decode())
    revisions = set()
    for name, section in WALLET_SDK_CRATES.items():
        # Wallet vendored the same three crates before the vizor- rename.
        if vendored and name not in manifest.get(section, {}):
            name = name.removeprefix("vizor-")
        spec = manifest.get(section, {}).get(name)
        sources = [pkg.get("source") for pkg in lock["package"] if pkg["name"] == name]
        if vendored:
            if not isinstance(spec, dict) or "path" not in spec or "git" in spec or sources != [None]:
                raise ValueError(f"{name} conflicts with vendored provenance")
            continue
        if not isinstance(spec, dict) or spec.get("git") != VAULT_GIT or "path" in spec:
            raise ValueError(f"{name} must use {VAULT_GIT} in [{section}]")
        rev = spec.get("rev")
        if not isinstance(rev, str) or not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError(f"{name} needs a full Vault commit SHA")
        if sources != [f"git+{VAULT_GIT}?rev={rev}#{rev}"]:
            raise ValueError(f"Expected exactly one matching Git source for {name} in rust/Cargo.lock")
        revisions.add(rev)

    if vendored:
        return json.loads(git(checkout, "show", commit + ":" + WALLET_SDK_PROVENANCE))
    if len(revisions) != 1:
        raise ValueError("Wallet SDK crates pin different Vault revisions")
    revision, = revisions

    # A Git dependency records the commit but not its tree. Resolve the actual
    # SDK commit in Vault, independently of the peer used for this run.
    tree = git(ROOT, "rev-parse", "--verify", revision + "^{commit}^{tree}").decode().strip()
    return {"source_revision": revision, "source_tree": tree}


def collect_wallet(checkout, wallet_source, log, scope, exit_code, output):
    """Record a caller-attributed Wallet peer run; the pins come from its commit."""
    if output.exists():
        raise ValueError("Wallet evidence output must be new: " + str(output))
    commit = git(checkout, "rev-parse", "--verify", wallet_source + "^{commit}").decode().strip()
    pin = dict(line.split("=", 1) for line in git(checkout, "show", commit + ":" + WALLET_PEER_PIN).decode().splitlines()
               if "=" in line and not line.startswith("#"))
    sdk = wallet_sdk(checkout, commit)
    for value in (pin["commit"], sdk["source_revision"], sdk["source_tree"]):
        if not re.fullmatch(r"[0-9a-f]{40}", value):
            raise ValueError("Wallet pins must be full object ids")
    evidence = {"schema": 1, "attribution": "caller_supplied_wallet_run", "walletCommit": commit,
                "peerCommit": pin["commit"], "sdkSourceRevision": sdk["source_revision"],
                "sdkSourceTree": sdk["source_tree"], "scope": scope, "exitCode": exit_code,
                "log": str(log.resolve()), "logSha256": digest(log)}
    write_json(output, evidence)
    return evidence


def wallet_run_completed(raw):
    """Match the closing output of run.sh: its Flutter lane, or scenarios then a Rust summary."""
    lines = raw.splitlines()
    if any(re.fullmatch(r"external_peer::\S+ FAILED", line) for line in lines):
        return False
    if "Flutter host pixel smoke passed" in lines:
        return True
    scenarios = [index for index, line in enumerate(lines) if re.fullmatch(r"external_peer::\S+ ok", line)]
    return bool(scenarios) and any(line.startswith("test result: ok.") for line in lines[scenarios[-1]:])


def check_wallet_evidence(root, path, source):
    """Judge recorded evidence against the Vault source of this run."""
    evidence = json.loads(path.read_text())
    if evidence.get("schema") != 1:
        raise ValueError("unsupported Wallet evidence schema")
    log = Path(evidence["log"])
    if digest(log) != evidence["logSha256"]:
        raise ValueError("Wallet run log changed after it was recorded")
    row = {key: evidence[key] for key in ("attribution", "walletCommit", "peerCommit", "sdkSourceRevision",
                                          "sdkSourceTree", "scope", "exitCode", "logSha256")}
    if type(row["exitCode"]) is not int:
        raise ValueError("Wallet exit code must be an integer")
    known = subprocess.run(["git", "rev-parse", "--verify", "--quiet", row["peerCommit"] + "^{tree}"],
                           cwd=root, capture_output=True, text=True)
    if row["exitCode"] != 0:
        status, reason = "FAILED", "wallet_run_failed"
    elif row["scope"] != "full":
        status, reason = "NOT_RUN", "selected_scenarios_only"
    elif not wallet_run_completed(log.read_text(errors="replace")):
        status, reason = "NOT_RUN", "no_completed_wallet_run_in_log"
    elif known.returncode != 0:
        status, reason = "NOT_RUN", "stale: peer commit is unknown to this checkout"
    elif known.stdout.strip() != source["tree"]:
        status, reason = "NOT_RUN", "stale: peer pin differs from Vault " + source["sha"]
    elif git(root, "status", "--porcelain").strip():
        status, reason = "NOT_RUN", "stale: Vault source has uncommitted changes"
    else:
        status, reason = "PASSED", "validated"
    identity = "wallet {walletCommit}, peer {peerCommit}, SDK {sdkSourceRevision}".format(**row)
    return {**row, "status": status, "reason": reason + "; " + identity}


def finish_run(directory, manifest, parent_exit, current_source, baseline=None, wallet_evidence=None):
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
        coverage_id = check_id + ".coverage"
        has_coverage = specification.get("format", "exit") != "exit"
        if has_coverage:
            expected[coverage_id] = {"required": specification.get("required", True)}
        valid_receipt = False
        try:
            receipt = read_step(directory, check_id)
            if not receipt:
                continue
            receipts[check_id] = receipt
            if receipt["status"] == "NOT_RUN":
                continue
            valid_receipt = True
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
            expected[coverage_id] = {"required": specification.get("required", True)}
            rows = result["outcomes"]
            coverage = check_coverage(rows, [])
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
            for index, prefix in enumerate(specification.get("anchorPrefixes", [])):
                anchor_id = coverage_id + ".file-" + str(index)
                expected[anchor_id] = {"required": specification.get("required", True)}
                actual = [row for row in rows if row["id"].startswith(prefix) and not row.get("hidden") and ": loading " not in row["id"]]
                receipts[anchor_id] = {**check_coverage(actual, [row["id"] for row in actual]), "anchorPrefix": prefix}
            write_json(directory / (check_id + ".outcomes.json"), result)
        except (ValueError, OSError, KeyError, ET.ParseError) as error:
            # A corrupt collector never supplies a synthetic passing execution.
            if (not valid_receipt or not source_matches) and receipts.get(check_id, {}).get("status") != "FAILED":
                receipts[check_id] = {"status": "NOT_RUN", "reason": "unusable_evidence"}
            receipts[collector_id] = {"status": "FAILED", "reason": str(error)}
            if has_coverage:
                receipts[coverage_id] = {"status": "NOT_RUN", "reason": "unusable_evidence"}
    expected["comparison.failure-names"] = {"required": baseline is not None}
    receipts["comparison.failure-names"] = {"status": "NOT_RUN", "reason": "baseline_not_imported"}
    if baseline is not None and source_matches:
        try:
            receipts["comparison.failure-names"] = compare_baseline(Path(manifest["root"]), baseline, manifest, inventories)
        except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
            expected["comparison.collector"] = {}
            receipts["comparison.collector"] = {"status": "FAILED", "reason": str(error)}
            receipts["comparison.failure-names"] = {"status": "NOT_RUN", "reason": "unusable_baseline"}
    expected["external.wallet-peer"] = {"required": wallet_evidence is not None,
                                        "selectionReason": "optional_evidence_not_supplied"}
    receipts["external.wallet-peer"] = {"status": "NOT_RUN", "reason": "not run: no Wallet evidence supplied"}
    if wallet_evidence is not None:
        try:
            receipts["external.wallet-peer"] = check_wallet_evidence(
                Path(manifest["root"]), wallet_evidence, current_source)
        except (ValueError, OSError, KeyError, TypeError, subprocess.CalledProcessError) as error:
            receipts["external.wallet-peer"] = {"status": "FAILED", "reason": "unusable Wallet evidence: " + str(error)}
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
    finish.add_argument("--baseline", type=Path, default=os.environ.get("VAULT_REQUIRED_CHECK_BASELINE"))
    finish.add_argument("--wallet-evidence", type=Path,
                        default=os.environ.get("VAULT_REQUIRED_CHECK_WALLET_EVIDENCE"))
    wallet = commands.add_parser("collect-wallet")
    wallet.add_argument("--checkout", type=Path, required=True)
    wallet.add_argument("--wallet-source", required=True)
    wallet.add_argument("--log", type=Path, required=True)
    wallet.add_argument("--scope", choices=("full", "selected"), required=True)
    wallet.add_argument("--exit-code", type=int, required=True)
    wallet.add_argument("--output", type=Path, required=True)
    collect = commands.add_parser("collect")
    collect.add_argument("--check", required=True)
    collect.add_argument("--artifact", type=Path, required=True)
    collect.add_argument("--provenance", type=Path, required=True)
    collect.add_argument("--source", required=True)
    collect.add_argument("--requested-source", required=True)
    collect.add_argument("--format", choices=("flutter", "junit", "rust", "xcresult"), required=True)
    collect.add_argument("--scope", choices=("full", "selected"), required=True)
    collect.add_argument("--exit-code", type=int, required=True)
    collect.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "collect":
        collect_external(ROOT, args.check, args.artifact, args.provenance, args.source,
                         args.requested_source, args.format, args.scope, args.exit_code, args.output)
        return 0
    if args.command == "collect-wallet":
        collect_wallet(args.checkout.resolve(), args.wallet_source, args.log, args.scope,
                       args.exit_code, args.output)
        return 0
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
        report = finish_run(directory, manifest, args.parent_exit, source_identity(ROOT), args.baseline,
                            args.wallet_evidence)
        print("Required-check report: " + str(directory / "report.md"))
        print("external.wallet-peer {status}: {reason}".format(**report["checks"]["external.wallet-peer"]))
        for key, status in (("failedChecks", "FAILED"), ("notRunChecks", "NOT_RUN")):
            if report[key]:
                print(f"Required checks {status}: " + ", ".join(report[key]), file=sys.stderr)
        return 0 if report["complete"] else 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        print("Required-check evidence error: " + str(error), file=sys.stderr)
        sys.exit(125)
