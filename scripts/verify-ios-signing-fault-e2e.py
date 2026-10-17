#!/usr/bin/env python3
"""Build, run, and strictly verify the excluded iOS signing-fault lane."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.chainapsis.seal.e2e"
TESTNET_DEFINE = base64.b64encode(b"SEAL_SIGNER_NETWORK=testnet").decode()
FROZEN_MANIFEST_SHA256 = "b5aeb9c19dea810ce6625380d51f04fb9d6af62ff97608464473c8220eb80629"
VALID_FRAMES_SHA256 = "0a5d8c85701879714ac77c122c5fff048827a8e896c50d8f800e853dbf4f0be8"
VALID_PAYLOAD_SHA256 = "644f880578e405c6299207236939a4987a2c8642ab8ebe3869ce1572dcef20c3"
CAMERA_SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSigningFaultCameraPermissionDenied"
BATCH_SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSigningFaultBatch"
CASE_ORDER = (
    "camera_permission_denied", "review_auth_denied", "sign_auth_denied",
    "background_held_sign_completion", "expired_held_sign_completion",
    "custody_missing_at_sign", "custody_corrupt_at_sign",
    "response_render_rejected", "consumed_lease_replay",
)
COUNTERS = (
    "reviewKeyLoadAttempts", "signKeyLoadAttempts", "reviewSeedReadsSucceeded",
    "signSeedReadsSucceeded", "reviewNativeCalls", "reviewNativeSuccesses",
    "signNativeCalls", "signNativeSuccesses", "finishResponsesHeld",
    "finishResponsesReleased", "finishResponsesDiscardedLate",
    "renderFaultsInjected", "oldCompletionDispatched",
)
EXPECTED_COUNTERS = {
    "camera_permission_denied": (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    "review_auth_denied": (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    "sign_auth_denied": (1, 1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "background_held_sign_completion": (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1),
    "expired_held_sign_completion": (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0),
    "custody_missing_at_sign": (1, 0, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "custody_corrupt_at_sign": (1, 1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "response_render_rejected": (1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 0),
    "consumed_lease_replay": (1, 1, 1, 1, 1, 1, 2, 1, 0, 0, 0, 0, 0),
}
TERMINALS = {
    "camera_permission_denied": "camera_permission_denied",
    "review_auth_denied": "review_auth_denied",
    "sign_auth_denied": "sign_auth_denied",
    "background_held_sign_completion": "background_revoked",
    "expired_held_sign_completion": "expired",
    "custody_missing_at_sign": "custody_missing",
    "custody_corrupt_at_sign": "custody_corrupt",
    "response_render_rejected": "response_render_rejected",
    "consumed_lease_replay": "response_acknowledged",
}
EXPECTED_UI = {
    "camera_permission_denied": ["Camera permission is required. Allow it in settings and retry."],
    "review_auth_denied": ["Authentication was cancelled. Start a new scan when you are ready."],
    "sign_auth_denied": ["Review send", "Signing stopped. Scan a new request when you are ready."],
    "background_held_sign_completion": ["Review send"],
    "expired_held_sign_completion": ["Review send", "Request expired. Scan it again to start a new review."],
    "custody_missing_at_sign": ["Review send", "Could not open your wallet on this phone. Review recovery steps before trying again."],
    "custody_corrupt_at_sign": ["Review send", "Could not open your wallet on this phone. Review recovery steps before trying again."],
    "response_render_rejected": ["Review send", "Signed response unavailable. Check Vizor before signing again."],
    "consumed_lease_replay": ["Review send", "Show to Vizor"],
}
EXPECTED_AUTH_SOURCES = {
    "camera_permission_denied": [], "review_auth_denied": ["deny"],
    "sign_auth_denied": ["allow", "deny"],
    "background_held_sign_completion": ["allow", "allow"],
    "expired_held_sign_completion": ["allow", "allow"],
    "custody_missing_at_sign": ["allow"],
    "custody_corrupt_at_sign": ["allow", "allow"],
    "response_render_rejected": ["allow", "allow"],
    "consumed_lease_replay": ["allow", "allow"],
}
REQUIRED_EVENTS = {
    "camera_permission_denied": ["cameraPermissionDenied"],
    "review_auth_denied": ["reviewStage", "reviewKeyLoadAttempt", "reviewAuthenticationDenied"],
    "sign_auth_denied": ["reviewNativeSuccess", "signStage", "signKeyLoadAttempt", "signAuthenticationDenied"],
    "background_held_sign_completion": ["signNativeSuccess", "finishResponseHeld", "backgroundRetirementObserved", "finishResponseReleased", "oldSigningCompletionDispatched", "finishResponseDiscardedLate", "oldCompletionIgnoredByReplacement"],
    "expired_held_sign_completion": ["signNativeSuccess", "finishResponseHeld", "finishResponseReleased", "finishResponseDiscardedLate", "expiredResponseRejected"],
    "custody_missing_at_sign": ["reviewNativeSuccess", "custodyKeyMarkerDeleted", "missingCustodyRejected"],
    "custody_corrupt_at_sign": ["reviewNativeSuccess", "custodyCiphertextCorrupted", "corruptCustodyRejected"],
    "response_render_rejected": ["signNativeSuccess", "responseConversionFaultInjected", "responseConversionRejected"],
    "consumed_lease_replay": ["signNativeSuccess", "signNativeFailure", "consumedLeaseReplayed", "firstResponseDisplayedAndClosed"],
}
CASE_KEYS = {
    "id", "terminal", "actualEventSequence", "exactUiStrings", "permissionDialog",
    "ownerPhaseWhileHeld", "replacementAvailableWhileHeld", "oldCompletionAffectedReplacement",
    "configuredDeadlineMs", "releasedAfterDeadline", *COUNTERS, "replayStatus",
    "replayResponseBytes", "heldPhase", "heldNativeRemainingMs", "heldElapsedMs",
    "requestOwnersAfter", "cameraOwnersAfter", "nativeVaultBusyAfter", "ownerPhase",
    "responseRetained", "frameRetained", "cleanupFault", "authenticationEvents",
}
ALLOWED_CHANGES = {
    "app/ios/AppE2E/IOSSigningFaultE2E.swift", "app/ios/AppE2E/IOSAppE2E.swift",
    "app/ios/RunnerAppUITests/AppFlowUITests.swift", "app/ios/Runner.xcodeproj/project.pbxproj",
    "scripts/verify-ios-signing-fault-e2e.py", "scripts/test-verify-ios-signing-fault-e2e.py",
}
FORBIDDEN_KEYS = {"payload", "request", "response", "frames", "qr", "seed", "mnemonic", "protected"}


def run(command, *, timeout=1800, check=True):
    result = subprocess.run([str(x) for x in command], cwd=ROOT, text=True,
                            capture_output=True, timeout=timeout)
    if check and result.returncode:
        raise RuntimeError(f"Command failed ({result.returncode}): {Path(str(command[0])).name}\n{result.stderr[-2000:]}")
    return result


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_hex64(value) -> bool:
    return isinstance(value, str) and len(value) == 64 and set(value) <= set("0123456789abcdef")


def regular_bytes(path, maximum=256 * 1024, *, allow_empty=False):
    path = Path(path); before = path.lstat()
    if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
            or before.st_size > maximum or (not allow_empty and before.st_size == 0)):
        raise RuntimeError(f"Unsafe evidence file: {path}")
    data = path.read_bytes(); after = path.lstat()
    if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"Evidence changed while reading: {path}")
    return data


def strict_subsequence(events, required):
    cursor = iter(events)
    if not all(any(item == expected for item in cursor) for expected in required):
        raise RuntimeError("Required native event order is absent")


def reject_sensitive(value):
    if isinstance(value, dict):
        for key, nested in value.items():
            if key.lower() in FORBIDDEN_KEYS:
                raise RuntimeError("Evidence contains transport or protected material")
            reject_sensitive(nested)
    elif isinstance(value, list):
        for nested in value: reject_sensitive(nested)
    elif isinstance(value, str) and ("ur:bytes/" in value.lower() or len(value) > 512):
        raise RuntimeError("Evidence contains an unsafe long string")


def verify_case_evidence(document, case, run_id=None):
    if set(document) != {"schema", "syntheticCustodyOnly", "osInvalidationCoverage", "runId", "nonce", "case"}:
        raise RuntimeError("Invalid signing-fault envelope keys")
    if (document["schema"] != "seal.ios-signing-faults.v1"
            or document["syntheticCustodyOnly"] is not True
            or document["osInvalidationCoverage"] != "unavailable"
            or not is_hex64(document["runId"]) or not is_hex64(document["nonce"])
            or (run_id is not None and document["runId"] != run_id)):
        raise RuntimeError("Invalid signing-fault envelope identity")
    item = document["case"]
    if not isinstance(item, dict) or set(item) != CASE_KEYS or item["id"] != case:
        raise RuntimeError("Invalid signing-fault case schema")
    reject_sensitive(item)
    if item["terminal"] != TERMINALS[case]:
        raise RuntimeError(f"Wrong terminal for {case}")
    if (item["exactUiStrings"] != EXPECTED_UI[case]
            or item["permissionDialog"] is not (case == "camera_permission_denied")):
        raise RuntimeError(f"Wrong UI evidence for {case}")
    for key, expected in zip(COUNTERS, EXPECTED_COUNTERS[case]):
        if type(item[key]) is not int or item[key] != expected:
            raise RuntimeError(f"Wrong {key} for {case}")
    events = item["actualEventSequence"]
    if not isinstance(events, list) or not all(isinstance(x, str) and len(x) <= 80 for x in events):
        raise RuntimeError("Invalid event sequence")
    strict_subsequence(events, REQUIRED_EVENTS[case])
    auth = item["authenticationEvents"]
    sources = EXPECTED_AUTH_SOURCES[case]
    if len(auth) != 2 * len(sources):
        raise RuntimeError("Wrong authentication event count")
    for index, source in enumerate(sources, 1):
        if auth[2 * index - 2] != {"sequence": index, "event": "presented"}:
            raise RuntimeError("Authentication presentation order changed")
        resolved = auth[2 * index - 1]
        if resolved != {"sequence": index, "event": "resolved", "source": source}:
            raise RuntimeError("Authentication resolution order changed")
    for key, expected in {
        "requestOwnersAfter": 0, "cameraOwnersAfter": 0, "nativeVaultBusyAfter": False,
        "ownerPhase": "none", "responseRetained": False, "frameRetained": False,
        "cleanupFault": False,
    }.items():
        if item[key] != expected: raise RuntimeError(f"Owner did not drain: {key}")
    if case == "expired_held_sign_completion":
        if (item["configuredDeadlineMs"] != 120000 or item["releasedAfterDeadline"] is not True
                or type(item["heldElapsedMs"]) is not int or item["heldElapsedMs"] < 120250):
            raise RuntimeError("Deadline hold did not cross the real 120.25 second boundary")
    if case == "background_held_sign_completion":
        if item["oldCompletionAffectedReplacement"] is not False or item["heldPhase"] != 8:
            raise RuntimeError("Background late completion isolation is absent")
    if case == "consumed_lease_replay" and (item["replayStatus"] != 6 or item["replayResponseBytes"] != 0):
        raise RuntimeError("Consumed lease did not reject the exact replay")
    if case == "response_render_rejected" and item["renderFaultsInjected"] != 1:
        raise RuntimeError("Render rejection was not injected exactly once")
    return item


def claim_output(value):
    artifacts = (ROOT / "artifacts").resolve()
    artifacts.mkdir(exist_ok=True)
    output = Path(value)
    output = (output if output.is_absolute() else ROOT / output).resolve()
    if output.parent != artifacts or output.exists() or output.is_symlink():
        raise RuntimeError("Output must be a fresh direct child of ROOT/artifacts")
    output.mkdir(mode=0o700)
    return output


def git(*args):
    return run(["git", *args], timeout=60).stdout.strip()


def verify_source(revision, tree):
    if not is_hex64(revision) and len(revision) != 40: raise RuntimeError("Invalid source revision")
    if not is_hex64(tree) and len(tree) != 40: raise RuntimeError("Invalid source tree")
    if git("rev-parse", "HEAD") != revision or git("rev-parse", "HEAD^{tree}") != tree:
        raise RuntimeError("Source revision/tree differs from explicit input")
    if git("status", "--porcelain=v1"):
        raise RuntimeError("Signing-fault verification requires the exact clean source revision/tree")


def build_command(simulator, build, fixture_root):
    return ["xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
            "-configuration", "Debug", "-sdk", "iphonesimulator",
            "-destination", f"platform=iOS Simulator,id={simulator}", "-derivedDataPath", str(build),
            "CODE_SIGNING_ALLOWED=NO", "SEAL_APP_TEST_CONDITIONS=SEAL_APP_E2E",
            f"SEAL_APP_BUNDLE_IDENTIFIER={PACKAGE}", f"DART_DEFINES={TESTNET_DEFINE}",
            f"SEAL_IOS_INTAKE_FAULT_FIXTURE_ROOT={fixture_root}", "-parallel-testing-enabled", "NO"]


def test_command(base, selector, result):
    return [*base, "-resultBundlePath", result, "-only-testing:" + selector, "test"]


def verify_xcresult(path, expected_identifier):
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                              "--path", path, "--compact"], timeout=60).stdout)
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests",
                            "--path", path, "--compact"], timeout=60).stdout)
    if (summary.get("result") != "Passed" or summary.get("totalTestCount") != 1
            or summary.get("passedTests") != 1 or summary.get("failedTests") != 0
            or summary.get("skippedTests") != 0 or summary.get("expectedFailures") != 0):
        raise RuntimeError("Focused selector did not pass exactly once")
    identifiers = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                identifiers.append((node.get("nodeIdentifier", "").removesuffix("()"), node.get("result")))
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    expected = expected_identifier.removeprefix("RunnerAppUITests/")
    if identifiers != [(expected, "Passed")]:
        raise RuntimeError("xcresult contains an extra, missing, skipped, or retried test")


def app_container(simulator, kind):
    result = run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, kind], check=False, timeout=30)
    return Path(result.stdout.strip()) if result.returncode == 0 and result.stdout.strip() else None


def tree_identity(root):
    root = Path(root)
    records = []
    for path in sorted(root.rglob("*")):
        relative = str(path.relative_to(root))
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode): records.append((relative, "link", os.readlink(path)))
        elif stat.S_ISREG(info.st_mode): records.append((relative, "file", info.st_mode & 0o7777,
                                                         info.st_size, sha256(path.read_bytes())))
        elif stat.S_ISDIR(info.st_mode): records.append((relative, "dir", info.st_mode & 0o7777))
        else: raise RuntimeError(f"Unsupported preserved entry: {relative}")
    return sha256(json.dumps(records, separators=(",", ":")).encode())


def snapshot_install(simulator, temporary):
    app, data = app_container(simulator, "app"), app_container(simulator, "data")
    state = {"installed": app is not None, "camera": "unknown"}
    if app:
        shutil.copytree(app, temporary / "app", symlinks=True)
        shutil.copytree(data, temporary / "data", symlinks=True)
        state["appIdentity"] = tree_identity(temporary / "app")
        state["dataIdentity"] = tree_identity(temporary / "data")
    query = run(["xcrun", "simctl", "spawn", simulator, "sqlite3",
                 "Library/TCC/TCC.db", f"select auth_value from access where service='kTCCServiceCamera' and client='{PACKAGE}';"], check=False)
    state["camera"] = query.stdout.strip() or "absent"
    return state


def restore_install(simulator, temporary, state):
    run(["xcrun", "simctl", "terminate", simulator, PACKAGE], check=False, timeout=30)
    run(["xcrun", "simctl", "uninstall", simulator, PACKAGE], check=False, timeout=30)
    if state["installed"]:
        run(["xcrun", "simctl", "install", simulator, temporary / "app"])
        destination = app_container(simulator, "data")
        if destination is None: raise RuntimeError("Could not restore prior app data container")
        for child in destination.iterdir():
            if child.is_dir() and not child.is_symlink(): shutil.rmtree(child)
            else: child.unlink()
        for child in (temporary / "data").iterdir():
            target = destination / child.name
            if child.is_dir() and not child.is_symlink(): shutil.copytree(child, target, symlinks=True)
            else: shutil.copy2(child, target, follow_symlinks=False)
        restored_app = app_container(simulator, "app")
        if (restored_app is None or tree_identity(restored_app) != state["appIdentity"]
                or tree_identity(destination) != state["dataIdentity"]):
            raise RuntimeError("Prior isolated app/data bytes were not restored exactly")
    elif app_container(simulator, "app") is not None:
        raise RuntimeError("Prior absent installation was not restored")
    action = {"absent": "reset", "0": "deny", "2": "grant"}.get(state["camera"])
    if action:
        run(["xcrun", "simctl", "privacy", simulator, action, "camera", PACKAGE], check=False)
        observed = run(["xcrun", "simctl", "spawn", simulator, "sqlite3", "Library/TCC/TCC.db",
                        f"select auth_value from access where service='kTCCServiceCamera' and client='{PACKAGE}';"],
                       check=False).stdout.strip() or "absent"
        if observed != state["camera"]:
            raise RuntimeError("Prior camera authorization state was not restored")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--source-revision", required=True)
    parser.add_argument("--source-tree", required=True)
    parser.add_argument("--fixture-root", default=os.environ.get("SEAL_IOS_INTAKE_FAULT_FIXTURE_ROOT"))
    args = parser.parse_args()
    verify_source(args.source_revision, args.source_tree)
    output = claim_output(args.output)  # Must precede every build/Simulator effect.
    if not args.fixture_root: raise RuntimeError("Pass the existing frozen-v2 fixture root explicitly")
    fixture_root = Path(args.fixture_root).resolve()
    manifest = regular_bytes(fixture_root / "manifest.json")
    manifest_object = json.loads(manifest)
    if manifest_object.get("schema") != "vizor.app-fault-fixtures.v2" or manifest_object.get("synthetic") is not True:
        raise RuntimeError("Fixture root is not the existing frozen-v2 public package")
    frames = regular_bytes(fixture_root / "signer/valid-current-request/frames.json")
    payload = regular_bytes(fixture_root / "signer/valid-current-request/payload.cbor")
    if (sha256(manifest) != FROZEN_MANIFEST_SHA256 or sha256(frames) != VALID_FRAMES_SHA256
            or sha256(payload) != VALID_PAYLOAD_SHA256):
        raise RuntimeError("Frozen valid-current-request bytes changed")
    run_id = hashlib.sha256(f"{args.source_revision}:{time.monotonic_ns()}".encode()).hexdigest()
    nonce = os.urandom(32).hex()
    build = output / "build"
    base = build_command(args.simulator, build, fixture_root)
    with tempfile.TemporaryDirectory(prefix="seal-ios-signing-preserve-") as temp_name:
        temp = Path(temp_name); state = snapshot_install(args.simulator, temp)
        failed = None
        try:
            run([*base, "build-for-testing"])
            environment = os.environ.copy()
            environment.update(SEAL_IOS_SIGNING_FAULT_RUN_ID=run_id,
                               SEAL_IOS_SIGNING_FAULT_NONCE=nonce)
            # subprocess calls inherit through an explicit wrapper to avoid mutating the parent.
            run(["xcrun", "simctl", "privacy", args.simulator, "reset", "camera", PACKAGE])
            for selector, name, timeout in ((CAMERA_SELECTOR, "camera", 900), (BATCH_SELECTOR, "batch", 1800)):
                command = test_command(base, selector, output / f"{name}.xcresult")
                result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True,
                                        timeout=timeout, env=environment)
                (output / f"{name}.log").write_text(result.stdout + result.stderr)
                if result.returncode: raise RuntimeError(f"Focused selector failed: {selector}")
                verify_xcresult(output / f"{name}.xcresult", selector)
                if selector == CAMERA_SELECTOR:
                    prior = {"absent": "reset", "0": "deny", "2": "grant"}.get(state["camera"])
                    if prior: run(["xcrun", "simctl", "privacy", args.simulator, prior, "camera", PACKAGE], check=False)
            data = app_container(args.simulator, "data")
            if data is None: raise RuntimeError("Missing signing-fault app data container")
            cases = []
            for case in CASE_ORDER:
                source = data / "Documents" / f"seal-ios-signing-fault-{case}.json"
                document = json.loads(regular_bytes(source))
                cases.append(verify_case_evidence(document, case, run_id))
                shutil.copy2(source, output / f"{case}.json")
            report = {"schema": "seal.ios-signing-fault-e2e.report.v1", "sourceRevision": args.source_revision,
                      "sourceTree": args.source_tree, "fixtureManifestSha256": sha256(manifest),
                      "simulator": args.simulator, "selectors": [CAMERA_SELECTOR, BATCH_SELECTOR],
                      "syntheticCustodyOnly": True, "osInvalidationCoverage": "unavailable", "cases": cases}
            (output / "report.json.tmp").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
        except Exception as error:
            failed = error
            (output / "failure.json").write_text(json.dumps({"schema": "seal.ios-signing-fault-failure.v1",
                "error": f"{type(error).__name__}: {error}"}, indent=2) + "\n")
        finally:
            restore_install(args.simulator, temp, state)
        if failed: raise failed
    verify_source(args.source_revision, args.source_tree)
    if (sha256(regular_bytes(fixture_root / "manifest.json")) != FROZEN_MANIFEST_SHA256
            or sha256(regular_bytes(fixture_root / "signer/valid-current-request/frames.json")) != VALID_FRAMES_SHA256
            or sha256(regular_bytes(fixture_root / "signer/valid-current-request/payload.cbor")) != VALID_PAYLOAD_SHA256):
        raise RuntimeError("Frozen input changed during verification")
    os.replace(output / "report.json.tmp", output / "report.json")
    print(output / "report.json")


if __name__ == "__main__":
    main()
