#!/usr/bin/env python3
"""Run every S8c production QrCameraView device case on one Android target."""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
LOCK_PATH = Path("/private/tmp/vault-ui-test.lock")
LOCK_TIMEOUT_SECONDS = 30 * 60
PACKAGE = "com.keplr.vizor.vault.e2e"
TEST_PACKAGE = PACKAGE + ".test"
INSTRUMENTATION = TEST_PACKAGE + "/com.keplr.vizor.vault.RecoveryInstrumentation"
CASES = (
    "unified_address_start_to_result",
    "direct_address_check",
    "direct_signing_scan_hidden_ack",
    "multipart_request_scan_ready",
    "ingress_opens_only_at_active",
    "non_ascii_then_good_scan",
    "failed_close_covered_fault",
    "second_scan_same_process",
    "resume_refused_start",
)
APK_APP = ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk"
APK_TEST = ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"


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


def acquire_lock(name: str, timeout: float) -> bool:
    """Create the UI device lock exclusively; never modify another owner's file."""
    LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + max(0.0, timeout)
    line = f"pid {os.getpid()} {git_head()} {name} {time.strftime('%H:%M:%S')}\n".encode()
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_CLOEXEC", 0)
    while True:
        try:
            fd = os.open(str(LOCK_PATH), flags, 0o644)
        except FileExistsError:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            time.sleep(min(2.0, max(0.05, remaining)))
            continue
        try:
            os.write(fd, line)
        finally:
            os.close(fd)
        return True


def release_lock() -> None:
    """Delete only the lock file whose pid line belongs to this process."""
    try:
        raw = LOCK_PATH.read_bytes()
    except FileNotFoundError:
        return
    except OSError:
        return
    fields = raw.decode("utf-8", errors="replace").split()
    if len(fields) >= 2 and fields[0] == "pid" and fields[1] == str(os.getpid()):
        try:
            LOCK_PATH.unlink()
        except FileNotFoundError:
            pass
        except OSError:
            pass


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def find_adb() -> Path:
    candidates: list[Path] = []
    for variable in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        if os.environ.get(variable):
            candidates.append(Path(os.environ[variable]) / "platform-tools/adb")
    local = Path.home() / "Library/Android/sdk/platform-tools/adb"
    candidates.append(local)
    on_path = shutil.which("adb")
    if on_path:
        candidates.append(Path(on_path))
    for candidate in candidates:
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate
    raise AdapterError("adb was not found (set ANDROID_HOME or PATH)")


def run_build(output: Path) -> None:
    wrapper = ROOT / "app/android/gradlew"
    if not wrapper.is_file():
        raise AdapterError("Gradle wrapper is missing")
    command_line = [
        str(wrapper), "--console=plain", "--no-daemon", "--max-workers=4",
        "-PvaultNativeE2e=true", ":app:assembleE2e", ":app:assembleE2eAndroidTest",
    ]
    log = output / "build.log"
    with log.open("xb") as stream:
        result = subprocess.run(
            command_line, cwd=ROOT / "app/android", stdout=stream,
            stderr=subprocess.STDOUT, timeout=3600,
        )
    if result.returncode:
        raise AdapterError(f"Android camera UI build exited {result.returncode} (log {log})")


def run_adb(adb: Path, serial: str, arguments: list[str], *, timeout: int = 120,
            check: bool = True) -> subprocess.CompletedProcess:
    result = subprocess.run(
        [str(adb), "-s", serial, *arguments], cwd=ROOT,
        capture_output=True, text=True, timeout=timeout,
    )
    if check and result.returncode:
        detail = (result.stderr or result.stdout or "").strip()[:300]
        raise AdapterError(f"adb {' '.join(arguments[:3])} exited {result.returncode}: {detail}")
    return result


def require_device(adb: Path, serial: str) -> None:
    state = run_adb(adb, serial, ["get-state"], timeout=30).stdout.strip()
    if state != "device":
        raise AdapterError(f"Android target {serial} is not ready (state {state})")
    boot = run_adb(adb, serial, ["shell", "getprop", "sys.boot_completed"], timeout=30).stdout.strip()
    if boot != "1":
        raise AdapterError(f"Android target {serial} has not finished booting")


def install(adb: Path, serial: str, app: Path, test: Path, output: Path) -> None:
    for package in (TEST_PACKAGE, PACKAGE):
        run_adb(adb, serial, ["uninstall", package], timeout=180, check=False)
    for apk, name in ((app, "app-e2e.apk"), (test, "app-e2e-androidTest.apk")):
        result = run_adb(adb, serial, ["install", "-r", str(apk)], timeout=300, check=False)
        if result.returncode or "Success" not in result.stdout:
            detail = (result.stdout + result.stderr).strip()[:300]
            raise AdapterError(f"install {name} failed: {detail}")
        (output / name).write_bytes(apk.read_bytes())
        if digest(output / name) != digest(apk):
            raise AdapterError(f"installed copy differs for {name}")


def parse_result(case: str, raw: str, returncode: int, timed_out: bool) -> tuple[bool, str]:
    if timed_out:
        return False, "timed out"
    if returncode != 0:
        return False, f"am instrument exited {returncode}"
    if "INSTRUMENTATION_FAILED" in raw:
        return False, "instrumentation failed"
    codes = re.findall(r"^INSTRUMENTATION_CODE:\s*(-?[0-9]+)\s*$", raw, re.MULTILINE)
    if codes != ["-1"]:
        return False, "instrumentation did not finish once"
    result_lines = raw.splitlines()
    if f"INSTRUMENTATION_RESULT: cameraViewCase={case}" not in result_lines:
        details = [line for line in result_lines if line.startswith("INSTRUMENTATION_RESULT: stream=")]
        return False, (details[0].removeprefix("INSTRUMENTATION_RESULT: stream=")[:240]
                       if details else "missing case result")
    if "INSTRUMENTATION_RESULT: cameraViewResult=pass" not in result_lines:
        return False, "case did not report pass"
    return True, ""


def run_case(adb: Path, serial: str, case: str, output: Path) -> tuple[bool, str]:
    case_dir = output / case
    case_dir.mkdir()
    # Every case gets a fresh app process and clean fixture data. Clearing the
    # isolated app removes its runtime grant, so grant only camera afterwards.
    try:
        run_adb(adb, serial, ["shell", "pm", "clear", PACKAGE], timeout=60)
        run_adb(adb, serial, ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"], timeout=60)
    except (AdapterError, subprocess.SubprocessError) as error:
        return False, str(error)
    command_line = [
        str(adb), "-s", serial, "shell", "am", "instrument", "-r", "-w",
        "-e", "lane", "camera-view", "-e", "cameraCase", case, INSTRUMENTATION,
    ]
    log = case_dir / "instrumentation.log"
    started = time.time()
    timed_out = False
    returncode = -1
    try:
        with log.open("wb") as stream:
            process = subprocess.run(
                command_line, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                timeout=240,
            )
            returncode = process.returncode
            stream.write(process.stdout)
    except subprocess.TimeoutExpired as error:
        timed_out = True
        with log.open("wb") as stream:
            stream.write((error.stdout or b"") + b"\nTIMEOUT\n")
    raw = log.read_text(errors="replace")
    ok, reason = parse_result(case, raw, returncode, timed_out)
    (case_dir / "result.txt").write_text(
        f"{'PASS' if ok else 'FAIL'} {case}{(': ' + reason) if reason else ''}\n"
    )
    return ok, reason


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="adb target serial, for example emulator-5554")
    parser.add_argument("--output", type=Path, help="optional output directory (created if missing)")
    parser.add_argument("--app-apk", type=Path, help="prebuilt E2E app APK; skips Gradle when both APKs are given")
    parser.add_argument("--test-apk", type=Path, help="prebuilt E2E test APK")
    args = parser.parse_args()

    lock_owned = False
    lines: list[tuple[str, str]] = []
    try:
        output = (args.output or Path(tempfile.mkdtemp(prefix="vault-camera-android-"))).absolute()
        output.mkdir(parents=True, exist_ok=True)
        app = args.app_apk or APK_APP
        test = args.test_apk or APK_TEST
        if not (args.app_apk and args.test_apk):
            run_build(output)
        if not app.is_file() or not test.is_file():
            raise AdapterError(f"missing E2E APKs: {app} / {test}")
        # The lock covers device use only; the build above runs before it.
        if not acquire_lock("camera-ui-android", LOCK_TIMEOUT_SECONDS):
            print("camera-ui-android: UI device lock wait timed out", file=sys.stderr)
            for case in CASES:
                print(f"NOT_RUN {case}")
            return 1
        lock_owned = True
        adb = find_adb()
        require_device(adb, args.serial)
        install(adb, args.serial, app, test, output)
        for case in CASES:
            ok, reason = run_case(adb, args.serial, case, output)
            lines.append((case, "PASS" if ok else "FAIL"))
            if reason:
                print(f"  {case}: {reason}", file=sys.stderr)
        for case, state in lines:
            print(f"{state} {case}")
        return 0 if len(lines) == len(CASES) and all(state == "PASS" for _, state in lines) else 1
    except (AdapterError, OSError, subprocess.SubprocessError, ValueError) as error:
        print(f"camera-ui-android preflight failed: {error}", file=sys.stderr)
        done = {case for case, _ in lines}
        for case, state in lines:
            print(f"{state} {case}")
        for case in CASES:
            if case not in done:
                print(f"NOT_RUN {case}")
        return 1
    finally:
        if lock_owned:
            release_lock()


if __name__ == "__main__":
    raise SystemExit(main())
