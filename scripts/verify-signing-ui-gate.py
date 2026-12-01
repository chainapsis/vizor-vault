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


def adapter_command(case: dict, adapter_output: Path, arguments: list[str]) -> list[str]:
    if not isinstance(arguments, list) or any(not isinstance(item, str) or not item for item in arguments):
        raise GateError("invalid platform adapter arguments")
    forbidden = ("--case-id", "--output")
    if any(item == "--" or any(item == option or item.startswith(option + "=")
                                for option in forbidden) for item in arguments):
        raise GateError("run configuration cannot override adapter identity or execute a nested command")
    expected_options = ({"android": ["--resource-manifest", "--resource-owner",
                                     "--serial", "--avd"],
                         "ios": ["--destination", "--resource-manifest",
                                 "--resource-owner", "--derived-data"]}
                        [case["platform"]])
    if len(arguments) != 2 * len(expected_options) or arguments[::2] != expected_options:
        raise GateError(f"invalid fixed {case['platform']} adapter argument set")
    adapter = ROOT / "scripts" / f"signing-ui-{case['platform']}.py"
    if not adapter.is_file() or adapter.is_symlink():
        raise GateError(f"missing fixed repository adapter: {adapter.name}")
    return [sys.executable, str(adapter), "--case-id", case["id"],
            "--output", str(adapter_output), *arguments]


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
    completion_keys = {"observed", "label", "evidenceSha256"}
    if case["platform"] == "ios":
        completion_keys.update({"nativeFinalHome", "installedArtifactsSha256"})
    if not isinstance(completion, dict) or set(completion) != completion_keys:
        raise GateError("missing terminal UI evidence")
    if case["platform"] == "ios":
        require_sha(completion.get("installedArtifactsSha256"), "installed artifacts evidence digest")
        final_home = completion.get("nativeFinalHome")
        expected_home = {"source": "NativeBridge.signingRounds.hasOwner", "witness": "post-done-home",
                         "canonicalOwnerPresent": False, "observations": 1,
                         "unifiedOwnerPresent": False, "unifiedPassivePresent": False}
        if (not isinstance(final_home, dict) or final_home != expected_home
                or final_home.get("canonicalOwnerPresent") is not False
                or final_home.get("unifiedOwnerPresent") is not False
                or final_home.get("unifiedPassivePresent") is not False
                or type(final_home.get("observations")) is not int):
            raise GateError("missing post-Done canonical owner-zero observation")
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


def load_run_config(path: Path, cases: dict[str, dict]) -> list[dict]:
    config = bounded_json(path)
    if set(config) != {"schema", "cases"} or config.get("schema") != "vizor.signing-ui-run-config.v1":
        raise GateError("invalid signing UI run configuration")
    configured = config.get("cases")
    if not isinstance(configured, list) or len(configured) != len(CASE_IDS):
        raise GateError("run configuration must contain exactly six cases")
    seen_ids: set[str] = set()
    seen_outputs: set[Path] = set()
    for entry in configured:
        if not isinstance(entry, dict) or set(entry) != {"id", "adapterOutput", "arguments"}:
            raise GateError("invalid signing UI run configuration case")
        case_id = entry.get("id")
        if case_id not in cases or case_id in seen_ids:
            raise GateError("missing, duplicate or unknown configured case")
        output_value = entry.get("adapterOutput")
        if not isinstance(output_value, str) or not output_value:
            raise GateError(f"missing adapter output: {case_id}")
        output = Path(output_value).expanduser().absolute()
        if output in seen_outputs:
            raise GateError("adapter outputs must be distinct")
        adapter_command(cases[case_id], output, entry.get("arguments"))
        seen_ids.add(case_id)
        seen_outputs.add(output)
    if seen_ids != CASE_IDS:
        raise GateError("run configuration omitted a required case")
    return configured


def validate_adapter_receipt(receipt: dict, case: dict, identity: dict,
                             adapter_output: Path) -> None:
    ios_keys = {"schema", "caseId", "source", "manifestSha256",
                "resourceManifestSha256", "resourceOwner", "runId", "build",
                "invocations"}
    android_keys = {"schema", "caseId", "platform", "source",
                    "resourceManifestSha256", "resourceOwner", "device", "build",
                    "installation", "invocations", "status"}
    required = ios_keys if case["platform"] == "ios" else android_keys
    if set(receipt) != required or receipt.get("schema") != "vizor.signing-ui-adapter-receipt.v1":
        raise GateError(f"invalid platform adapter receipt: {case['id']}")
    if receipt.get("caseId") != case["id"] or receipt.get("source") != identity:
        raise GateError(f"platform adapter receipt has stale source or wrong case: {case['id']}")
    build = receipt.get("build")
    if not isinstance(build, dict):
        raise GateError(f"platform adapter build is not source-bound: {case['id']}")
    if case["platform"] == "ios":
        build_keys = {"source", "command", "exitCode", "startedNs", "finishedNs",
                      "logSha256", "appSha256", "testArtifactSha256",
                      "xctestrunSha256", "verifierSha256", "signatures"}
        invocation_keys = {"id", "nonce", "command", "exitCode", "startedNs",
                           "finishedNs", "xctestrunSha256", "testLogSha256",
                           "resultPath", "resultSha256", "installedArtifactsSha256"}
        if set(build) != build_keys or build.get("source") != identity:
            raise GateError(f"iOS adapter build contract changed: {case['id']}")
        require_sha(receipt.get("manifestSha256"), "iOS adapter manifest digest")
        require_sha(receipt.get("resourceManifestSha256"),
                    "iOS resource manifest digest")
        if not isinstance(receipt.get("resourceOwner"), str) or not receipt["resourceOwner"]:
            raise GateError(f"missing iOS resource owner: {case['id']}")
        if not isinstance(receipt.get("runId"), str) or not receipt["runId"]:
            raise GateError(f"missing iOS adapter run identity: {case['id']}")
    else:
        build_keys = {"command", "exitCode", "startedNs", "finishedNs", "logSha256",
                      "appSha256", "testArtifactSha256"}
        invocation_keys = {"id", "command", "exitCode", "startedNs", "finishedNs",
                           "rawSha256", "resultPath", "resultSha256"}
        if set(build) != build_keys or receipt.get("platform") != "android" \
                or receipt.get("status") != "Passed":
            raise GateError(f"Android adapter build or status contract changed: {case['id']}")
        require_sha(receipt.get("resourceManifestSha256"), "Android resource manifest digest")
        if not isinstance(receipt.get("resourceOwner"), str) or not receipt["resourceOwner"]:
            raise GateError(f"missing Android resource owner: {case['id']}")
    validate_execution_record(build, f"build {case['id']}")
    for name in ("logSha256", "appSha256", "testArtifactSha256"):
        require_sha(build.get(name), f"adapter {name}")
    if case["platform"] == "ios":
        for name in ("xctestrunSha256", "verifierSha256"):
            require_sha(build.get(name), f"adapter {name}")
        signatures = build.get("signatures")
        signature_keys = {"bundleSha256", "verifySha256", "displaySha256",
                          "entitlements"}
        if not isinstance(signatures, dict) or set(signatures) != {"app", "uiRunner", "uiTest"}:
            raise GateError(f"iOS adapter signature evidence changed: {case['id']}")
        for label, record in signatures.items():
            if not isinstance(record, dict) or set(record) != signature_keys:
                raise GateError(f"invalid iOS {label} signature evidence")
            for name in signature_keys - {"entitlements"}:
                require_sha(record.get(name), f"iOS {label} {name}")
            entitlements = record.get("entitlements")
            common = {"state", "fileExtractionExitCode", "fileExtractionLogSha256"}
            if not isinstance(entitlements, dict):
                raise GateError(f"missing iOS {label} entitlement observation")
            if entitlements.get("state") == "present":
                expected_keys = common | {"plistSha256"}
            elif entitlements.get("state") == "absent":
                expected_keys = common | {"stdoutExtractionExitCode", "stdoutSha256", "stdoutLogSha256"}
            else:
                raise GateError(f"invalid iOS {label} entitlement state")
            if set(entitlements) != expected_keys:
                raise GateError(f"incomplete iOS {label} entitlement observation")
            for name in expected_keys - {"state"}:
                if name.endswith("ExitCode"):
                    if type(entitlements[name]) is not int or entitlements[name] != 0:
                        raise GateError(f"iOS {label} entitlement extraction failed")
                else:
                    require_sha(entitlements[name], f"iOS {label} {name}")
            if (entitlements["state"] == "absent"
                    and entitlements["stdoutSha256"] != hashlib.sha256(b"").hexdigest()):
                raise GateError(f"iOS {label} absent entitlements have nonempty stdout")
        if (signatures["app"]["bundleSha256"] != build["appSha256"]
                or signatures["uiRunner"]["bundleSha256"] != build["testArtifactSha256"]):
            raise GateError(f"iOS signature evidence is bound to different bundles: {case['id']}")
    actual = receipt.get("invocations")
    if not isinstance(actual, list) or [item.get("id") if isinstance(item, dict) else None
                                        for item in actual] != [item["id"] for item in case["invocations"]]:
        raise GateError(f"platform adapter omitted or reordered an invocation: {case['id']}")
    for record, invocation in zip(actual, case["invocations"]):
        if set(record) != invocation_keys:
            raise GateError(f"platform adapter invocation contract changed: {case['id']}")
        validate_execution_record(record, f"adapter invocation {case['id']}/{invocation['id']}")
        expected_path = adapter_output / invocation["id"] / "result.json"
        result_path = record.get("resultPath")
        expected_value = (str(expected_path.absolute()) if case["platform"] == "ios"
                          else f"{invocation['id']}/result.json")
        if result_path != expected_value:
            raise GateError(f"platform adapter result path changed: {case['id']}/{invocation['id']}")
        require_sha(record.get("resultSha256"), "adapter result digest")
        require_sha(record.get("xctestrunSha256") if case["platform"] == "ios"
                    else record.get("rawSha256"), "adapter raw test digest")
        if case["platform"] == "ios":
            require_sha(record.get("testLogSha256"), "adapter test log digest")
            require_sha(record.get("installedArtifactsSha256"), "installed artifacts evidence digest")


def run_case(args: argparse.Namespace, case: dict) -> None:
    if not case["implemented"]:
        raise GateError(f"{case['id']} is NOT_IMPLEMENTED: {case['blocker']}")
    before = source_identity()
    if before["dirty"]:
        raise GateError("signing UI cases require a clean exact source")
    adapter_output = args.adapter_output.expanduser().absolute()
    if adapter_output.exists():
        raise GateError("platform adapter output must not already exist")
    command = adapter_command(case, adapter_output, args.adapter_arguments)
    exit_code, started, finished = run_command(command)
    if source_identity() != before:
        raise GateError("source identity changed during platform UI execution")
    if exit_code:
        raise GateError(f"platform UI adapter exited {exit_code}")
    adapter_receipt_path = adapter_output / "adapter-receipt.json"
    if not adapter_receipt_path.exists() or adapter_receipt_path.stat().st_mtime_ns < started:
        raise GateError("platform adapter did not generate a fresh receipt")
    adapter_receipt = bounded_json(adapter_receipt_path)
    validate_adapter_receipt(adapter_receipt, case, before, adapter_output)
    owner_index = command.index("--resource-owner")
    if adapter_receipt["resourceOwner"] != command[owner_index + 1]:
        raise GateError("platform adapter receipt has a different resource owner")
    receipt = {
        "schema": "vizor.signing-ui-execution-receipt.v1", "caseId": case["id"],
        "source": before, "manifestSha256": digest(args.manifest),
        "adapter": {"command": command, "exitCode": exit_code,
                    "startedNs": started, "finishedNs": finished,
                    "receiptSha256": digest(adapter_receipt_path),
                    "receipt": adapter_receipt},
        "invocations": [],
    }
    common_build = None
    for invocation in case["invocations"]:
        result_path = adapter_output / invocation["id"] / "result.json"
        if not result_path.exists() or result_path.stat().st_mtime_ns < started:
            raise GateError("platform adapter did not generate a fresh normalized result")
        result = bounded_json(result_path)
        validate_result(result, case, invocation, before)
        adapter_record = next(item for item in adapter_receipt["invocations"]
                              if item["id"] == invocation["id"])
        if digest(result_path) != adapter_record["resultSha256"]:
            raise GateError("normalized result differs from the platform adapter receipt")
        if any(result["build"][key] != adapter_receipt["build"][key]
               for key in ("appSha256", "testArtifactSha256")):
            raise GateError("normalized result differs from the platform adapter build")
        if common_build is None:
            common_build = result["build"]
        elif result["build"] != common_build:
            raise GateError("case invocations used different app or test builds")
        receipt["invocations"].append({
            "id": invocation["id"],
            "resultSha256": hashlib.sha256(canonical(result)).hexdigest(), "result": result,
        })
    atomic_json(args.output / f"{case['id']}.json", receipt)


def validate_receipt(receipt: dict, case: dict, manifest_sha: str, identity: dict) -> None:
    required = {"schema", "caseId", "source", "manifestSha256", "adapter", "invocations"}
    if set(receipt) != required or receipt.get("schema") != "vizor.signing-ui-execution-receipt.v1" or receipt.get("caseId") != case["id"]:
        raise GateError(f"invalid execution receipt: {case['id']}")
    if receipt.get("source") != identity or receipt.get("manifestSha256") != manifest_sha:
        raise GateError(f"stale source or manifest receipt: {case['id']}")
    adapter = receipt.get("adapter")
    adapter_keys = {"command", "exitCode", "startedNs", "finishedNs", "receiptSha256", "receipt"}
    if not isinstance(adapter, dict) or set(adapter) != adapter_keys:
        raise GateError(f"missing actual platform adapter execution: {case['id']}")
    validate_execution_record(adapter, f"platform adapter {case['id']}")
    command = adapter.get("command")
    if not isinstance(command, list) or command.count("--output") != 1:
        raise GateError(f"invalid platform adapter command: {case['id']}")
    output_index = command.index("--output")
    if output_index + 1 >= len(command):
        raise GateError(f"invalid platform adapter output argument: {case['id']}")
    expected_command = adapter_command(case, Path(command[output_index + 1]),
                                       command[output_index + 2:])
    if adapter["command"] != expected_command:
        raise GateError(f"platform adapter command changed: {case['id']}")
    adapter_receipt = adapter.get("receipt")
    if not isinstance(adapter_receipt, dict) or hashlib.sha256(canonical(adapter_receipt)).hexdigest() != adapter.get("receiptSha256"):
        raise GateError(f"platform adapter receipt digest mismatch: {case['id']}")
    validate_adapter_receipt(adapter_receipt, case, identity,
                             Path(command[output_index + 1]))
    owner_index = command.index("--resource-owner")
    if adapter_receipt["resourceOwner"] != command[owner_index + 1]:
        raise GateError(f"platform adapter owner binding changed: {case['id']}")
    actual = receipt.get("invocations")
    expected = case["invocations"]
    if not isinstance(actual, list) or len(actual) != len(expected):
        raise GateError(f"missing required UI invocation: {case['id']}")
    common_build = None
    for record, invocation in zip(actual, expected):
        keys = {"id", "resultSha256", "result"}
        if not isinstance(record, dict) or set(record) != keys or record.get("id") != invocation["id"]:
            raise GateError(f"wrong UI invocation identity: {case['id']}")
        result = record.get("result")
        if not isinstance(result, dict) or hashlib.sha256(canonical(result)).hexdigest() != record.get("resultSha256"):
            raise GateError(f"normalized result digest mismatch: {case['id']}/{invocation['id']}")
        validate_result(result, case, invocation, identity)
        adapter_record = next(item for item in adapter_receipt["invocations"]
                              if item["id"] == invocation["id"])
        if adapter_record["resultSha256"] != record["resultSha256"]:
            raise GateError(f"adapter result digest mismatch: {case['id']}/{invocation['id']}")
        if (case["platform"] == "ios" and result["completion"]["installedArtifactsSha256"]
                != adapter_record["installedArtifactsSha256"]):
            raise GateError(f"installed artifact evidence binding changed: {case['id']}/{invocation['id']}")
        if any(result["build"][key] != adapter_receipt["build"][key]
               for key in ("appSha256", "testArtifactSha256")):
            raise GateError(f"adapter build digest mismatch: {case['id']}/{invocation['id']}")
        if common_build is None:
            common_build = result["build"]
        elif result["build"] != common_build:
            raise GateError(f"case invocations used different builds: {case['id']}")


def run_all(args: argparse.Namespace, cases: dict[str, dict]) -> None:
    if args.output.exists():
        raise GateError("execution receipt output must not already exist")
    configured = load_run_config(args.config, cases)
    for entry in configured:
        namespace = argparse.Namespace(
            manifest=args.manifest,
            adapter_output=Path(entry["adapterOutput"]),
            adapter_arguments=entry["arguments"],
            output=args.output,
        )
        run_case(namespace, cases[entry["id"]])
    evaluation = argparse.Namespace(manifest=args.manifest, receipts=args.output)
    evaluate(evaluation, cases)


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
    run_parser.add_argument("--adapter-output", type=Path, required=True)
    run_parser.add_argument("--output", type=Path, required=True)
    run_parser.add_argument("adapter_arguments", nargs=argparse.REMAINDER)
    run_all_parser = subparsers.add_parser("run-all")
    run_all_parser.add_argument("--config", type=Path, required=True)
    run_all_parser.add_argument("--output", type=Path, required=True)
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
            # argparse keeps the shell delimiter for REMAINDER. It is not a
            # platform argument; nested delimiters remain forbidden below.
            if args.adapter_arguments[:1] == ["--"]:
                args.adapter_arguments = args.adapter_arguments[1:]
            run_case(args, cases[args.case])
        elif args.action == "run-all":
            run_all(args, cases)
        else:
            evaluate(args, cases)
        return 0
    except (GateError, OSError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
