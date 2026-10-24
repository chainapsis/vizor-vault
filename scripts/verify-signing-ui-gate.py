#!/usr/bin/env python3
"""Build, execute and evaluate the exact mobile signing UI completion gate."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import stat
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_MANIFEST = ROOT / "scripts/signing-ui-cases.json"
CASE_IDS = {f"{platform}-{flow}-completion" for platform in ("android", "ios")
            for flow in ("ordinary", "batch", "voting")}
HEX = set("0123456789abcdef")


class GateError(RuntimeError):
    pass


def bounded_json(path: Path, maximum: int = 256 * 1024) -> dict:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise GateError(f"not one bounded regular JSON file: {path}")
    try:
        value = json.loads(path.read_bytes())
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise GateError(f"invalid JSON: {path}") from error
    if not isinstance(value, dict):
        raise GateError(f"expected a JSON object: {path}")
    return value


def canonical(value: object) -> bytes:
    return (json.dumps(value, indent=2, sort_keys=True) + "\n").encode()


def require_sha(value: object, label: str) -> str:
    if not isinstance(value, str) or len(value) != 64 or set(value) - HEX:
        raise GateError(f"invalid {label}")
    return value


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def git(*arguments: str) -> str:
    result = subprocess.run(["git", *arguments], cwd=ROOT, capture_output=True, text=True)
    if result.returncode:
        raise GateError(f"git {arguments[0]} failed")
    return result.stdout.strip()


def source_identity() -> dict:
    names = git("ls-files", "-z", "-c", "-o", "--exclude-standard").split("\0")
    entries = []
    for name in sorted(set(names) - {""}):
        path = ROOT / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or path.is_symlink():
            raise GateError(f"source identity contains a non-regular file: {name}")
        entries.append(f"{name}\0{stat.S_IMODE(info.st_mode):o}\0{digest(path)}")
    status = git("status", "--porcelain=v1", "--untracked-files=all")
    return {
        "head": git("rev-parse", "HEAD"),
        "tree": git("rev-parse", "HEAD^{tree}"),
        "filesSha256": hashlib.sha256("\n".join(entries).encode()).hexdigest(),
        "dirty": bool(status),
    }


def load_manifest(path: Path) -> tuple[dict, dict[str, dict]]:
    value = bounded_json(path)
    if set(value) != {"schema", "catalogReference", "cases"} or value["schema"] != "vizor.signing-ui-cases.v1":
        raise GateError("invalid signing UI manifest")
    catalog = value["catalogReference"]
    if not isinstance(catalog, dict) or catalog.get("count") != 450 or catalog.get("kind") != "RunnerTests":
        raise GateError("the separate RunnerTests 450 reference changed")
    cases = value["cases"]
    if not isinstance(cases, list) or len(cases) != 6:
        raise GateError("the signing UI manifest must contain exactly six semantic cases")
    by_id = {}
    required = {"id", "platform", "flow", "implemented", "buildRequiredArguments",
                "invocations", "requiresOriginalPcztVerification"}
    invocation_keys = {"id", "testId", "requiredArguments", "forbiddenArguments", "completion"}
    for case in cases:
        if not isinstance(case, dict) or set(case) not in (required, required | {"blocker"}):
            raise GateError("invalid signing UI case shape")
        case_id = case.get("id")
        if case_id in by_id or case_id not in CASE_IDS:
            raise GateError("missing, duplicate or unknown signing UI case")
        platform, flow, _ = case_id.split("-", 2)
        if case.get("platform") != platform or case.get("flow") != flow:
            raise GateError(f"case identity mismatch: {case_id}")
        if type(case.get("implemented")) is not bool or case.get("requiresOriginalPcztVerification") is not True:
            raise GateError(f"case policy mismatch: {case_id}")
        if case["implemented"] == ("blocker" in case):
            raise GateError(f"implemented/blocker state is inconsistent: {case_id}")
        if not case["implemented"] and not isinstance(case.get("blocker"), str):
            raise GateError(f"unimplemented case has no blocker: {case_id}")
        build_arguments = case.get("buildRequiredArguments")
        if not isinstance(build_arguments, list) or not build_arguments or any(
                not isinstance(item, str) or not item for item in build_arguments):
            raise GateError(f"invalid build contract: {case_id}")
        invocations = case.get("invocations")
        expected_count = 2 if flow == "voting" else 1
        if not isinstance(invocations, list) or len(invocations) != expected_count:
            raise GateError(f"case must contain its exact invocation set: {case_id}")
        invocation_ids = set()
        for invocation in invocations:
            if not isinstance(invocation, dict) or set(invocation) != invocation_keys:
                raise GateError(f"invalid invocation shape: {case_id}")
            if invocation["id"] in invocation_ids or not isinstance(invocation["id"], str):
                raise GateError(f"duplicate invocation: {case_id}")
            invocation_ids.add(invocation["id"])
            if not isinstance(invocation["testId"], str) or not invocation["testId"]:
                raise GateError(f"missing exact test ID: {case_id}")
            for key in ("requiredArguments", "forbiddenArguments"):
                items = invocation[key]
                if not isinstance(items, list) or any(not isinstance(item, str) or not item for item in items):
                    raise GateError(f"invalid invocation arguments: {case_id}")
            if not isinstance(invocation["completion"], str) or not invocation["completion"]:
                raise GateError(f"missing terminal UI contract: {case_id}")
        if flow == "voting" and invocation_ids != {"voting-single", "voting-multi"}:
            raise GateError(f"voting case must include single and multi: {case_id}")
        by_id[case_id] = case
    if set(by_id) != CASE_IDS:
        raise GateError("signing UI semantic case completeness changed")
    return value, by_id


def contains_subsequence(command: list[str], required: list[str]) -> bool:
    position = 0
    for item in command:
        if position < len(required) and item == required[position]:
            position += 1
    return position == len(required)


def validate_build_command(command: list[str], case: dict) -> None:
    if not command or not all(isinstance(item, str) and item for item in command):
        raise GateError("missing build command")
    normalized = [Path(command[0]).name, *command[1:]]
    if not contains_subsequence(normalized, case["buildRequiredArguments"]):
        raise GateError("build command does not compile the required app and UI test artifacts")
    if any("only-testing" in item or item == "test-without-building" for item in command):
        raise GateError("build command cannot substitute for UI execution")


def validate_test_command(command: list[str], case: dict, invocation: dict) -> None:
    if not command or not all(isinstance(item, str) and item for item in command):
        raise GateError("missing exact UI execution command")
    normalized = [Path(command[0]).name, *command[1:]]
    if not contains_subsequence(normalized, invocation["requiredArguments"]):
        raise GateError("command does not select the required UI test and profile")
    if any(item in command for item in invocation["forbiddenArguments"]):
        raise GateError("command contains a forbidden broad or wrong-profile selector")
    if case["platform"] == "ios":
        selectors = [item for item in command if item.startswith("-only-testing:")]
        if selectors != ["-only-testing:" + invocation["testId"]]:
            raise GateError("iOS command must select exactly one required UI test")
        if "test-without-building" not in command:
            raise GateError("iOS invocation did not execute the built UI test")
    else:
        if command.count(invocation["testId"]) != 1:
            raise GateError("Android command must select the exact instrumentation component once")
        selections = []
        for index, item in enumerate(command):
            if item == "-e" and index + 2 < len(command):
                selections.append((command[index + 1], command[index + 2]))
        lanes = [value for key, value in selections if key == "lane"]
        profiles = [value for key, value in selections if key == "signingRoundProfile"]
        expected = {"ordinary": [], "batch": ["continuation"]}.get(
            case["flow"], [invocation["id"]])
        if lanes != ["signing-round"] or profiles != expected:
            raise GateError("Android command must select exactly one required lane and profile")


def validate_result(result: dict, case: dict, invocation: dict, identity: dict) -> None:
    required = {"schema", "caseId", "invocationId", "platform", "flow", "testId",
                "source", "build", "execution", "completion", "originalPczt"}
    if set(result) != required or result.get("schema") != "vizor.signing-ui-result.v1":
        raise GateError("invalid normalized UI result shape")
    expected = {"caseId": case["id"], "invocationId": invocation["id"],
                "platform": case["platform"], "flow": case["flow"],
                "testId": invocation["testId"]}
    if any(result.get(key) != value for key, value in expected.items()):
        raise GateError("wrong case, invocation, platform, flow or test ID")
    if result.get("source") != identity:
        raise GateError("UI result is bound to a different source identity")
    build = result.get("build")
    if not isinstance(build, dict) or set(build) != {"source", "appSha256", "testArtifactSha256"} or build.get("source") != identity:
        raise GateError("build is missing or bound to a different source")
    require_sha(build.get("appSha256"), "app artifact digest")
    require_sha(build.get("testArtifactSha256"), "test artifact digest")
    execution = result.get("execution")
    counts = execution.get("counts") if isinstance(execution, dict) else None
    if not isinstance(execution, dict) or set(execution) != {"phase", "selectedTestId", "result", "counts"}:
        raise GateError("missing exact UI execution result")
    if execution.get("phase") != "ui-test" or execution.get("selectedTestId") != invocation["testId"] or execution.get("result") != "Passed":
        raise GateError("required UI test was not selected and passed")
    exact_counts = {"total": 1, "executed": 1, "passed": 1, "failed": 0,
                    "skipped": 0, "notRun": 0, "expectedFailures": 0}
    if counts != exact_counts or any(type(value) is not int for value in counts.values()):
        raise GateError("required UI test is missing, skipped, not run or not the only passing case")
    completion = result.get("completion")
    if not isinstance(completion, dict) or set(completion) != {"observed", "label", "evidenceSha256"}:
        raise GateError("missing terminal UI evidence")
    if completion.get("observed") is not True or completion.get("label") != invocation["completion"]:
        raise GateError("visible completion was not observed")
    require_sha(completion.get("evidenceSha256"), "completion evidence digest")
    original = result.get("originalPczt")
    if not isinstance(original, dict) or set(original) != {"required", "verified", "verifier", "receiptSha256"}:
        raise GateError("missing original-PCZT verification")
    if original.get("required") is not True or original.get("verified") is not True or not isinstance(original.get("verifier"), str) or not original["verifier"]:
        raise GateError("original-PCZT verification did not pass")
    require_sha(original.get("receiptSha256"), "original-PCZT verification receipt digest")


def atomic_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".pending")
    temporary.write_bytes(canonical(value))
    temporary.replace(path)


def run_command(command: list[str]) -> tuple[int, int, int]:
    started = time.time_ns()
    completed = subprocess.run(command, cwd=ROOT, check=False)
    return completed.returncode, started, time.time_ns()


def load_run_plan(path: Path, case: dict) -> tuple[list[str], list[dict]]:
    plan = bounded_json(path)
    if set(plan) != {"schema", "caseId", "buildCommand", "invocations"} or plan.get("schema") != "vizor.signing-ui-run-plan.v1" or plan.get("caseId") != case["id"]:
        raise GateError("invalid signing UI run plan")
    validate_build_command(plan["buildCommand"], case)
    expected = case["invocations"]
    actual = plan["invocations"]
    if not isinstance(actual, list) or len(actual) != len(expected):
        raise GateError("run plan omitted a required UI invocation")
    for planned, required in zip(actual, expected):
        if not isinstance(planned, dict) or set(planned) != {"id", "command", "result"} or planned.get("id") != required["id"]:
            raise GateError("run plan invocation order or identity changed")
        if not isinstance(planned.get("result"), str) or not planned["result"]:
            raise GateError("run plan has no generated result path")
        validate_test_command(planned["command"], case, required)
    return plan["buildCommand"], actual


def run_case(args: argparse.Namespace, case: dict) -> None:
    if not case["implemented"]:
        raise GateError(f"{case['id']} is NOT_IMPLEMENTED: {case['blocker']}")
    build_command, planned = load_run_plan(args.plan, case)
    before = source_identity()
    if before["dirty"]:
        raise GateError("signing UI cases require a clean exact source")
    build_exit, build_started, build_finished = run_command(build_command)
    if source_identity() != before:
        raise GateError("source identity changed during UI build")
    receipt = {
        "schema": "vizor.signing-ui-execution-receipt.v1", "caseId": case["id"],
        "source": before, "manifestSha256": digest(args.manifest),
        "build": {"command": build_command, "exitCode": build_exit,
                  "startedNs": build_started, "finishedNs": build_finished},
        "invocations": [],
    }
    if build_exit:
        atomic_json(args.output / f"{case['id']}.json", receipt)
        raise GateError(f"UI build exited {build_exit}")
    common_build = None
    for plan, invocation in zip(planned, case["invocations"]):
        result_path = Path(plan["result"]).absolute()
        result_path.unlink(missing_ok=True)
        exit_code, started, finished = run_command(plan["command"])
        if source_identity() != before:
            raise GateError("source identity changed during UI execution")
        if not result_path.exists() or result_path.stat().st_mtime_ns < started:
            raise GateError("UI command did not generate a fresh normalized result")
        result = bounded_json(result_path)
        validate_result(result, case, invocation, before)
        if common_build is None:
            common_build = result["build"]
        elif result["build"] != common_build:
            raise GateError("case invocations used different app or test builds")
        receipt["invocations"].append({
            "id": invocation["id"], "command": plan["command"], "exitCode": exit_code,
            "startedNs": started, "finishedNs": finished,
            "resultSha256": hashlib.sha256(canonical(result)).hexdigest(), "result": result,
        })
        if exit_code:
            atomic_json(args.output / f"{case['id']}.json", receipt)
            raise GateError(f"UI command exited {exit_code}")
    atomic_json(args.output / f"{case['id']}.json", receipt)


def validate_receipt(receipt: dict, case: dict, manifest_sha: str, identity: dict) -> None:
    required = {"schema", "caseId", "source", "manifestSha256", "build", "invocations"}
    if set(receipt) != required or receipt.get("schema") != "vizor.signing-ui-execution-receipt.v1" or receipt.get("caseId") != case["id"]:
        raise GateError(f"invalid execution receipt: {case['id']}")
    if receipt.get("source") != identity or receipt.get("manifestSha256") != manifest_sha:
        raise GateError(f"stale source or manifest receipt: {case['id']}")
    build = receipt.get("build")
    if not isinstance(build, dict) or set(build) != {"command", "exitCode", "startedNs", "finishedNs"}:
        raise GateError(f"missing actual build execution: {case['id']}")
    validate_build_command(build["command"], case)
    validate_execution_record(build, f"build {case['id']}")
    actual = receipt.get("invocations")
    expected = case["invocations"]
    if not isinstance(actual, list) or len(actual) != len(expected):
        raise GateError(f"missing required UI invocation: {case['id']}")
    common_build = None
    for record, invocation in zip(actual, expected):
        keys = {"id", "command", "exitCode", "startedNs", "finishedNs", "resultSha256", "result"}
        if not isinstance(record, dict) or set(record) != keys or record.get("id") != invocation["id"]:
            raise GateError(f"wrong UI invocation identity: {case['id']}")
        validate_test_command(record["command"], case, invocation)
        validate_execution_record(record, f"UI invocation {case['id']}/{invocation['id']}")
        result = record.get("result")
        if not isinstance(result, dict) or hashlib.sha256(canonical(result)).hexdigest() != record.get("resultSha256"):
            raise GateError(f"normalized result digest mismatch: {case['id']}/{invocation['id']}")
        validate_result(result, case, invocation, identity)
        if common_build is None:
            common_build = result["build"]
        elif result["build"] != common_build:
            raise GateError(f"case invocations used different builds: {case['id']}")


def validate_execution_record(record: dict, label: str) -> None:
    if type(record.get("exitCode")) is not int or record["exitCode"] != 0:
        raise GateError(f"nonzero {label} result")
    if any(type(record.get(key)) is not int for key in ("startedNs", "finishedNs")) or record["finishedNs"] < record["startedNs"]:
        raise GateError(f"invalid {label} execution interval")


def evaluate(args: argparse.Namespace, cases: dict[str, dict]) -> None:
    blocked = sorted(case["id"] for case in cases.values() if not case["implemented"])
    if blocked:
        raise GateError("required signing UI cases are NOT_IMPLEMENTED: " + ", ".join(blocked))
    identity = source_identity()
    if identity["dirty"]:
        raise GateError("signing UI gate requires a clean exact source")
    present = {path.stem for path in args.receipts.glob("*.json") if path.is_file()}
    if present != CASE_IDS:
        raise GateError("receipt set must contain exactly the six required semantic case IDs")
    manifest_sha = digest(args.manifest)
    for case_id in sorted(CASE_IDS):
        validate_receipt(bounded_json(args.receipts / f"{case_id}.json"), cases[case_id], manifest_sha, identity)
    print("PASS: six semantic signing UI cases, eight exact UI invocations")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    subparsers = parser.add_subparsers(dest="action", required=True)
    subparsers.add_parser("check-manifest")
    run_parser = subparsers.add_parser("run-case")
    run_parser.add_argument("--case", required=True)
    run_parser.add_argument("--plan", type=Path, required=True)
    run_parser.add_argument("--output", type=Path, required=True)
    evaluate_parser = subparsers.add_parser("evaluate")
    evaluate_parser.add_argument("--receipts", type=Path, required=True)
    args = parser.parse_args()
    try:
        _, cases = load_manifest(args.manifest)
        if args.action == "check-manifest":
            blocked = sorted(case_id for case_id, case in cases.items() if not case["implemented"])
            if blocked:
                raise GateError("required signing UI cases are NOT_IMPLEMENTED: " + ", ".join(blocked))
            print("PASS: complete six-case/eight-invocation signing UI manifest")
        elif args.action == "run-case":
            if args.case not in cases:
                raise GateError("unknown signing UI case")
            run_case(args, cases[args.case])
        else:
            evaluate(args, cases)
        return 0
    except (GateError, OSError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
