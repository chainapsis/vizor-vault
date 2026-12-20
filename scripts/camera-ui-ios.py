#!/usr/bin/env python3
"""Run every S8c production IOSQrCameraHost device case on one iOS Simulator."""
from __future__ import annotations

import argparse
import runpy
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
LOCKS = runpy.run_path(str(ROOT / "scripts/device_lock.py"))
LOCK_DIR = LOCKS["DEFAULT_LOCK_DIR"]
LOCK_TIMEOUT_SECONDS = 30 * 60
PACKAGE = "com.keplr.vizor.vault"
TEST_CLASS = "RunnerTests/CameraHostDeviceTests"
CASES = (
    ("first_frame_during_pause_published_after_resume", "testCameraFirstFrameDuringPausePublishedAfterResume"),
    ("ingress_opens_only_at_active", "testCameraRebindThenIngressOpensAtActive"),
    ("failed_close_without_recursion", "testCameraFailedCloseWithoutRecursion"),
    ("multipart_request_scan_ready", "testCameraFullRequestFlow"),
    ("unified_address_start_to_result", "testCameraUnifiedAddressStartToResult"),
    ("direct_address_check", "testCameraDirectAddressCheck"),
    ("direct_signing_scan_hidden_ack", "testCameraDirectSigningScanHiddenAck"),
    ("non_ascii_then_good_scan", "testCameraNonAsciiThenGoodScan"),
    ("unicode_fold_then_good_scan", "testCameraUnicodeFoldThenGoodScan"),
    ("second_scan_same_process", "testCameraSecondScanSameProcess"),
)


class AdapterError(RuntimeError):
    pass


def git_head() -> str:
    try:
        head = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
            capture_output=True, text=True, timeout=15, check=True,
        ).stdout.strip()
        return head[:9] if head else "unknown"
    except Exception:
        return "unknown"


def build_command(destination: str, derived: Path) -> list[str]:
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "Runner",
        "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", destination,
        "-derivedDataPath", str(derived), "-jobs", "4",
        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-",
        "-parallel-testing-enabled", "NO", "build-for-testing",
    ]


def run_build(destination: str, derived: Path, output: Path) -> Path:
    if derived.exists() and any(derived.iterdir()):
        raise AdapterError(f"DerivedData path is not empty: {derived}")
    derived.mkdir(parents=True, exist_ok=True)
    log = output / "build.log"
    with log.open("xb") as stream:
        result = subprocess.run(
            build_command(destination, derived), cwd=ROOT, stdout=stream,
            stderr=subprocess.STDOUT, timeout=3600,
        )
    if result.returncode:
        raise AdapterError(f"iOS camera UI build exited {result.returncode} (log {log})")
    manifests = sorted((derived / "Build/Products").glob("Runner_*.xctestrun"))
    if len(manifests) != 1:
        raise AdapterError("iOS build did not produce exactly one Runner_*.xctestrun")
    return manifests[0]


def parse_summary(case_dir: Path, result_bundle: Path, methods) -> tuple[bool, str]:
    if not result_bundle.is_dir():
        return False, "missing xcresult bundle"
    result = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "summary",
         "--path", str(result_bundle), "--compact"],
        cwd=ROOT, capture_output=True, text=True, timeout=60,
    )
    if result.returncode:
        return False, "xcresult summary failed"
    try:
        summary = json.loads(result.stdout)
    except json.JSONDecodeError:
        return False, "invalid xcresult summary"
    passed = (summary.get("result") == "Passed"
              and summary.get("totalTestCount") == len(methods)
              and summary.get("passedTests") == len(methods)
              and summary.get("failedTests") == 0
              and summary.get("skippedTests") == 0
              and summary.get("expectedFailures") == 0)
    if not passed:
        return False, f"unexpected test counts: {json.dumps(summary, sort_keys=True)[:240]}"
    tree = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "tests",
        "--path", str(result_bundle), "--compact"], timeout=60))
    pending = list(tree["testNodes"])
    observed = []
    while pending:
        node = pending.pop()
        if node.get("nodeType") == "Test Case":
            if node.get("result") != "Passed":
                return False, "camera method did not pass"
            observed.append(node.get("nodeIdentifier"))
        pending.extend(node.get("children", []))
    if sorted(observed) != sorted(f"CameraHostDeviceTests/{name}()" for name in methods):
        return False, "camera method inventory differs"
    return True, ""


def run_case(manifest: Path, destination: str, case: str, method: str, output: Path) -> tuple[bool, str]:
    case_dir = output / case
    case_dir.mkdir()
    result_bundle = case_dir / "result.xcresult"
    methods = [method] if isinstance(method, str) else method
    command_line = [
        "xcodebuild", "test-without-building", "-xctestrun", str(manifest),
        "-destination", destination, "-parallel-testing-enabled", "NO",
        *(f"-only-testing:{TEST_CLASS}/{item}" for item in methods), "-collect-test-diagnostics", "never",
        "-resultBundlePath", str(result_bundle),
    ]
    env = dict(os.environ)
    env["TEST_RUNNER_VIZOR_CAMERA_UI_CASE"] = case
    log = case_dir / "test.log"
    timed_out = False
    returncode = -1
    try:
        with log.open("wb") as stream:
            process = subprocess.run(
                command_line, cwd=ROOT, env=env, stdout=stream,
                stderr=subprocess.STDOUT, timeout=300,
            )
            returncode = process.returncode
    except subprocess.TimeoutExpired:
        timed_out = True
    if timed_out:
        reason = "timed out"
        ok = False
    elif returncode != 0:
        ok, reason = False, f"xcodebuild exited {returncode}"
    else:
        ok, reason = parse_summary(case_dir, result_bundle, methods)
    (case_dir / "result.txt").write_text(
        f"{'PASS' if ok else 'FAIL'} {case}{(': ' + reason) if reason else ''}\n"
    )
    return ok, reason


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", required=True,
                        help="xcodebuild simulator destination, for example platform=iOS Simulator,id=UUID")
    parser.add_argument("--derived-data", type=Path, help="optional DerivedData directory")
    parser.add_argument("--prebuilt", type=Path, help="existing Runner_*.xctestrun; skips the build")
    parser.add_argument("--output", type=Path, help="optional output directory (created if missing)")
    parser.add_argument("--isolated-per-case", action="store_true")
    args = parser.parse_args()
    if not re.fullmatch(r"platform=iOS Simulator,id=[0-9A-Fa-f-]{36}", args.destination):
        parser.error("explicit simulator destination required")

    lock = None
    lines: list[tuple[str, str]] = []
    try:
        output = (args.output or Path(tempfile.mkdtemp(prefix="vault-camera-ios-"))).absolute()
        output.mkdir(parents=True, exist_ok=True)
        if args.prebuilt:
            manifest = args.prebuilt.absolute()
            if not manifest.is_file() or manifest.suffix != ".xctestrun":
                raise AdapterError(f"invalid prebuilt xctestrun: {manifest}")
        else:
            derived = (args.derived_data or (output / "DerivedData")).absolute()
            manifest = run_build(args.destination, derived, output)
        # The lock covers simulator use only; the build above runs before it.
        lock = LOCKS["DeviceLock"]("ios", args.destination.removeprefix("platform=iOS Simulator,id="), sha9=git_head(),
                                   name="camera-ui-ios", lock_dir=LOCK_DIR, timeout_s=LOCK_TIMEOUT_SECONDS)
        try:
            lock.acquire()
        except LOCKS["DeviceLockTimeout"]:
            print("camera-ui-ios: UI device lock wait timed out", file=sys.stderr)
            for case, _ in CASES:
                print(f"NOT_RUN {case}")
            return 1
        isolated = "failed_close_without_recursion"
        groups = [[row] for row in CASES] if args.isolated_per_case else [
            [row for row in CASES if row[0] != isolated], [row for row in CASES if row[0] == isolated]]
        for group in groups:
            case, method = group[0] if len(group) == 1 else ("clean", [row[1] for row in group])
            ok, reason = run_case(manifest, args.destination, case, method, output)
            lines.extend((name, "PASS" if ok else "FAIL") for name, _ in group)
            if reason:
                print(f"  {case}: {reason}", file=sys.stderr)
        for case, state in lines:
            print(f"{state} {case}")
        return 0 if len(lines) == len(CASES) and all(state == "PASS" for _, state in lines) else 1
    except (LOCKS["DeviceLockError"], AdapterError, OSError, subprocess.SubprocessError, ValueError) as error:
        print(f"camera-ui-ios preflight failed: {error}", file=sys.stderr)
        done = {case for case, _ in lines}
        for case, state in lines:
            print(f"{state} {case}")
        for case, _ in CASES:
            if case not in done:
                print(f"NOT_RUN {case}")
        return 1
    finally:
        if lock is not None:
            lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
