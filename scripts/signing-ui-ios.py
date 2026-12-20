#!/usr/bin/env python3
"""Run one fixed iOS signing UI semantic case and emit evidence-bound results."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import secrets
import stat
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
CAPTURE_PREFLIGHT = runpy.run_path(str(ROOT / "scripts/capture-preflight.py"))
MANIFEST = ROOT / "scripts/signing-ui-cases.json"
PACKAGE = "com.keplr.vizor.vault.e2e"
RUNNER_PACKAGE = PACKAGE + ".uitests.xctrunner"
SOURCE = ROOT / "app/ios/RunnerAppUITests/AppFlowUITests.swift"
DESTINATION_RE = re.compile(
    r"platform=iOS Simulator,id=([0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12})")
HEX64_RE = re.compile(r"[0-9a-f]{64}")
CAPTURE_POLICY = {"PreferredScreenCaptureFormat": "screenshot",
                  "SystemAttachmentLifetime": "keepNever",
                  "UserAttachmentLifetime": "keepAlways"}
SIGNING_SYNTHETIC_ONLY = [
    "vault custody", "public fixture passcode", "decoded camera frames",
    "logical camera lifecycle events",
]
SUPPLEMENT_SYNTHETIC_ONLY = ["decoded camera frames", "logical camera lifecycle events"]

IOS_CAPTURE_BASE_FIELDS = {
    "cameraAuthorized", "evidenceScope", "physicalCameraEvidence", "neutralFragments",
    "logicalLifecycleOrder", "captureInstalled", "captureToken", "captureViewId",
    "captureGeneration", "sourceEpoch", "sourceHandle",
}
IOS_CAPTURE_CLOSED_FIELDS = {
    "captureFactsClosed", "wasRunning", "closedCount", "stopConfirmed", "stopEvidence",
    "rootReleased", "releasedCaptureToken", "captureConsumerAtRelease",
}

CASES = {
    "ios-ordinary-completion": {
        "flow": "ordinary", "completion": "Done then locked Home",
        "invocations": (("ordinary", "testCanonicalSigningRoundOrdinaryDone",
                         "ordinary", (("base-ordinary-ironwood", 0, "signed-response"),
                                      ("base-owned-sapling-ironwood", 0, "sapling-response"),
                                      ("base-external-sapling-ironwood", 0, "sapling-payment-response"))),),
    },
    "ios-batch-completion": {
        "flow": "batch", "completion": "Done then locked Home after each request",
        "invocations": (("independent", "testCanonicalSigningRoundIndependentRequests",
                         "two-round", (("base-owned-transparent-two-round", 0, "round-0-response"),
                                       ("base-owned-transparent-two-round", 1, "round-1-response"))),),
    },
    "ios-pq16-completion": {
        "flow": "pq16", "completion": "Done then locked Home",
        "invocations": (("pq16", "testCanonicalSigningRoundPq16Done", "pq16",
                         (("pq16", 0, "signed-response"),)),),
    },
    "ios-voting-completion": {
        "flow": "voting", "completion": "Done then locked Home",
        "invocations": (
            ("voting-single", "testCanonicalSigningRoundVotingSingle", "voting-single",
             (("voting-single", 0, "signed-response"),)),
            ("voting-multi", "testCanonicalSigningRoundVotingMulti", "voting-multi",
             (("voting-multi", 0, "signed-response"),)),
        ),
    },
}
EXPECTED_FIXTURE_CASES = {
    "base-owned-sapling-ironwood": 1,
    "base-external-sapling-ironwood": 1,
    "base-ordinary-ironwood": 1,
    "base-owned-transparent-two-round": 2,
    "nfkd-hidden-owned-transparent-two-round": 2,
    "voting-single": 1,
    "voting-multi": 1,
    "pq16": 1,
}


class AdapterError(RuntimeError):
    pass


def canonical(value: object) -> bytes:
    return (json.dumps(value, indent=2, sort_keys=True) + "\n").encode()


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def regular_bytes(path: Path, maximum: int) -> bytes:
    descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        before = os.fstat(descriptor)
        if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
                or not 0 < before.st_size <= maximum):
            raise AdapterError(f"invalid bounded regular file: {path}")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            value = stream.read(maximum + 1)
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if (len(value) != before.st_size or len(value) > maximum
            or (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns)
            != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns)):
        raise AdapterError(f"file changed while reading: {path}")
    return value


def strict_json(path: Path, maximum: int = 1024 * 1024):
    try:
        return json.loads(regular_bytes(path, maximum))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AdapterError(f"invalid JSON: {path}") from error


def digest(path: Path) -> str:
    descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    value = hashlib.sha256()
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1:
            raise AdapterError(f"invalid regular file: {path}")
        while block := os.read(descriptor, 1024 * 1024):
            value.update(block)
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if ((before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns)
            != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns)):
        raise AdapterError(f"file changed while hashing: {path}")
    return value.hexdigest()


def tree_digest(root: Path) -> str:
    if not root.is_dir() or root.is_symlink():
        raise AdapterError(f"missing or unsafe artifact tree: {root}")
    rows = []
    for path in sorted(root.rglob("*")):
        if path.is_symlink():
            raise AdapterError(f"artifact tree contains a symlink: {path}")
        if path.is_file():
            info = path.stat()
            rows.append([str(path.relative_to(root)), stat.S_IMODE(info.st_mode), digest(path)])
    if not rows:
        raise AdapterError(f"empty artifact tree: {root}")
    return sha256_bytes(canonical(rows))


def execute(arguments, *, timeout: int, stdout_path: Path | None = None) -> subprocess.CompletedProcess:
    argv = [str(item) for item in arguments]
    if not argv or any(not item for item in argv):
        raise AdapterError("empty external-tool argument")
    if stdout_path is None:
        return subprocess.run(argv, cwd=ROOT, capture_output=True, text=True,
                              timeout=timeout, check=False)
    with stdout_path.open("xb") as stream:
        return subprocess.run(argv, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                              timeout=timeout, check=False)


def checked(arguments, *, timeout: int = 60) -> str:
    result = execute(arguments, timeout=timeout)
    if result.returncode:
        raise AdapterError(f"{Path(str(arguments[0])).name} exited {result.returncode}")
    return result.stdout.strip()


def git(*arguments: str) -> str:
    return checked(["git", *arguments]).strip()


def source_identity() -> dict:
    names = git("ls-files", "-z", "-c", "-o", "--exclude-standard").split("\0")
    rows = []
    for name in sorted(set(names) - {""}):
        path = ROOT / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or path.is_symlink():
            raise AdapterError(f"source identity contains a non-regular file: {name}")
        rows.append(f"{name}\0{stat.S_IMODE(info.st_mode):o}\0{digest(path)}")
    return {"head": git("rev-parse", "HEAD"), "tree": git("rev-parse", "HEAD^{tree}"),
            "filesSha256": sha256_bytes("\n".join(rows).encode()),
            "dirty": bool(git("status", "--porcelain=v1", "--untracked-files=all"))}


def parse_destination(destination: str, resources: Path,
                      expected_owner: str) -> tuple[str, str]:
    match = DESTINATION_RE.fullmatch(destination)
    if match is None:
        raise AdapterError("destination must be one explicit iOS Simulator UUID")
    CAPTURE_PREFLIGHT["validate_target"]("ios", match.group(1))
    raw = regular_bytes(resources, 64 * 1024)
    try:
        value = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AdapterError(f"invalid JSON: {resources}") from error
    simulator = value.get("ios_simulator") if isinstance(value, dict) else None
    if (not expected_owner or not isinstance(value, dict)
            or value.get("owner") != expected_owner
            or not isinstance(simulator, dict)
            or simulator.get("id") != match.group(1)
            or not isinstance(simulator.get("name"), str) or not simulator["name"]):
        raise AdapterError("destination does not match the explicitly owned Simulator")
    try:
        devices = json.loads(checked(
            ["xcrun", "simctl", "list", "devices", "available", "--json"]))
    except (json.JSONDecodeError, UnicodeDecodeError) as error:
        raise AdapterError("simctl emitted invalid device JSON") from error
    groups = devices.get("devices") if isinstance(devices, dict) else None
    if not isinstance(groups, dict) or any(not isinstance(items, list)
                                           for items in groups.values()):
        raise AdapterError("simctl device inventory has an invalid shape")
    matches = [item for items in groups.values() for item in items
               if isinstance(item, dict) and item.get("udid") == match.group(1)]
    if (len(matches) != 1 or matches[0].get("name") != simulator["name"]
            or matches[0].get("state") != "Booted"
            or matches[0].get("isAvailable") is False):
        raise AdapterError("owned Simulator UUID, name, or boot state does not match simctl")
    return match.group(1), sha256_bytes(raw)


def verify_resource_manifest_unchanged(resources: Path, expected_sha256: str) -> None:
    if digest(resources) != expected_sha256:
        raise AdapterError("platform test resource manifest changed during the gate")


def reset_fixture_installation(simulator: str, resources: Path,
                               owner: str, output: Path) -> None:
    # Updating an installed Simulator app can hard-link unchanged assets to
    # containermanagerd's retired installation cache. Start each synthetic
    # test afresh instead of weakening the installed-artifact link checks.
    actual, _ = parse_destination(
        f"platform=iOS Simulator,id={simulator}", resources, owner)
    records = []
    for label, package in (("runner", RUNNER_PACKAGE), ("app", PACKAGE)):
        arguments = ["xcrun", "simctl", "uninstall", actual, package]
        log = output / f"uninstall-fixture-{label}.log"
        started = time.time_ns()
        process = execute(arguments, timeout=120, stdout_path=log)
        records.append({"command": arguments, "exitCode": process.returncode,
                        "startedNs": started, "finishedNs": time.time_ns(),
                        "log": log.name, "logSha256": digest(log)})
        atomic_json(output / "fixture-installation-reset.json", records)
        # simctl can report 3 when the isolated app is already absent.
        # Keep that outcome visible; every other failure stops execution.
        if process.returncode not in (0, 3):
            raise AdapterError("isolated Simulator fixture uninstall failed")


def validate_manifest_contract(case_id: str) -> None:
    value = strict_json(MANIFEST, 256 * 1024)
    cases = value.get("cases") if isinstance(value, dict) else None
    selected = [case for case in cases or [] if isinstance(case, dict) and case.get("id") == case_id]
    if len(selected) != 1:
        raise AdapterError("signing UI manifest omitted or duplicated the selected iOS case")
    actual, expected = selected[0], CASES[case_id]
    invocations = actual.get("invocations")
    expected_invocations = [(identifier, "RunnerAppUITests/AppFlowUITests/" + leaf)
                            for identifier, leaf, _, _ in expected["invocations"]]
    actual_invocations = [(item.get("id"), item.get("testId")) for item in invocations or []
                          if isinstance(item, dict)]
    if (actual.get("platform") != "ios" or actual.get("flow") != expected["flow"]
            or actual.get("preseededWallet") is not (expected["flow"] != "ordinary")
            or actual.get("implemented") is not True
            or actual.get("requiresOriginalPcztVerification") is not True
            or not isinstance(invocations, list)
            or any(not isinstance(item, dict) for item in invocations)
            or actual_invocations != expected_invocations
            or any(item.get("completion") != expected["completion"] for item in invocations or [])):
        raise AdapterError("selected iOS case differs from the fixed adapter contract")


def require_fresh_directory(path: Path, label: str) -> Path:
    path = path.absolute()
    if path.exists() or path.is_symlink():
        raise AdapterError(f"{label} must be a fresh path")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.mkdir(mode=0o700)
    return path


def build_command(destination: str, derived: Path) -> list[str]:
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", destination,
        "-derivedDataPath", str(derived), "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-",
        "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E",
        f"VAULT_APP_BUNDLE_IDENTIFIER={PACKAGE}", "VAULT_E2E_FIXTURE_NETWORK=testnet",
        "VAULT_NATIVE_PRODUCER_CORPUS=signing-round-v1", "-parallel-testing-enabled", "NO",
        "build-for-testing",
    ]


def prebuilt_command_matches(recorded: object, destination: str, derived: Path) -> bool:
    if recorded == build_command(destination, derived):
        return True
    if (not isinstance(recorded, list)
            or any(not isinstance(item, str) for item in recorded)):
        return False
    # xcodebuild -sdk iphonesimulator build-for-testing produces a
    # simulator-UDID-independent bundle; allow reusing one verified receipt
    # across explicit simulator destinations when every other argument matches.
    try:
        dest_index = recorded.index("-destination")
    except ValueError:
        return False
    if dest_index + 1 >= len(recorded):
        return False
    built_dest = recorded[dest_index + 1]
    if DESTINATION_RE.fullmatch(built_dest) is None:
        return False
    return recorded == build_command(built_dest, derived)


def resolve_build(derived: Path) -> dict:
    products = derived / "Build/Products"
    manifests = list(products.glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise AdapterError("build must produce exactly one RunnerAppE2E xctestrun")
    manifest_path = manifests[0]
    manifest = plistlib.loads(regular_bytes(manifest_path, 8 * 1024 * 1024))
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise AdapterError("unexpected UI test manifest target set")
    target = manifest["RunnerAppUITests"]
    if not isinstance(target, dict):
        raise AdapterError("invalid UI test manifest target")
    if (target.get("TestHostBundleIdentifier") != RUNNER_PACKAGE
            or target.get("TestBundlePath") != "__TESTHOST__/PlugIns/RunnerAppUITests.xctest"):
        raise AdapterError("unexpected UI test host or bundle path")

    def resolved(key: str) -> Path:
        value = target.get(key)
        if not isinstance(value, str):
            raise AdapterError(f"missing {key} in UI test manifest")
        value = value.replace("__TESTROOT__", str(manifest_path.parent.absolute()))
        path = Path(value).absolute()
        if not path.is_relative_to(manifest_path.parent.absolute()):
            raise AdapterError(f"{key} escaped the built products directory")
        return path

    app, runner = resolved("UITargetAppPath"), resolved("TestHostPath")
    app_info = plistlib.loads(regular_bytes(app / "Info.plist", 1024 * 1024))
    runner_info = plistlib.loads(regular_bytes(runner / "Info.plist", 1024 * 1024))
    if (app_info.get("CFBundleIdentifier") != PACKAGE
            or runner_info.get("CFBundleIdentifier") != RUNNER_PACKAGE):
        raise AdapterError("build produced a non-isolated app or UI runner")
    return {"manifest": manifest_path, "app": app, "runner": runner,
            "appSha256": tree_digest(app), "testArtifactSha256": tree_digest(runner),
            "xctestrunSha256": digest(manifest_path)}


def inspect_entitlements(bundle: Path, output: Path, label: str) -> dict:
    path = output / f"{label}-entitlements.plist"
    log = output / f"{label}-entitlements.log"
    inspected = execute(
        ["/usr/bin/codesign", "--display", "--xml", "--entitlements", path, bundle],
        timeout=60, stdout_path=log)
    if inspected.returncode:
        raise AdapterError(f"{label} bundle entitlements could not be inspected")
    record = {"fileExtractionExitCode": 0, "fileExtractionLogSha256": digest(log)}
    if path.exists() or path.is_symlink():
        try:
            value = plistlib.loads(regular_bytes(path, 1024 * 1024))
        except plistlib.InvalidFileException as error:
            raise AdapterError(f"{label} bundle entitlements are invalid") from error
        if not isinstance(value, dict):
            raise AdapterError(f"{label} bundle entitlements are not a dictionary")
        return {**record, "state": "present", "plistSha256": digest(path)}

    # codesign(1): no entitlement data produces no file, without an error.
    # Independently observe stdout; do not synthesize an empty plist.
    stdout_path = output / f"{label}-entitlements-stdout.bin"
    stderr_path = output / f"{label}-entitlements-stdout.log"
    with stdout_path.open("xb") as stdout, stderr_path.open("xb") as stderr:
        observed = subprocess.run(
            ["/usr/bin/codesign", "--display", "--xml", "--entitlements", "-", str(bundle)],
            cwd=ROOT, stdout=stdout, stderr=stderr, timeout=60, check=False)
    if observed.returncode or stdout_path.stat().st_size != 0:
        raise AdapterError(f"{label} absent entitlements contradict stdout extraction")
    return {**record, "state": "absent", "stdoutExtractionExitCode": 0,
            "stdoutSha256": digest(stdout_path), "stdoutLogSha256": digest(stderr_path)}


def verify_adhoc_signatures(built: dict, output: Path) -> dict:
    output.mkdir(mode=0o700)
    bundles = {
        "app": built["app"],
        "uiRunner": built["runner"],
        "uiTest": built["runner"] / "PlugIns/RunnerAppUITests.xctest",
    }
    records = {}
    for label, bundle in bundles.items():
        if not bundle.is_dir() or bundle.is_symlink():
            raise AdapterError(f"missing signed {label} bundle")
        verify_log = output / f"{label}-verify.log"
        verified = execute(
            ["/usr/bin/codesign", "--verify", "--strict", bundle],
            timeout=60, stdout_path=verify_log)
        if verified.returncode:
            raise AdapterError(f"{label} bundle does not have a valid signature")
        display_log = output / f"{label}-display.log"
        displayed = execute(
            ["/usr/bin/codesign", "--display", "--verbose=4", bundle],
            timeout=60, stdout_path=display_log)
        details = regular_bytes(display_log, 256 * 1024).decode(errors="replace")
        if (displayed.returncode or "Signature=adhoc" not in details
                or "linker-signed" in details.lower()):
            raise AdapterError(f"{label} bundle is not a proper ad-hoc signature")
        entitlements = inspect_entitlements(bundle, output, label)
        records[label] = {
            "bundleSha256": tree_digest(bundle),
            "verifySha256": digest(verify_log),
            "displaySha256": digest(display_log),
            "entitlements": entitlements,
        }
    return records


def inject_manifest(source: Path, destination: Path, selector: str,
                    run_id: str, nonce: str, voting_reviews: str | None = None) -> str:
    if not HEX64_RE.fullmatch(run_id) or not HEX64_RE.fullmatch(nonce) or run_id == nonce:
        raise AdapterError("invalid fresh execution nonces")
    manifest = plistlib.loads(regular_bytes(source, 8 * 1024 * 1024))
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise AdapterError("unexpected UI test manifest target set")
    target = manifest["RunnerAppUITests"]
    if (target.get("TestHostBundleIdentifier") != RUNNER_PACKAGE
            or target.get("TestBundlePath") != "__TESTHOST__/PlugIns/RunnerAppUITests.xctest"):
        raise AdapterError("unexpected UI test host or bundle path")

    def relocate(value):
        if isinstance(value, str):
            return value.replace("__TESTROOT__", str(source.parent.absolute()))
        if isinstance(value, list):
            return [relocate(item) for item in value]
        if isinstance(value, dict):
            return {key: relocate(item) for key, item in value.items()}
        return value

    manifest = relocate(manifest)
    target = manifest["RunnerAppUITests"]
    bindings = {"VAULT_SIGNING_UI_RUN_ID": run_id, "VAULT_SIGNING_UI_NONCE": nonce}
    if selector.endswith("/testCanonicalSigningRoundOrdinaryDone"):
        bindings["VAULT_SIGNING_UI_SAPLING_CYCLE"] = "1"
    if selector.split("/")[-1] in {
            "testCanonicalSigningRoundIndependentRequests", "testCanonicalSigningRoundPq16Done",
            "testCanonicalSigningRoundVotingSingle", "testCanonicalSigningRoundVotingMulti"}:
        bindings["VAULT_SIGNING_UI_PRESEEDED"] = "1"
    if voting_reviews is not None:
        if not 0 < len(voting_reviews.encode()) <= 64 * 1024:
            raise AdapterError("invalid bounded voting review input")
        bindings["VAULT_VOTING_REVIEWS_JSON"] = voting_reviews
    scrub = {"VAULT_SIGNING_UI_PRESEEDED", "VAULT_SIGNING_UI_RUN_ID", "VAULT_SIGNING_UI_NONCE",
             "VAULT_VOTING_REVIEWS_JSON", "VAULT_SIGNING_UI_SAPLING_CYCLE"}
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables",
                "UITargetAppEnvironmentVariables"):
        values = target.get(key, {})
        if not isinstance(values, dict):
            raise AdapterError("invalid UI test environment")
        values = {name: value for name, value in values.items() if name not in scrub}
        if key != "UITargetAppEnvironmentVariables":
            values.update(bindings)
        target[key] = values
    target["OnlyTestIdentifiers"] = [selector.removeprefix("RunnerAppUITests/")]
    target.pop("SkipTestIdentifiers", None)
    target.pop("UseDestinationArtifacts", None)
    target.pop("TestBundleDestinationRelativePath", None)
    target.pop("UITargetAppBundleIdentifier", None)
    target["UITargetAppCommandLineArguments"] = []
    target.update(CAPTURE_POLICY)
    with destination.open("xb") as stream:
        plistlib.dump(manifest, stream, sort_keys=True)
    effective = plistlib.loads(regular_bytes(destination, 8 * 1024 * 1024))["RunnerAppUITests"]
    if (effective.get("OnlyTestIdentifiers") != [selector.removeprefix("RunnerAppUITests/")]
            or "SkipTestIdentifiers" in effective
            or any(effective.get(key, {}).get(name) != value for key in (
                "EnvironmentVariables", "TestingEnvironmentVariables")
                for name, value in bindings.items())
            or any(name in effective.get("UITargetAppEnvironmentVariables", {})
                   for name in scrub)
            or any(effective.get(key) != value for key, value in CAPTURE_POLICY.items())):
        raise AdapterError("effective test selection or nonce binding changed")
    return digest(destination)


def packaged_voting_reviews(app: Path) -> str:
    root = app / "vault-app-e2e/signing-round-v1"
    reviews = {}
    for case in ("voting-single", "voting-multi"):
        path = root / case / "rounds/000-review.json"
        value = strict_json(path, 32 * 1024)
        if (not isinstance(value, dict)
                or value.get("schema") != "vault.recoverable-voting-app-review.v1"
                or value.get("sourceIndexSha256")
                != "44ed1c1f7072dd6e48cd760405a2708c9327e7db699509c918db2b44667823bc"):
            raise AdapterError("packaged voting review differs from the approved fixture helper")
        reviews[case] = value
    return json.dumps(reviews, sort_keys=True, separators=(",", ":"))


def packaged_fixture_contract(app: Path) -> dict:
    root = app / "vault-app-e2e/signing-round-v1"
    index_path = root / "index.json"
    index = strict_json(index_path, 1024 * 1024)
    if (not isinstance(index, dict)
            or set(index) != {"schema", "network", "cases", "files", "urTypes"}
            or index["schema"] != "vault.signing-round-app-e2e-fixtures.v1"
            or index["network"] != "testnet"):
        raise AdapterError("shared signing-round fixture manifest identity changed")
    ur_types = index["urTypes"]
    if (not isinstance(ur_types, dict)
            or set(ur_types) != {"account", "roundRequest", "roundResponse"}
            or not isinstance(ur_types["account"], str)
            or re.fullmatch(r"[a-z0-9-]{2,8}-account", ur_types["account"]) is None):
        raise AdapterError("shared signing-round fixture UR family identity changed")
    namespace = ur_types["account"].removesuffix("-account")
    if (ur_types["roundRequest"] != f"{namespace}-round-request"
            or ur_types["roundResponse"] != f"{namespace}-round-response"):
        raise AdapterError("shared signing-round request/response UR family pair changed")
    cases = index["cases"]
    if (not isinstance(cases, list)
            or any(not isinstance(item, dict) or set(item) != {"case", "roundCount"}
                   for item in cases)
            or {item["case"]: item["roundCount"] for item in cases}
               != EXPECTED_FIXTURE_CASES
            or len(cases) != len(EXPECTED_FIXTURE_CASES)):
        raise AdapterError("shared signing-round fixture case inventory changed")
    files = index["files"]
    if not isinstance(files, list):
        raise AdapterError("shared signing-round fixture file inventory is invalid")
    committed = {}
    for entry in files:
        if (not isinstance(entry, dict) or set(entry) != {"path", "bytes", "sha256"}
                or not isinstance(entry["path"], str)
                or Path(entry["path"]).is_absolute() or ".." in Path(entry["path"]).parts
                or type(entry["bytes"]) is not int
                or not 0 < entry["bytes"] <= 4 * 1024 * 1024
                or not isinstance(entry["sha256"], str)
                or HEX64_RE.fullmatch(entry["sha256"]) is None
                or entry["path"] in committed):
            raise AdapterError("shared signing-round fixture commitment is invalid")
        committed[entry["path"]] = entry
    actual = set()
    for path in root.rglob("*"):
        if path == index_path:
            continue
        if path.is_symlink():
            raise AdapterError("packaged fixture contains an unsafe file")
        if path.is_dir():
            continue
        if not path.is_file():
            raise AdapterError("packaged fixture contains an unsafe file")
        actual.add(str(path.relative_to(root)))
    if set(committed) != actual:
        raise AdapterError("packaged fixture files differ from the shared manifest")
    for relative, entry in committed.items():
        data = regular_bytes(root / relative, 4 * 1024 * 1024)
        if len(data) != entry["bytes"] or sha256_bytes(data) != entry["sha256"]:
            raise AdapterError("packaged fixture differs from the shared manifest")
    for case in EXPECTED_FIXTURE_CASES:
        if f"{case}/account-pairing.cbor" in committed:
            raise AdapterError("obsolete account-pairing fixture remains in the shared manifest")
        if f"{case}/account-export.cbor" not in committed:
            raise AdapterError("semantic account export is absent from the shared manifest")
    counts = {}
    for case, round_index in sorted(
        (case, index) for spec in CASES.values() for _, _, _, cycles in spec["invocations"]
        for case, index, _ in cycles
    ):
        relative = f"{case}/rounds/{round_index:03d}-request-frames.json"
        if relative not in committed:
            raise AdapterError("shared manifest omitted a signing UI request fixture")
        frames = strict_json(root / relative, 1024 * 1024)
        if (not isinstance(frames, dict)
                or set(frames) != {"schema", "message", "urType", "fragmentDataBytes", "frames"}
                or frames["schema"] != "vault.signing-round-app-e2e-frames.v1"
                or frames["message"] != "SigningRoundRequest"
                or frames["urType"] != ur_types["roundRequest"]
                or type(frames["fragmentDataBytes"]) is not int
                or not 1 <= frames["fragmentDataBytes"] <= 1536
                or not isinstance(frames["frames"], list) or not frames["frames"]
                or any(not isinstance(frame, str)
                       or not frame.startswith(f"ur:{ur_types['roundRequest']}/")
                       or len(frame.encode()) > 4096 for frame in frames["frames"])):
            raise AdapterError("shared request-frame fixture is not typed vv round-request UR")
        if case == "pq16" and len(frames["frames"]) != 18:
            raise AdapterError("expected 18 PQ16 request frames")
        counts[case, round_index] = len(frames["frames"])
    account_export_sha256 = {
        case: committed[f"{case}/account-export.cbor"]["sha256"]
        for case in EXPECTED_FIXTURE_CASES
    }
    return {"requestCounts": counts, "urTypes": ur_types,
            "accountExportSha256": account_export_sha256}


def test_command(manifest: Path, destination: str, selector: str, result: Path) -> list[str]:
    return ["xcodebuild", "test-without-building", "-xctestrun", str(manifest),
            "-destination", destination, "-parallel-testing-enabled", "NO",
            "-only-testing:" + selector, "-collect-test-diagnostics", "never",
            "-resultBundlePath", str(result)]


def xcresult_counts(summary: dict, tests: dict, simulator: str, leaf_id: str) -> dict:
    expected = {"failedTests": 0, "passedTests": 1, "skippedTests": 0,
                "expectedFailures": 0}
    configurations = summary.get("devicesAndConfigurations")
    if (summary.get("result") != "Passed" or summary.get("totalTestCount") != 1
            or not isinstance(configurations, list) or len(configurations) != 1):
        raise AdapterError("focused selector did not pass exactly once")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value
               for key, value in expected.items()):
            raise AdapterError("focused selector failed, skipped, or expected-failed")
    devices = tests.get("devices")
    if not isinstance(devices, list) or len(devices) != 1:
        raise AdapterError("xcresult must contain one Simulator device")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise AdapterError("xcresult belongs to another destination")
    found = []

    def visit(nodes):
        if not isinstance(nodes, list):
            raise AdapterError("invalid xcresult test tree")
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                found.append((node.get("nodeIdentifier", "").removesuffix("()"), node.get("result")))
            visit(node.get("children", []))

    visit(tests.get("testNodes", []))
    expected_id = "AppFlowUITests/" + leaf_id
    if found != [(expected_id, "Passed")]:
        raise AdapterError("xcresult contains an extra, missing, retried, or wrong test")
    return {"total": 1, "executed": 1, "passed": 1, "failed": 0,
            "skipped": 0, "notRun": 0, "expectedFailures": 0}


def method_body(source: str, name: str) -> str:
    marker = f"func {name}("
    start = source.find(marker)
    if start < 0:
        raise AdapterError(f"missing required UI test source: {name}")
    opening = source.find("{", start)
    if opening < 0:
        raise AdapterError(f"missing required UI test body: {name}")
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AdapterError(f"unterminated required UI test source: {name}")


def completion_source_evidence(leaf_id: str) -> dict:
    source = regular_bytes(SOURCE, 2 * 1024 * 1024).decode()
    body = method_body(source, leaf_id)
    if leaf_id in {"testCanonicalSigningRoundVotingSingle", "testCanonicalSigningRoundVotingMulti"}:
        body += "\n" + method_body(source, "runCanonicalVotingReview")
    required = ['captureCanonicalSigningRoundResponse(', 'tap(identifier: "vault.response.done")', "waitForLockedHome()", "assertFinalSigningHomeHasNoResponseCard()",
                'XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)']
    if leaf_id == "testCanonicalSigningRoundIndependentRequests":
        required = ['captureCanonicalSigningRoundResponse(', 'tap(identifier: "vault.response.done")',
                    'assertCleanUsableHomeAfterDone()', 'waitForLockedHome()',
                    'tap(identifier: "vault.action.scan_request")'] + required
    position = 0
    for marker in required:
        position = body.find(marker, position)
        if position < 0:
            raise AdapterError(
                "UI test does not prove response, Done, locked Home, and no key prompt in order")
        position += len(marker)
    return {"source": str(SOURCE.relative_to(ROOT)), "method": leaf_id,
            "bodySha256": sha256_bytes(body.encode())}


def validate_final_home(value: object) -> dict:
    expected = {"source": "NativeBridge.signingRounds.hasOwner", "witness": "post-done-home",
                "canonicalOwnerPresent": False, "observations": 1,
                "unifiedOwnerPresent": False, "unifiedPassivePresent": False}
    if (not isinstance(value, dict) or value != expected
            or value.get("canonicalOwnerPresent") is not False
            or value.get("unifiedOwnerPresent") is not False or value.get("unifiedPassivePresent") is not False
            or type(value.get("observations")) is not int):
        raise AdapterError("missing post-Done canonical owner-zero observation")
    return value


def _exact_int(value: object, *, minimum: int = 0) -> bool:
    return type(value) is int and value >= minimum


def _validate_ios_capture_base(record: object, expected_fields: set[str]) -> dict:
    if not isinstance(record, dict) or set(record) != expected_fields:
        raise AdapterError("iOS unified logical-capture evidence shape changed")
    if (record["cameraAuthorized"] is not True
            or record["evidenceScope"] != "synthetic_logical_capture"
            or record["physicalCameraEvidence"] is not False
            or not _exact_int(record["neutralFragments"], minimum=1)
            or record["neutralFragments"] != 1
            or record["captureInstalled"] is not True
            or not _exact_int(record["captureToken"], minimum=1)
            or not _exact_int(record["captureViewId"])
            or not _exact_int(record["captureGeneration"])
            or not _exact_int(record["sourceEpoch"], minimum=1)
            or not isinstance(record["sourceHandle"], str)
            or HEX64_RE.fullmatch(record["sourceHandle"]) is None
            or not isinstance(record["logicalLifecycleOrder"], list)
            or any(not isinstance(item, str) or not item
                   for item in record["logicalLifecycleOrder"])):
        raise AdapterError("iOS unified logical-capture origin is invalid")
    return record


def _validate_ios_capture_closed(record: dict) -> None:
    if (record["captureFactsClosed"] is not True
            or record["wasRunning"] is not True
            or not _exact_int(record["closedCount"], minimum=1)
            or record["closedCount"] != 1
            or record["stopConfirmed"] is not True
            or record["stopEvidence"] != "CLOSED"
            or record["rootReleased"] is not True
            or record["releasedCaptureToken"] != record["captureToken"]
            or type(record["releasedCaptureToken"]) is not int):
        raise AdapterError("iOS unified logical-capture close/drain/release is invalid")


def validate_ios_request_handoff(record: object, frame_count: int) -> None:
    fields = IOS_CAPTURE_BASE_FIELDS | IOS_CAPTURE_CLOSED_FIELDS | {
        "sourceFenced", "hiddenAdoptionObserved", "selection", "terminalCapture",
        "selectedAckObserved", "sameCaptureTransferred", "selectedEpoch",
        "selectedTailFirstOrdinal", "selectedTailCount", "firstFragmentReinjected",
        "selectedHandle", "sameStableSessionAttested", "selectedCaptureToken",
        "selectedCaptureViewId", "selectedCaptureGeneration",
    }
    value = _validate_ios_capture_base(record, fields)
    _validate_ios_capture_closed(value)
    if (not _exact_int(frame_count, minimum=2)
            or value["sourceFenced"] is not True
            or value["hiddenAdoptionObserved"] is not True
            or value["selection"] != "request"
            or value["terminalCapture"] is not False
            or value["selectedAckObserved"] is not True
            or value["sameCaptureTransferred"] is not True
            or value["sameStableSessionAttested"] is not True
            or not isinstance(value["selectedHandle"], str)
            or HEX64_RE.fullmatch(value["selectedHandle"]) is None
            or value["selectedHandle"] == value["sourceHandle"]
            or value["selectedCaptureToken"] != value["captureToken"]
            or type(value["selectedCaptureToken"]) is not int
            or value["selectedCaptureViewId"] != value["captureViewId"]
            or type(value["selectedCaptureViewId"]) is not int
            or value["selectedCaptureGeneration"] != value["captureGeneration"]
            or type(value["selectedCaptureGeneration"]) is not int
            or not _exact_int(value["selectedEpoch"], minimum=2)
            or value["selectedEpoch"] != value["sourceEpoch"] + 1
            or not _exact_int(value["selectedTailFirstOrdinal"], minimum=1)
            or value["selectedTailFirstOrdinal"] != 2
            or not _exact_int(value["selectedTailCount"])
            or value["selectedTailCount"] != frame_count - 1
            or value["firstFragmentReinjected"] is not False
            or value["captureConsumerAtRelease"] != "selected_request"
            or value["logicalLifecycleOrder"] != [
                "captureInstalled", "sourceFenced", "nativePrefixConsumed",
                "sameCaptureTransferred", "nativeSelectionAckAccepted", "selectedTailResumed",
                "captureClosedAppDrained", "syntheticCameraClosed",
                "transferredRequestRenderedHiddenAcknowledged", "captureRootReleased",
            ]):
        raise AdapterError("iOS partial request did not preserve one selected capture and tail")


def validate_ios_address_handoff(record: object) -> None:
    fields = IOS_CAPTURE_BASE_FIELDS | IOS_CAPTURE_CLOSED_FIELDS | {
        "sourceFenced", "hiddenAdoptionObserved", "selection", "terminalCapture",
        "selectedAckObserved", "firstFragmentReinjected", "selectedHandle",
    }
    value = _validate_ios_capture_base(record, fields)
    _validate_ios_capture_closed(value)
    if (value["sourceFenced"] is not True
            or value["hiddenAdoptionObserved"] is not True
            or value["selection"] != "address"
            or value["terminalCapture"] is not True
            or value["selectedAckObserved"] is not True
            or not isinstance(value["selectedHandle"], str)
            or HEX64_RE.fullmatch(value["selectedHandle"]) is None
            or value["selectedHandle"] == value["sourceHandle"]
            or value["firstFragmentReinjected"] is not False
            or value["captureConsumerAtRelease"] != "source_terminal_address"
            or value["logicalLifecycleOrder"] != [
                "captureInstalled", "sourceFenced", "captureClosedAppDrained",
                "syntheticCameraClosed", "nativePrefixConsumed",
                "nativeSelectionAckAccepted", "terminalAddressRenderedHiddenAcknowledged",
                "captureRootReleased",
            ]):
        raise AdapterError("iOS address handoff did not close/drain before native adoption and rendered release")


def validate_ios_unknown_handoff(record: object) -> None:
    fields = IOS_CAPTURE_BASE_FIELDS | {
        "unsupportedObserved", "captureFactsClosed", "wasRunning",
        "rootReleased", "releasedCaptureToken", "captureConsumerAtRelease",
    }
    value = _validate_ios_capture_base(record, fields)
    if (value["unsupportedObserved"] is not True
            or value["captureFactsClosed"] is not True
            or value["wasRunning"] is not True
            or value["rootReleased"] is not True
            or value["releasedCaptureToken"] != value["captureToken"]
            or type(value["releasedCaptureToken"]) is not int
            or value["captureConsumerAtRelease"] != "source_unselected"
            or value["logicalLifecycleOrder"] != [
                "captureInstalled", "unsupportedObserved", "captureClosedAppDrained",
                "unselectedSourceRenderedHiddenAcknowledged", "captureRootReleased",
            ]):
        raise AdapterError("iOS rejected neutral capture did not drain and release exactly")


def validate_app_evidence(value: object, profile: str, request_frame_count: int | list[int],
                          expected_pairing_sha256: str) -> None:
    if (not isinstance(value, dict) or value.get("schema") != "vault.ios-signing-round-app-e2e.v2"
            or value.get("network") != "testnet"
            or value.get("syntheticOnly") != SIGNING_SYNTHETIC_ONLY):
        raise AdapterError("missing actual signing-round application evidence")
    signing = value.get("signingRound")
    counts = request_frame_count if isinstance(request_frame_count, list) else [request_frame_count]
    sapling_cycle = profile == "ordinary" and len(counts) == 3
    expected_count = 3 if sapling_cycle else (2 if profile == "two-round" else 1)
    if (not isinstance(signing, dict) or signing.get("profile") != profile
            or signing.get("preseededWallet") is not (profile in {"two-round", "pq16", "voting-single", "voting-multi"})
            or signing.get("scanCount") != expected_count
            or signing.get("reviewCalls") != expected_count
            or signing.get("approveCalls") != expected_count
            or signing.get("finishCalls") != expected_count
            or (sapling_cycle and signing.get("includesSaplingCycle") is not True)):
        raise AdapterError("application evidence does not match the executed signing profile")
    if signing.get("pairingSha256") != expected_pairing_sha256:
        raise AdapterError("signing-round evidence pairing digest differs from installed fixture")
    validate_final_home(signing.get("finalHome"))
    authorizations = signing.get("selectedAuthorizations")
    expected_authorization = {
        "rootRecordReadDelta": 2,
        "selectedPasscodePromptDelta": 1,
        "syntheticOsAuthenticationPromptDelta": 0,
    }
    # These are observations from the test application's native Root64 queries
    # and the actual selected-wallet keypad, not hardware authentication claims.
    if (not isinstance(authorizations, list)
            or len(authorizations) != expected_count
            or any(not isinstance(item, dict)
                   or set(item) != set(expected_authorization)
                   or any(type(item[key]) is not int or item[key] != expected
                          for key, expected in expected_authorization.items())
                   for item in authorizations)):
        raise AdapterError("each signing action requires one fresh selected-wallet PIN and no OS prompt")
    handoffs = signing.get("unifiedHandoffs")
    if len(counts) != expected_count or not isinstance(handoffs, list) or len(handoffs) != expected_count:
        raise AdapterError("missing exact iOS unified logical-capture handoff")
    for handoff, count in zip(handoffs, counts):
        validate_ios_request_handoff(handoff, count)
    for key in ("sourceHandle", "selectedHandle"):
        if len({record[key] for record in handoffs}) != expected_count:
            raise AdapterError("independent scans reused a handle")


def collect_attachments(result: Path, leaf_id: str, output: Path) -> tuple[Path, list[dict]]:
    exported = output / "attachments"
    completed = execute(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
                         "--test-id", f"AppFlowUITests/{leaf_id}()", "--output-path", exported],
                        timeout=180)
    if completed.returncode:
        raise AdapterError("xcresult attachment export failed")
    manifest = strict_json(exported / "manifest.json", 1024 * 1024)
    if (not isinstance(manifest, list) or len(manifest) != 1
            or manifest[0].get("testIdentifier") != f"AppFlowUITests/{leaf_id}()"
            or not isinstance(manifest[0].get("attachments"), list)):
        raise AdapterError("attachments belong to another test")
    return exported, manifest[0]["attachments"]


def response_rows(rows: list[dict], profile: str, suffix: str, simulator: str) -> list[dict]:
    prefix = f"native-producer-{profile}-{suffix}-frame-"
    pattern = re.compile(rf"^{re.escape(prefix)}([0-9]{{3}})_0_[A-Fa-f0-9-]{{36}}\.png$")
    selected = []
    for row in rows:
        match = pattern.fullmatch(row.get("suggestedHumanReadableName", ""))
        if match:
            selected.append((int(match.group(1)), row))
    selected.sort(key=lambda item: item[0])
    if (not (len(selected) == 209 if profile == "pq16" else 1 <= len(selected) <= 12)
            or [index for index, _ in selected] != list(range(1, len(selected) + 1))
            or any(row.get("isAssociatedWithFailure") is not False
                   or row.get("deviceId") != simulator for _, row in selected)):
        raise AdapterError(f"missing, failed, or reordered response QR screenshots: {profile}/{suffix}")
    return [row for _, row in selected]


def verify_response_cycle(rows: list[dict], exported: Path, output: Path,
                          case: str, round_index: int, verifier: Path,
                          response_ur_type: str) -> dict:
    tasks = []
    screenshots = []
    for index, row in enumerate(rows, start=1):
        exported_name = row.get("exportedFileName")
        if not isinstance(exported_name, str) or Path(exported_name).name != exported_name:
            raise AdapterError("unsafe response screenshot attachment name")
        screenshot = exported / exported_name
        pixels = regular_bytes(screenshot, 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise AdapterError("response attachment is not PNG")
        decoded = output / f"decoded-{index:03}.json"
        tasks.append((index, screenshot, decoded))
        screenshots.append({"sha256": sha256_bytes(pixels), "bytes": len(pixels)})
    frames = []
    with ExitStack() as stack:
        decoder_script = ROOT / "scripts/decode-qr-screenshot.swift"
        decoder_command = ["swift", decoder_script]
        if len(tasks) > 4:
            temp_dir = Path(stack.enter_context(tempfile.TemporaryDirectory()))
            binary = temp_dir / "decode-qr-screenshot"
            compiled = execute(["swiftc", "-O", decoder_script, "-o", binary], timeout=180)
            if compiled.returncode:
                raise AdapterError("QR screenshot decoder failed to compile")
            decoder_command = [binary]

        def decode_one(item):
            index, screenshot, decoded = item
            result = execute([*decoder_command, screenshot, decoded], timeout=180)
            return index, result, decoded

        if len(tasks) > 1:
            with ThreadPoolExecutor(max_workers=min(6, len(tasks))) as executor:
                results = list(executor.map(decode_one, tasks))
        else:
            results = [decode_one(item) for item in tasks]
    for _, result, decoded in results:
        if result.returncode:
            raise AdapterError("actual response QR screenshot did not decode")
        value = strict_json(decoded, 16 * 1024)
        if (not isinstance(value, dict) or set(value) != {"synthetic", "decoder", "width", "height", "frames"}
                or value.get("synthetic") is not True or not isinstance(value.get("frames"), list)
                or len(value["frames"]) != 1):
            raise AdapterError("screenshot decoder output changed")
        frames.extend(value["frames"])
    if (not frames or any(not isinstance(frame, str)
                          or not frame.startswith(f"ur:{response_ur_type}/")
                          or len(frame.encode()) > 4096 for frame in frames)):
        raise AdapterError("decoded response is not typed vv round-response UR")
    frames_path = output / "decoded-frames.json"
    frames_path.write_bytes(canonical(frames))
    verified = execute([verifier, case, str(round_index), frames_path], timeout=180)
    if verified.returncode:
        raise AdapterError("original-PCZT response verification failed")
    try:
        receipt = json.loads(verified.stdout)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AdapterError("original-PCZT verifier emitted invalid receipt JSON") from error
    expected_keys = {"case", "roundIndex", "responseSha256", "childCount", "signatureCount"}
    if (not isinstance(receipt, dict) or set(receipt) != expected_keys
            or receipt.get("case") != case or receipt.get("roundIndex") != round_index
            or not isinstance(receipt.get("responseSha256"), str)
            or not HEX64_RE.fullmatch(receipt["responseSha256"])
            or type(receipt.get("childCount")) is not int or receipt["childCount"] < 1
            or type(receipt.get("signatureCount")) is not int or receipt["signatureCount"] < 1):
        raise AdapterError("original-PCZT verifier receipt changed or is incomplete")
    if case == "pq16" and (receipt["childCount"], receipt["signatureCount"]) != (1, 16):
        raise AdapterError("expected one payment with sixteen PQ signatures")
    if case in {"base-owned-sapling-ironwood", "base-external-sapling-ironwood"} and (receipt["childCount"] != 1 or receipt["signatureCount"] != 2):
        raise AdapterError("Sapling response requires exactly two original signatures")
    receipt_path = output / "original-pczt-verification.json"
    receipt_path.write_bytes(canonical({"case": case, "round": round_index,
                                        "screenshots": screenshots, "receipt": receipt}))
    return {"path": str(receipt_path), "sha256": digest(receipt_path)}


def app_evidence(simulator: str, output: Path, minimum_mtime_ns: int) -> tuple[dict, str]:
    container = CAPTURE_PREFLIGHT["ios_app_container"](simulator)
    source = container / "Documents/vault-app-e2e-evidence.json"
    if source.lstat().st_mtime_ns < minimum_mtime_ns:
        raise AdapterError("application evidence predates the focused UI execution")
    raw = regular_bytes(source, 256 * 1024)
    target = output / "app-evidence.json"
    target.write_bytes(raw)
    return strict_json(target, 256 * 1024), digest(target)


def bundle_inventory(root: Path) -> dict:
    if not root.is_dir() or root.is_symlink():
        raise AdapterError("installed artifact root is not a real directory")
    root_mode = stat.S_IMODE(root.lstat().st_mode)
    if root_mode & (stat.S_ISUID | stat.S_ISGID | stat.S_ISVTX | stat.S_IWOTH):
        raise AdapterError("artifact root has unexpected privileged or world-writable mode")
    rows = {".": {"type": "directory", "mode": root_mode}}
    for path in sorted(root.rglob("*")):
        info = path.lstat()
        mode = stat.S_IMODE(info.st_mode)
        if stat.S_ISLNK(info.st_mode):
            value = {"type": "symlink", "target": os.readlink(path), "mode": mode}
        else:
            if mode & (stat.S_ISUID | stat.S_ISGID | stat.S_ISVTX | stat.S_IWOTH):
                raise AdapterError("artifact has unexpected privileged or world-writable mode")
            if stat.S_ISREG(info.st_mode):
                value = {"type": "file", "sha256": digest(path), "mode": mode}
            elif stat.S_ISDIR(info.st_mode):
                value = {"type": "directory", "mode": mode}
            else:
                raise AdapterError("artifact contains an unsupported file type")
        rows[str(path.relative_to(root))] = value
    if len(rows) == 1:
        raise AdapterError("artifact inventory is empty")
    return rows


def compare_installed_bundle(built: Path, installed: Path, output: Path, label: str) -> dict:
    before, after = bundle_inventory(built), bundle_inventory(installed)
    manifest = {"built": before, "installed": after}
    manifest_path = output / f"{label}-file-manifest.json"
    atomic_json(manifest_path, manifest)
    # Mode bits are preserved as evidence, not confused with content identity.
    def content(rows):
        return {name: {key: value for key, value in row.items() if key != "mode"}
                for name, row in rows.items()}
    if content(before) != content(after):
        raise AdapterError(f"installed {label} path, type, link target or bytes differ")
    differences = [{"path": name, "builtMode": before[name]["mode"],
                    "installedMode": after[name]["mode"]}
                   for name in before if before[name]["mode"] != after[name]["mode"]]
    diff_path = output / f"{label}-mode-differences.json"
    atomic_json(diff_path, differences)
    return {"contentSha256": sha256_bytes(canonical(content(after))),
            "fileManifestSha256": digest(manifest_path),
            "modeDifferencesSha256": digest(diff_path), "modeDifferenceCount": len(differences)}


def installed_executable(bundle: Path, process: bool) -> dict:
    info = plistlib.loads(regular_bytes(bundle / "Info.plist", 1024 * 1024))
    name = info.get("CFBundleExecutable")
    package_type = "APPL" if process else "BNDL"
    if (not isinstance(name, str) or not name or "/" in name or name in {".", ".."}
            or info.get("CFBundlePackageType") != package_type):
        raise AdapterError("installed bundle executable metadata changed")
    binary = bundle / name
    mode = stat.S_IMODE(binary.lstat().st_mode)
    if (binary.is_symlink() or not binary.is_file()
            or not os.access(binary, os.R_OK)
            or (process and (not mode & 0o111 or not os.access(binary, os.X_OK)))):
        raise AdapterError("installed process executable lost execution permission")
    return {"path": name, "packageType": package_type, "mode": mode,
            "processExecutable": process, "sha256": digest(binary)}


def validate_installed_artifacts(simulator: str, built: dict, output: Path) -> str:
    output.mkdir(mode=0o700)
    app = Path(checked(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
    runner = Path(checked([
        "xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "app"]))
    comparisons = {
        "app": compare_installed_bundle(built["app"], app, output, "app"),
        "uiRunner": compare_installed_bundle(built["runner"], runner, output, "uiRunner"),
    }
    binaries = {
        "app": installed_executable(app, process=True),
        "uiRunner": installed_executable(runner, process=True),
        # XCTest is a loaded Mach-O bundle, not a launched process executable.
        "uiTest": installed_executable(runner / "PlugIns/RunnerAppUITests.xctest", process=False),
    }
    signatures = verify_adhoc_signatures({"app": app, "runner": runner}, output / "codesign")
    receipt = {"schema": "vizor.signing-ui-installed-artifacts.v1",
               "builtAppSha256": built["appSha256"], "builtRunnerSha256": built["testArtifactSha256"],
               "comparisons": comparisons, "executables": binaries, "signatures": signatures}
    path = output / "installed-artifacts.json"
    atomic_json(path, receipt)
    return digest(path)


def atomic_json(path: Path, value: dict) -> None:
    pending = path.with_suffix(path.suffix + ".pending")
    with pending.open("xb") as stream:
        stream.write(canonical(value))
    pending.replace(path)


def normalized_result(case_id: str, invocation_id: str, selector: str, source: dict,
                      app_sha: str, runner_sha: str, counts: dict,
                      completion_label: str, completion_sha: str,
                      verifier_sha: str, verifier_receipt_sha: str, final_home: dict, installed_sha: str) -> dict:
    validate_final_home(final_home)
    return {
        "schema": "vizor.signing-ui-result.v1", "caseId": case_id,
        "invocationId": invocation_id, "platform": "ios", "flow": CASES[case_id]["flow"],
        "testId": selector, "source": source,
        "build": {"source": source, "appSha256": app_sha,
                  "testArtifactSha256": runner_sha},
        "execution": {"phase": "ui-test", "selectedTestId": selector,
                      "result": "Passed", "counts": counts},
        "completion": {"preseededWallet": CASES[case_id]["flow"] != "ordinary",
                       "observed": True, "label": completion_label,
                       "evidenceSha256": completion_sha, "nativeFinalHome": final_home,
                       "installedArtifactsSha256": installed_sha},
        "originalPczt": {"required": True, "verified": True,
                         "verifier": f"verify_signing_round_app_response@{verifier_sha}",
                         "receiptSha256": verifier_receipt_sha},
    }


def prepare_build(args: argparse.Namespace, output: Path, before: dict) -> dict:
    derived = require_fresh_directory(args.derived_data, "DerivedData")
    build_argv = build_command(args.destination, derived)
    build_log = output / "build.log"
    build_started = time.time_ns()
    build_result = execute(build_argv, timeout=3600, stdout_path=build_log)
    build_finished = time.time_ns()
    if source_identity() != before:
        raise AdapterError("source changed during iOS UI build")
    build = {"source": before, "command": build_argv, "exitCode": build_result.returncode,
             "startedNs": build_started, "finishedNs": build_finished, "logSha256": digest(build_log)}
    if build_result.returncode:
        atomic_json(output / "build-receipt.json", {"source": before, "build": build})
        raise AdapterError(f"xcodebuild build-for-testing exited {build_result.returncode}")
    built = resolve_build(derived)
    signatures = verify_adhoc_signatures(built, output / "codesign")
    verifier_build = output / "verifier-build.log"
    verifier_result = execute(["cargo", "build", "--locked", "--offline", "-p", "vault-test-host",
                               "--bin", "verify_signing_round_app_response"], timeout=1800,
                              stdout_path=verifier_build)
    verifier = ROOT / "target/debug/verify_signing_round_app_response"
    if verifier_result.returncode or not verifier.is_file() or not os.access(verifier, os.X_OK):
        raise AdapterError("existing original-PCZT verifier did not build")
    build.update({key: built[key] for key in ("appSha256", "testArtifactSha256", "xctestrunSha256")})
    build.update(signatures=signatures, verifierSha256=digest(verifier))
    atomic_json(output / "build-receipt.json", {"source": before, "build": build})
    return build


def run_case(args: argparse.Namespace) -> dict:
    case = CASES[args.case_id]
    validate_manifest_contract(args.case_id)
    simulator, resource_sha = parse_destination(
        args.destination, args.resource_manifest, args.resource_owner)
    before = source_identity()
    if before["dirty"]:
        raise AdapterError("signing UI adapter requires a clean exact source")
    output = require_fresh_directory(args.output, "output")
    if args.prebuilt:
        preflight = strict_json(args.prebuilt / "build-receipt.json")
        build = preflight["build"]
        if (preflight.get("source") != before or build.get("source") != before or build["exitCode"] != 0
                or not prebuilt_command_matches(
                    build["command"], args.destination, args.derived_data.absolute())):
            raise AdapterError("iOS preflight build does not match source or configuration")
    else:
        build = prepare_build(args, output, before)
        if args.build_only:
            return build
    built = resolve_build(args.derived_data.absolute())
    verifier = ROOT / "target/debug/verify_signing_round_app_response"
    verifier_sha = digest(verifier)
    if (verifier_sha != build["verifierSha256"] or any(
            built[key] != build[key] for key in ("appSha256", "testArtifactSha256", "xctestrunSha256"))):
        raise AdapterError("iOS preflight build artifacts changed")
    fixture_contract = packaged_fixture_contract(built["app"])
    voting_reviews = packaged_voting_reviews(built["app"])
    run_id = secrets.token_hex(32)
    receipt = {"schema": "vizor.signing-ui-adapter-receipt.v1", "caseId": args.case_id,
               "source": before, "manifestSha256": digest(MANIFEST),
               "resourceManifestSha256": resource_sha,
               "resourceOwner": args.resource_owner, "runId": run_id,
               "build": build, "invocations": []}
    atomic_json(output / "adapter-receipt.json", receipt)

    for invocation_id, leaf_id, profile, cycles in case["invocations"]:
        invocation = output / invocation_id
        invocation.mkdir(mode=0o700)
        selector = "RunnerAppUITests/AppFlowUITests/" + leaf_id
        nonce = secrets.token_hex(32)
        effective = invocation / "selected.xctestrun"
        effective_sha = inject_manifest(
            built["manifest"], effective, selector, run_id, nonce,
            voting_reviews if profile.startswith("voting-") else None)
        result_bundle = invocation / "result.xcresult"
        command = test_command(effective, args.destination, selector, result_bundle)
        test_log = invocation / "test.log"
        verify_resource_manifest_unchanged(args.resource_manifest, resource_sha)
        # Fixed signing selectors use Light; other galleries must explicitly
        # invoke the standalone preflight with their requested appearance.
        CAPTURE_PREFLIGHT["preflight"](
            "ios", device=simulator, appearance="light",
            resources=args.resource_manifest, owner=args.resource_owner,
            output=invocation / "capture-preflight", app=None, skip_app_container=True)
        # Preflight installs the fixture; let XCTest install it afresh rather
        # than hard-link an update to containermanagerd's retired bundle cache.
        reset_fixture_installation(
            simulator, args.resource_manifest, args.resource_owner, invocation)
        started = time.time_ns()
        process = execute(command, timeout=3600, stdout_path=test_log)
        finished = time.time_ns()
        record = {"id": invocation_id, "nonce": nonce, "command": command,
                  "exitCode": process.returncode, "startedNs": started, "finishedNs": finished,
                  "xctestrunSha256": effective_sha, "testLogSha256": digest(test_log)}
        receipt["invocations"].append(record)
        atomic_json(output / "adapter-receipt.json", receipt)
        if source_identity() != before:
            raise AdapterError("source changed during iOS UI execution")
        if process.returncode:
            atomic_json(output / "adapter-receipt.json", receipt)
            raise AdapterError(f"focused UI selector exited {process.returncode}")
        if (tree_digest(built["app"]) != built["appSha256"]
                or tree_digest(built["runner"]) != built["testArtifactSha256"]
                or digest(built["manifest"]) != built["xctestrunSha256"]):
            raise AdapterError("built app, UI runner, or base xctestrun changed during execution")
        installed_sha = validate_installed_artifacts(simulator, built, invocation / "installed")
        record["installedArtifactsSha256"] = installed_sha
        atomic_json(output / "adapter-receipt.json", receipt)
        summary = strict_json_from_command(["xcrun", "xcresulttool", "get", "test-results",
                                            "summary", "--path", result_bundle, "--compact"])
        tests = strict_json_from_command(["xcrun", "xcresulttool", "get", "test-results",
                                          "tests", "--path", result_bundle, "--compact"])
        counts = xcresult_counts(summary, tests, simulator, leaf_id)
        exported, rows = collect_attachments(result_bundle, leaf_id, invocation)
        verification = []
        for fixture_case, round_index, suffix in cycles:
            cycle = invocation / (f"response-{fixture_case}-round-{round_index}" if fixture_case in {"base-owned-sapling-ironwood", "base-external-sapling-ironwood"} else f"response-round-{round_index}")
            cycle.mkdir(mode=0o700)
            verification.append(verify_response_cycle(
                response_rows(rows, f"signing-round-{profile}" if profile in {"ordinary", "two-round"} else profile,
                              suffix, simulator), exported, cycle, fixture_case, round_index, verifier,
                fixture_contract["urTypes"]["roundResponse"]))
        actual_evidence, actual_evidence_sha = app_evidence(simulator, invocation, started)
        pairing_case = ("nfkd-hidden-owned-transparent-two-round"
                        if profile == "hidden-context" else "base-ordinary-ironwood")
        validate_app_evidence(
            actual_evidence, profile,
            [fixture_contract["requestCounts"][case_name, index] for case_name, index, _ in cycles],
            fixture_contract["accountExportSha256"][pairing_case],
        )
        completion_receipt = {"selector": selector, "xcresultSha256": tree_digest(result_bundle),
                              "appEvidenceSha256": actual_evidence_sha,
                              "nativeFinalHome": actual_evidence["signingRound"]["finalHome"],
                              "installedArtifactsSha256": installed_sha,
                              "source": completion_source_evidence(leaf_id)}
        completion_path = invocation / "completion-evidence.json"
        completion_path.write_bytes(canonical(completion_receipt))
        verifier_receipt = invocation / "original-pczt-receipt.json"
        verifier_receipt.write_bytes(canonical({"verifierSha256": verifier_sha, "cycles": verification}))
        result = normalized_result(
            args.case_id, invocation_id, selector, before, built["appSha256"],
            built["testArtifactSha256"], counts, case["completion"], digest(completion_path),
            verifier_sha, digest(verifier_receipt), actual_evidence["signingRound"]["finalHome"], installed_sha)
        result_path = invocation / "result.json"
        atomic_json(result_path, result)
        record.update({"resultPath": str(result_path), "resultSha256": digest(result_path)})
        atomic_json(output / "adapter-receipt.json", receipt)
    verify_resource_manifest_unchanged(args.resource_manifest, resource_sha)
    atomic_json(output / "adapter-receipt.json", receipt)
    return receipt


def strict_json_from_command(arguments) -> dict:
    result = execute(arguments, timeout=60)
    if result.returncode:
        raise AdapterError(f"{Path(str(arguments[0])).name} exited {result.returncode}")
    try:
        value = json.loads(result.stdout)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AdapterError("external tool emitted invalid JSON") from error
    if not isinstance(value, dict):
        raise AdapterError("external tool JSON is not an object")
    return value


def parse_args(argv=None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case-id", choices=tuple(CASES), required=True)
    parser.add_argument("--destination", required=True)
    parser.add_argument("--resource-manifest", type=Path, required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--derived-data", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    phase = parser.add_mutually_exclusive_group()
    phase.add_argument("--build-only", action="store_true")
    phase.add_argument("--prebuilt", type=Path)
    return parser.parse_args(argv)


def main() -> int:
    try:
        args = parse_args()
        if args.build_only:
            receipt = run_case(args)
        else:
            lock = runpy.run_path(str(ROOT / "scripts/device_lock.py"))["adapter_lock"]
            with lock("ios", args.destination.removeprefix("platform=iOS Simulator,id="), "signing-ios"):
                receipt = run_case(args)
        return 0
    except (AdapterError, CAPTURE_PREFLIGHT["PreflightError"], KeyError, OSError, ValueError, plistlib.InvalidFileException,
            subprocess.SubprocessError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
