#!/usr/bin/env python3
"""Run the Android Vizor companion against the isolated iOS signer."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import secrets
import shlex
import shutil
import signal
import stat
import subprocess
import time

from cargo_native_cache import prepare_companion_cache

ROOT = Path(__file__).resolve().parents[1]
SIGNER_BUNDLE = "com.keplr.vizor.vault.e2e"
COMPANION_BUNDLE = "com.keplr.vizor"
TEST = "RunnerAppUITests/AppFlowUITests/testNativeRecoveryAccountSigningAndReceiveAddressOwnership"
FIXTURE_TEST = "wallet::sync::offline_app_fixture::export_public_wallet_and_serve_loopback_lightwalletd"
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
CLI_DIAGNOSTIC_LIMIT = 4096
SIGNER_TEST_EVIDENCE_LIMIT = 1536


def companion_build_command(defines: list[str]) -> list[str]:
    return [
        "fvm",
        "flutter",
        "build",
        "apk",
        "--debug",
        "--no-pub",
        "--target-platform=android-arm64",
        "--target=integration_test/offline_ordinary_send_test.dart",
        *["--dart-define=" + item for item in defines],
    ]


def owned_group_alive(pgid: int) -> bool:
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        # A just-terminated orphaned group can briefly be visible but no
        # longer signalable by this process. The initial group signal already
        # covered every member while the owned leader was alive.
        return False


def terminate_owned_process_group(
    child: subprocess.Popen, pgid: int, grace_seconds: float = 5
) -> dict:
    if pgid != child.pid:
        raise RuntimeError("Refusing to terminate a process group not created by this run")
    sent_term = False
    sent_kill = False
    if owned_group_alive(pgid):
        os.killpg(pgid, signal.SIGTERM)
        sent_term = True
    deadline = time.monotonic() + grace_seconds
    while owned_group_alive(pgid) and time.monotonic() < deadline:
        child.poll()
        time.sleep(0.05)
    if owned_group_alive(pgid):
        os.killpg(pgid, signal.SIGKILL)
        sent_kill = True
    try:
        child.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass
    return {
        "processGroup": pgid,
        "sentTerm": sent_term,
        "sentKill": sent_kill,
        "exitCode": child.returncode,
    }


def companion_package(namespace: str) -> str:
    if re.fullmatch(r"[a-f0-9]{16}", namespace) is None:
        raise RuntimeError("Namespace must be 16 lowercase hexadecimal characters")
    return f"{COMPANION_BUNDLE}.offline_pairing_test.n{namespace}"


def android_exchange_path(package: str, namespace: str) -> str:
    if package != companion_package(namespace):
        raise RuntimeError("Companion package differs from the owned namespace")
    return f"/data/user/0/{package}/files/offline-ordinary-e2e/{namespace}"


def validate_companion_ready(value: dict, namespace: str, package: str, emulator: str) -> str:
    exchange = android_exchange_path(package, namespace)
    if (
        value.get("schema") != "vizor.offline-ordinary-input-ready.v1"
        or value.get("syntheticOnly") is not True
        or value.get("namespace") != namespace
        or value.get("bundle") != package
        or value.get("simulator") != emulator
        or value.get("supportDirectory") != exchange
    ):
        raise RuntimeError("Companion ready marker escaped the owned Android lane")
    names = {
        "walletDbDestination": "wallet.db",
        "fixtureManifestDestination": "fixture-manifest.json",
        "fixtureReadyGate": "fixture-ready.json",
        "signerReadyGate": "signer-ready.json",
        "requestStagedGate": "request-staged.json",
        "responseFramesDestination": "response-frames.json",
    }
    if any(value.get(key) != f"{exchange}/{name}" for key, name in names.items()):
        raise RuntimeError("Companion handoff escaped its owned Android namespace")
    return exchange


def validate_receipt(value: dict, namespace: str, response_hash: str, fixture_url: str) -> None:
    if (
        value.get("schema") != "vizor.offline-ordinary-receipt.v1"
        or value.get("syntheticOnly") is not True
        or value.get("namespace") != namespace
        or value.get("status") != "broadcasted"
        or value.get("responseSha256") != response_hash
        or value.get("lightwalletdUrl") != fixture_url
        or any(
            value.get(key) is not True
            for key in ("nativeHistoryObserved", "outboxAbsentAfterAck", "transientOwnerRetired")
        )
    ):
        raise RuntimeError("Companion did not verify, adopt and ACK the exact transaction")


def read_immutable_test_evidence(path: Path, maximum: int) -> bytes:
    flags = os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW
    try:
        descriptor = os.open(path, flags)
    except OSError as error:
        raise RuntimeError("Signer test evidence is missing or unsafe") from error
    try:
        before = os.fstat(descriptor)
        if (
            not stat.S_ISREG(before.st_mode)
            or before.st_nlink != 1
            or before.st_size <= 0
            or before.st_size > maximum
        ):
            raise RuntimeError("Signer test evidence is not a bounded single-linked file")
        data = b""
        while len(data) <= maximum:
            chunk = os.read(descriptor, min(64 * 1024, maximum + 1 - len(data)))
            if not chunk:
                break
            data += chunk
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    try:
        current = os.stat(path, follow_symlinks=False)
    except OSError as error:
        raise RuntimeError("Signer test evidence path changed during validation") from error

    def identity(value: os.stat_result) -> tuple[int, ...]:
        return (
            value.st_dev,
            value.st_ino,
            value.st_mode,
            value.st_nlink,
            value.st_size,
            value.st_mtime_ns,
            value.st_ctime_ns,
        )

    if (
        len(data) != before.st_size
        or identity(before) != identity(after)
        or identity(after) != identity(current)
    ):
        raise RuntimeError("Signer test evidence changed during validation")
    return data


def validate_retained_signer_test_evidence(
    response: Path,
    copied_response: Path,
    expected_hash: str,
    signed_native: dict,
    completed_native: dict,
) -> dict:
    expected_size = signed_native.get("bytes")
    completed_size = completed_native.get("bytes")
    if (
        type(expected_size) is not int
        or type(completed_size) is not int
        or not 1 <= expected_size <= SIGNER_TEST_EVIDENCE_LIMIT
        or signed_native.get("sha256") != expected_hash
        or completed_size != expected_size
        or completed_native.get("sha256") != expected_hash
    ):
        raise RuntimeError("Signer completion changed the fresh native response binding")
    retained = read_immutable_test_evidence(response, SIGNER_TEST_EVIDENCE_LIMIT)
    copied = read_immutable_test_evidence(copied_response, SIGNER_TEST_EVIDENCE_LIMIT)
    retained_hash = hashlib.sha256(retained).hexdigest()
    if (
        len(retained) != expected_size
        or retained_hash != expected_hash
        or copied != retained
    ):
        raise RuntimeError("Retained signer test evidence differs from the fresh native response")
    return {
        "classification": "synthetic-signer-test-evidence",
        "bytes": len(retained),
        "sha256": retained_hash,
    }


def validate_selected_android_device(
    serial_reply: str,
    expected_serial: str,
    avd_lines: list[str],
    expected_avd: str,
) -> None:
    if serial_reply.strip() != expected_serial:
        raise RuntimeError("Selected Android device serial differs from the task-owned resource")
    avd_names = [
        line.strip() for line in avd_lines if line.strip() and line.strip() != "OK"
    ]
    if avd_names != [expected_avd]:
        raise RuntimeError("Emulator AVD does not match the task-owned resource")


def validate_reverse_listing(
    lines: list[str], port: int, expected_backend_label: str | None = None
) -> str:
    endpoint = f"tcp:{port}"
    rows = [line.split() for line in lines if line.strip()]
    if any(len(row) != 3 or not row[0] for row in rows):
        raise RuntimeError("Android companion loopback reverse listing is malformed")
    owned = [row for row in rows if endpoint in row[1:]]
    if len(owned) != 1 or owned[0][1:] != [endpoint, endpoint]:
        raise RuntimeError("Android companion loopback reverse is not uniquely device-scoped")
    backend_label = owned[0][0]
    if expected_backend_label is not None and backend_label != expected_backend_label:
        raise RuntimeError("Android companion loopback reverse backend identity changed")
    return backend_label


def record_reverse_acquisition(
    current, command_succeeded: bool, serial: str, port: int
) -> dict | None:
    if not command_succeeded:
        return current
    if current is not None:
        raise RuntimeError("A loopback reverse is already owned by this run")
    return {
        "serial": serial,
        "port": port,
        "backendLabel": None,
        "verified": False,
    }


def verify_reverse_acquisition(current: dict, lines: list[str]) -> dict:
    expected_backend = None
    if current.get("verified"):
        expected_backend = current.get("backendLabel")
        if not isinstance(expected_backend, str) or not expected_backend:
            raise RuntimeError("Verified loopback reverse has no backend identity")
    backend_label = validate_reverse_listing(lines, current["port"], expected_backend)
    return {**current, "backendLabel": backend_label, "verified": True}


def validate_marker_pid(value: dict, pidof_output: str) -> int:
    pid = value.get("pid")
    if type(pid) is not int or pid <= 0 or pidof_output.split() != [str(pid)]:
        raise RuntimeError("Companion marker PID differs from the selected device process")
    return pid


def bounded_cli_stream(value: str | bytes | None) -> dict:
    if value is None:
        data = b""
    elif isinstance(value, bytes):
        data = value
    else:
        data = value.encode("utf-8")
    bounded = data[:CLI_DIAGNOSTIC_LIMIT]
    return {
        "bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "truncated": len(data) > len(bounded),
        "text": bounded.decode("utf-8", errors="replace"),
    }


def cli_failure_evidence(
    return_code: int, stdout: str | bytes | None, stderr: str | bytes | None
) -> dict:
    return {
        "returnCode": return_code,
        "stdout": bounded_cli_stream(stdout),
        "stderr": bounded_cli_stream(stderr),
    }


def android_private_read_is_pending(
    stderr: bytes, package: str, remote: str
) -> bool:
    try:
        message = stderr.decode("utf-8").strip()
    except UnicodeDecodeError:
        return False
    return message in (
        f"run-as: unknown package: {package}",
        f"cat: {remote}: No such file or directory",
        f"cat: '{remote}': No such file or directory",
    )


def read_android_private_bytes(
    adb_target: list,
    package: str,
    remote: str,
    maximum: int,
    missing_ok: bool = False,
) -> bytes | None:
    result = subprocess.run(
        [str(item) for item in adb_target]
        + ["shell", "-T", "run-as", package, "cat", remote],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=10,
    )
    if result.returncode:
        if (
            missing_ok
            and not result.stdout
            and android_private_read_is_pending(result.stderr, package, remote)
        ):
            return None
        raise RuntimeError(f"Android companion private read failed: {remote}")
    if result.stderr:
        raise RuntimeError(f"Android companion private read produced stderr: {remote}")
    if not 0 < len(result.stdout) <= maximum:
        raise RuntimeError(f"Android companion file is outside bounds: {remote}")
    return result.stdout


def validate_artifact_bytes(selected: Path, installed: Path) -> str:
    selected_hash = digest(selected)
    if digest(installed) != selected_hash:
        raise RuntimeError("Installed Android artifact differs from the selected APK")
    return selected_hash


def cleanup_ownership_matches(expected: dict, current: dict) -> bool:
    return expected == current


def exact_synthetic_cleanup_target(
    expected: dict,
    current: dict,
    namespace: str,
    package: str,
    emulator: str,
) -> bool:
    return (
        emulator.startswith("emulator-")
        and package == companion_package(namespace)
        and expected.get("serial") == emulator
        and expected.get("package") == package
        and cleanup_ownership_matches(expected, current)
    )


def uninstall_succeeded(result: subprocess.CompletedProcess) -> bool:
    return (
        result.returncode == 0
        and result.stdout.strip() == b"Success"
        and not result.stderr.strip()
    )


def validate_flutter_test_log(value: str) -> None:
    expected = "sends a synthetic ordinary transaction through the offline signer apps"
    if expected not in value or "All tests passed!" not in value:
        raise RuntimeError("Companion Flutter integration result is not the selected UI test")


def apply_cleanup_result(report: dict, cleanup_errors: list[str]) -> str | None:
    if not cleanup_errors or report.get("status") != "pass":
        return None
    message = "; ".join(cleanup_errors)
    report.update(status="fail", error=message)
    return message


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def atomic_bytes(path: Path, data: bytes) -> None:
    if path.exists() or path.is_symlink():
        raise RuntimeError(f"Refusing to replace a handoff file: {path.name}")
    temporary = path.with_name(path.name + ".pending")
    with temporary.open("xb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    temporary.rename(path)


def atomic_json(path: Path, data: dict) -> None:
    atomic_bytes(path, (json.dumps(data, sort_keys=True) + "\n").encode())


def read_json(path: Path, maximum: int = 96 * 1024) -> dict:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise RuntimeError("Handoff must be a bounded, unlinked regular file")
    value = json.loads(path.read_bytes())
    if not isinstance(value, dict):
        raise RuntimeError("Invalid handoff object")
    return value


class Run:
    def __init__(self, args):
        self.companion = args.companion.resolve()
        self.namespace = secrets.token_hex(8)
        self.output = args.output or ROOT / "artifacts/two-app-android-companion" / ("run-" + self.namespace)
        self.output = self.output.absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.resources = read_json(args.resources)
        if self.resources.get("owner") != OWNER:
            raise RuntimeError("Test resources belong to another task")
        self.signer = self.resources["ios_simulator"]["id"]
        android = self.resources["android_emulator"]
        self.online = f"emulator-{android['port']}"
        self.avd = android["name"]
        self.companion_package = companion_package(self.namespace)
        self.android_exchange = android_exchange_path(self.companion_package, self.namespace)
        self.children = []
        self.fixture_stop = None
        self.fixture_cache = None
        self.environment = dict(os.environ, RUSTUP_TOOLCHAIN="1.97.1", CARGO_NET_OFFLINE="true",
                                CARGO_TARGET_DIR=str(ROOT / "target"))
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        self.android_sdk, _, self.aapt, _ = inspection["find_build_tools"]()
        self.adb = self.android_sdk / "platform-tools/adb"
        self.adb_target = [self.adb, "-s", self.online]
        self.reverse_owner = None
        self.owned_companion = None
        self.companion_artifacts_copied = False
        self.report = {"schema": "vizor.two-app-android-companion-e2e.v1", "status": "incomplete",
                       "syntheticOnly": True, "namespace": self.namespace,
                       "signerSimulator": self.signer, "companionEmulator": self.online,
                       "companionPackage": self.companion_package,
                       "commands": [], "scope": "native-app-ordinary-qr-sign-verify-submit-adopt-ack",
                       "limitations": ["synthetic custody and loopback chain",
                                       "decoded camera input injection; no physical camera acquisition",
                                       "no real OS key-access authentication or named-chain confirmation"]}

    def save(self):
        path = self.output / "report.json"
        temporary = path.with_suffix(".pending.json")
        temporary.write_text(json.dumps(self.report, indent=2) + "\n")
        temporary.replace(path)

    def spawn_owned(self, command, cwd=ROOT, environment=None, **kwargs):
        child = subprocess.Popen(
            [str(item) for item in command],
            cwd=cwd,
            env=environment or self.environment,
            start_new_session=True,
            **kwargs,
        )
        pgid = os.getpgid(child.pid)
        if pgid != child.pid:
            child.terminate()
            child.wait(timeout=5)
            raise RuntimeError("Command did not start in its dedicated process group")
        return child, pgid

    def capture(self, command, cwd=ROOT, timeout=60):
        child, pgid = self.spawn_owned(
            command,
            cwd=cwd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            stdout, stderr = child.communicate(timeout=timeout)
        except subprocess.TimeoutExpired as error:
            cleanup = terminate_owned_process_group(child, pgid)
            if Path(str(command[0])).name == "adb":
                self.report.setdefault("adbCaptureFailures", []).append(
                    {
                        "command": [str(item) for item in command],
                        "timedOut": True,
                        "timeoutSeconds": timeout,
                        **cli_failure_evidence(
                            cleanup["exitCode"]
                            if cleanup["exitCode"] is not None
                            else -1,
                            error.stdout,
                            error.stderr,
                        ),
                    }
                )
                self.save()
            raise RuntimeError(f"{Path(str(command[0])).name} capture timed out") from error
        if child.returncode:
            error = subprocess.CalledProcessError(
                child.returncode, command, output=stdout, stderr=stderr
            )
            if Path(str(command[0])).name == "adb":
                self.report.setdefault("adbCaptureFailures", []).append(
                    {
                        "command": [str(item) for item in command],
                        **cli_failure_evidence(child.returncode, stdout, stderr),
                    }
                )
                self.save()
            raise error
        return stdout.strip()

    def run_cli(self, name, command, cwd=ROOT, environment=None, timeout=900):
        print(name, flush=True)
        child, pgid = self.spawn_owned(
            command,
            cwd=cwd,
            environment=environment,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            stdout, stderr = child.communicate(timeout=timeout)
        except subprocess.TimeoutExpired as error:
            cleanup = terminate_owned_process_group(child, pgid)
            evidence = cli_failure_evidence(
                cleanup["exitCode"] if cleanup["exitCode"] is not None else -1,
                error.stdout,
                error.stderr,
            )
            entry = {
                "name": name,
                "command": [str(item) for item in command],
                "exitCode": cleanup["exitCode"],
                "timedOut": True,
                "timeoutSeconds": timeout,
                "ownedGroupCleanup": cleanup,
                **evidence,
            }
            self.report["commands"].append(entry)
            message = f"{name} timed out after {timeout} seconds; owned process group drained"
            self.report.update(status="fail", error=message)
            self.save()
            raise RuntimeError(message) from error
        residual_cleanup = None
        if owned_group_alive(pgid):
            residual_cleanup = terminate_owned_process_group(child, pgid)
        entry = {
            "name": name,
            "command": [str(item) for item in command],
            "exitCode": child.returncode,
            "timedOut": False,
            "ownedGroupCleanup": residual_cleanup,
        }
        if child.returncode or residual_cleanup is not None:
            entry.update(cli_failure_evidence(child.returncode, stdout, stderr))
        self.report["commands"].append(entry)
        self.save()
        if child.returncode:
            raise RuntimeError(f"{name} failed with separated CLI diagnostics")
        if residual_cleanup is not None:
            raise RuntimeError(f"{name} exited while its owned descendants were still running")

    def persist_companion_acquisition(self, ownership, pid, selected_app):
        evidence = {
            **ownership,
            "pid": pid,
            "selectedPath": str(selected_app),
            "selectedSha256": digest(selected_app),
        }
        self.report["companionAcquisition"] = evidence
        self.save()
        return evidence

    def run(self, name, command, cwd=ROOT, environment=None, timeout=900):
        print(name, flush=True)
        log = self.output / (name + ".log")
        with log.open("x") as stream:
            child, pgid = self.spawn_owned(
                command,
                cwd=cwd,
                environment=environment,
                stdout=stream,
                stderr=subprocess.STDOUT,
            )
            try:
                exit_code = child.wait(timeout=timeout)
            except subprocess.TimeoutExpired as error:
                cleanup = terminate_owned_process_group(child, pgid)
                stream.flush()
                entry = {
                    "name": name,
                    "exitCode": cleanup["exitCode"],
                    "timedOut": True,
                    "timeoutSeconds": timeout,
                    "ownedGroupCleanup": cleanup,
                    "logSha256": digest(log),
                }
                self.report["commands"].append(entry)
                message = f"{name} timed out after {timeout} seconds; owned process group drained"
                self.report.update(status="fail", error=message)
                self.save()
                raise RuntimeError(message) from error
            stream.flush()
        residual_cleanup = None
        if owned_group_alive(pgid):
            residual_cleanup = terminate_owned_process_group(child, pgid)
        self.report["commands"].append(
            {
                "name": name,
                "exitCode": exit_code,
                "timedOut": False,
                "ownedGroupCleanup": residual_cleanup,
                "logSha256": digest(log),
            }
        )
        self.save()
        if exit_code:
            raise RuntimeError(f"{name} failed; see its local log")
        if residual_cleanup is not None:
            raise RuntimeError(f"{name} exited while its owned descendants were still running")

    def start(self, name, command, cwd=ROOT, environment=None):
        print(name, flush=True)
        stream = (self.output / (name + ".log")).open("x")
        child, pgid = self.spawn_owned(
            command,
            cwd=cwd,
            environment=environment,
            stdout=stream,
            stderr=subprocess.STDOUT,
        )
        self.children.append((name, child, stream, pgid))
        self.report["commands"].append(
            {"name": name, "pid": child.pid, "processGroup": pgid, "state": "running"}
        )
        self.save()
        return child

    def wait_file(self, path, children=(), timeout=180):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.is_file():
                return read_json(path)
            for child in children:
                if child.poll() is not None:
                    raise RuntimeError(f"Owned process exited before {path.name}")
            time.sleep(0.1)
        raise RuntimeError(f"Timed out waiting for {path.name}; process output is retained")

    def wait_state(self, path, state, children=(), timeout=90):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.is_file():
                value = read_json(path)
                if value.get("state") == state:
                    return value
                if str(value.get("state", "")).endswith("rejected"):
                    raise RuntimeError("Signer rejected the fresh two-app handoff")
            for child in children:
                if child.poll() is not None:
                    raise RuntimeError(f"Owned process exited before signer state {state}")
            time.sleep(0.1)
        raise RuntimeError(f"Signer did not reach {state} before the bounded wait")

    def app_container(self, simulator, bundle, kind):
        return Path(self.capture(["xcrun", "simctl", "get_app_container", simulator, bundle, kind]))

    def envelope(self, value, schema):
        if (value.get("schema") != schema or value.get("syntheticOnly") is not True
                or value.get("namespace") != self.namespace):
            raise RuntimeError("Handoff schema/namespace differs from this run")

    def android_bytes(self, name, maximum, missing_ok=False):
        remote = f"files/offline-ordinary-e2e/{self.namespace}/{name}"
        return read_android_private_bytes(
            self.adb_target,
            self.companion_package,
            remote,
            maximum,
            missing_ok,
        )

    def android_json(self, name, maximum=96 * 1024, missing_ok=False):
        data = self.android_bytes(name, maximum, missing_ok)
        if data is None:
            return None
        value = json.loads(data)
        if not isinstance(value, dict):
            raise RuntimeError("Android companion handoff is not an object")
        return value

    def wait_android(self, name, children=(), timeout=180):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = self.android_json(name, missing_ok=True)
            if value is not None:
                return value
            for child in children:
                if child.poll() is not None:
                    raise RuntimeError(f"Owned process exited before {name}")
            time.sleep(0.1)
        raise RuntimeError(f"Timed out waiting for Android companion {name}")

    def write_android(self, name, data):
        remote = f"files/offline-ordinary-e2e/{self.namespace}/{name}"
        temporary = f"{remote}.pending"
        script = (
            "set -eu; umask 077; "
            f"test ! -e '{remote}'; test ! -L '{remote}'; "
            f"test ! -e '{temporary}'; test ! -L '{temporary}'; "
            f"head -c {len(data)} > '{temporary}'; chmod 600 '{temporary}'; "
            f"mv '{temporary}' '{remote}'"
        )
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + ["shell", "-T", "run-as", self.companion_package, "sh", "-c", shlex.quote(script)],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=15,
        )
        if result.returncode:
            raise RuntimeError(f"Failed to atomically stage Android companion {name}")

    def android_screenshot(self, destination):
        result = subprocess.run(
            [str(item) for item in self.adb_target] + ["exec-out", "screencap", "-p"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=15,
        )
        if result.returncode or not result.stdout.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Android companion screenshot failed")
        if not 0 < len(result.stdout) <= 16 * 1024 * 1024:
            raise RuntimeError("Android companion screenshot is outside bounds")
        atomic_bytes(destination, result.stdout)

    def installed_package_path(self, package):
        paths = self.capture(self.adb_target + ["shell", "pm", "path", package]).splitlines()
        if len(paths) != 1 or not paths[0].endswith("/base.apk"):
            raise RuntimeError(f"Installed Android package has no unique base APK: {package}")
        return paths[0].removeprefix("package:")

    def current_companion_ownership(self):
        app_remote = self.installed_package_path(self.companion_package)
        app_hash = self.capture(
            self.adb_target + ["shell", "sha256sum", app_remote]
        ).split()
        if not app_hash:
            raise RuntimeError("Installed Android companion hash is unavailable")
        return {
            "serial": self.online,
            "package": self.companion_package,
            "appRemotePath": app_remote,
            "appSha256": app_hash[0],
        }

    def source(self):
        support = runpy.run_path(str(self.companion / "scripts/e2e/offline_pairing_runner_support.py"))
        signer = runpy.run_path(str(ROOT / "scripts/verify-ios-app.py"))
        return {"companion": support["source_tree"](self.companion),
                "signerHead": self.capture(["git", "rev-parse", "HEAD"]),
                "signerInputs": signer["source_identity"](),
                "runnerSha256": digest(Path(__file__)),
                "decoderSha256": digest(ROOT / "scripts/decode-qr-screenshot.swift")}

    def build(self):
        self.run("response-verifier-build", ["cargo", "build", "--locked", "--offline", "-p", "vault-test-host"])
        self.response_verifier = ROOT / "target/debug/vault-test-host"
        self.report["responseVerifierSha256"] = digest(self.response_verifier)
        self.fixture_cache = prepare_companion_cache(
            self.companion, ROOT / "artifacts/vizor-integration-target",
            self.environment, FIXTURE_TEST, self.run,
        )
        self.report["fixtureCache"] = self.fixture_cache.receipt()
        devices = json.loads(self.capture(["xcrun", "simctl", "list", "devices", "available", "--json"]))
        matches = [d for group in devices["devices"].values() for d in group if d["udid"] == self.signer]
        if len(matches) != 1:
            raise RuntimeError("Owned signer simulator is unavailable")
        if matches[0]["state"] == "Shutdown":
            self.run("boot-signer", ["xcrun", "simctl", "boot", self.signer], timeout=60)
        self.run("bootstatus-signer", ["xcrun", "simctl", "bootstatus", self.signer, "-b"], timeout=180)
        validate_selected_android_device(
            self.capture(self.adb_target + ["get-serialno"]),
            self.online,
            self.capture(self.adb_target + ["emu", "avd", "name"]).splitlines(),
            self.avd,
        )
        if self.capture(self.adb_target + ["shell", "getprop", "ro.kernel.qemu"]) != "1":
            raise RuntimeError("Companion target is not an Android emulator")
        self.run("decoder-build", ["xcrun", "swiftc", ROOT / "scripts/decode-qr-screenshot.swift",
                                   "-o", self.output / "qr-decoder"])
        self.run("signer-config", ["fvm", "flutter", "build", "ios", "--simulator", "--debug",
                                   "--config-only", "--no-pub"], cwd=ROOT / "app")
        self.signer_build = ROOT / "artifacts/ios-app-e2e/build"
        self.run("signer-build", ["xcodebuild", "-workspace", "app/ios/Runner.xcworkspace",
                                  "-scheme", "RunnerAppE2E", "-configuration", "Debug", "-sdk", "iphonesimulator",
                                  "-destination", f"platform=iOS Simulator,id={self.signer}",
                                  "-derivedDataPath", self.signer_build, "CODE_SIGNING_ALLOWED=NO",
                                  "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E", "VAULT_APP_BUNDLE_IDENTIFIER=" + SIGNER_BUNDLE,
                                  "-parallel-testing-enabled", "NO", "build-for-testing"])
        self.defines = ["VIZOR_FORM_FACTOR=mobile", "VIZOR_OFFLINE_ORDINARY_ACCEPTANCE=true",
                        "VIZOR_OFFLINE_ORDINARY_CAPTURE=true",
                        "VIZOR_OFFLINE_PAIRING_ACCEPTANCE=true", "VIZOR_DEGOOGLED=true",
                        "ZCASH_DEFAULT_NETWORK=test",
                        "ZCASH_E2E_LIGHTWALLETD_URL=http://127.0.0.1:1",
                        "VIZOR_OFFLINE_PAIRING_TEST_NAMESPACE=" + self.namespace,
                        "VIZOR_OFFLINE_PAIRING_BUNDLE=" + self.companion_package,
                        "VIZOR_OFFLINE_PAIRING_SIMULATOR=" + self.online]
        self.run(
            "companion-build",
            companion_build_command(self.defines),
            cwd=self.companion,
        )
        self.companion_apk = self.companion / "build/app/outputs/flutter-apk/app-debug.apk"
        badging = self.capture([self.aapt, "dump", "badging", self.companion_apk])
        if re.search(rf"^package: name='{re.escape(self.companion_package)}'", badging, re.MULTILINE) is None:
            raise RuntimeError("Android companion APK escaped the isolated package")
        self.report["companionPreflightArtifact"] = {
            "package": self.companion_package,
            "sha256": digest(self.companion_apk),
        }

    def execute(self):
        initial_source = self.source()
        self.report["source"] = initial_source
        self.save()
        self.build()
        if self.source() != initial_source:
            raise RuntimeError("Source changed during two-app build")

        products = self.signer_build / "Build/Products"
        manifests = list(products.glob("RunnerAppE2E_*.xctestrun"))
        if len(manifests) != 1:
            raise RuntimeError("Expected one signer test manifest")
        manifest = plistlib.loads(manifests[0].read_bytes())
        target = manifest["RunnerAppUITests"]
        target.setdefault("EnvironmentVariables", {})["VAULT_TWO_APP_NAMESPACE"] = self.namespace
        test_run = products / ("TwoAppAndroidCompanion_" + self.namespace + ".xctestrun")
        with test_run.open("xb") as stream:
            plistlib.dump(manifest, stream)
        signer_app = products / "Debug-iphonesimulator/Runner.app"
        checker = runpy.run_path(str(ROOT / "scripts/verify-ios-app.py"))
        expected_signer = checker["identity"](signer_app)
        self.run("signer-install", ["xcrun", "simctl", "install", self.signer, signer_app], timeout=90)
        installed = self.app_container(self.signer, SIGNER_BUNDLE, "app")
        if checker["identity"](installed) != expected_signer:
            raise RuntimeError("Installed signer differs from the selected artifact")
        self.report["signerArtifact"] = expected_signer

        fixture_root = self.output / "host-fixture"
        fixture_environment = dict(
            self.fixture_cache.environment,
            VIZOR_OFFLINE_E2E_FIXTURE_DIR=str(fixture_root),
        )
        host = self.start(
            "fixture-host",
            self.fixture_cache.fixture_command(FIXTURE_TEST),
            cwd=self.companion,
            environment=fixture_environment,
        )
        fixture_ready = self.wait_file(fixture_root / "ready.json", [host])
        self.fixture_cache.mark_ready()
        self.report["fixtureCache"]["markerCommittedAfterReady"] = True
        self.save()
        self.fixture_stop = fixture_root / "stop"
        if fixture_ready["stop_file"] != str(self.fixture_stop):
            raise RuntimeError("Fixture stop file differs from its owned directory")
        fixture_manifest = fixture_root / "manifest.json"
        fixture = read_json(fixture_manifest)
        fixture_url = fixture.get("lightwalletd_url", "")
        if (
            fixture.get("synthetic_only") is not True
            or fixture.get("acceptance_evidence") is not False
            or re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", fixture_url) is None
            or fixture.get("account_commitment")
            != "275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44"
            or fixture["files"]["wallet.db"] != digest(fixture_root / "wallet.db")
        ):
            raise RuntimeError("Unexpected public account fixture")
        reverse_candidate = int(fixture_url.rsplit(":", 1)[1])
        self.run(
            "companion-loopback-reverse",
            self.adb_target
            + ["reverse", "--no-rebind", f"tcp:{reverse_candidate}", f"tcp:{reverse_candidate}"],
        )
        self.reverse_owner = record_reverse_acquisition(
            self.reverse_owner, True, self.online, reverse_candidate
        )
        reverse = self.capture(self.adb_target + ["reverse", "--list"]).splitlines()
        self.reverse_owner = verify_reverse_acquisition(
            self.reverse_owner, reverse
        )

        companion = self.start(
            "companion-test",
            ["fvm", "flutter", "test", "--no-pub", "--no-uninstall",
             "integration_test/offline_ordinary_send_test.dart", "-d", self.online,
             "--reporter=expanded", "--tags", "mobile", "--run-skipped",
             *["--dart-define=" + item for item in self.defines]],
            cwd=self.companion,
        )
        signer = self.start(
            "signer-test",
            ["xcodebuild", "test-without-building", "-xctestrun", test_run,
             "-destination", f"platform=iOS Simulator,id={self.signer}",
             "-parallel-testing-enabled", "NO", "-only-testing:" + TEST,
             "-collect-test-diagnostics", "never",
             "-resultBundlePath", self.output / "Signer.xcresult"],
        )

        online_ready = self.wait_android("companion-input-ready.json", [companion, signer])
        validate_companion_ready(
            online_ready, self.namespace, self.companion_package, self.online
        )
        companion_pid = validate_marker_pid(
            online_ready,
            self.capture(self.adb_target + ["shell", "pidof", self.companion_package]),
        )
        # Flutter 3.47.2 IntegrationTestTestDevice installs this single APK and
        # reports the Dart test over VM service; this command has no test APK.
        selected_app = self.companion / "build/app/outputs/flutter-apk/app-debug.apk"
        if not selected_app.is_file():
            raise RuntimeError("Flutter test did not retain its selected Android APK")
        badging = self.capture([self.aapt, "dump", "badging", selected_app])
        if re.search(
            rf"^package: name='{re.escape(self.companion_package)}'",
            badging,
            re.MULTILINE,
        ) is None:
            raise RuntimeError("Selected Android APK package differs from its owned identity")
        ownership = self.current_companion_ownership()
        self.owned_companion = ownership
        acquisition = self.persist_companion_acquisition(
            ownership, companion_pid, selected_app
        )
        installed_app = self.output / "installed-companion.apk"
        self.run_cli(
            "pull-installed-companion",
            self.adb_target + ["pull", ownership["appRemotePath"], installed_app],
        )
        app_hash = validate_artifact_bytes(selected_app, installed_app)
        if ownership["appSha256"] != app_hash or acquisition["selectedSha256"] != app_hash:
            raise RuntimeError("Selected Android APK identity differs on the device")
        self.report["companionArtifact"] = {
            **acquisition,
            "installedSha256": app_hash,
        }
        self.write_android("wallet.db", (fixture_root / "wallet.db").read_bytes())
        self.write_android("fixture-manifest.json", fixture_manifest.read_bytes())
        self.write_android(
            "fixture-ready.json",
            (json.dumps({
                "schema": "vizor.offline-ordinary-fixture-ready.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "walletDbSha256": digest(fixture_root / "wallet.db"),
                "fixtureManifestSha256": digest(fixture_manifest),
            }, sort_keys=True) + "\n").encode(),
        )

        signer_data = self.app_container(self.signer, SIGNER_BUNDLE, "data")
        signer_exchange = signer_data / "Documents/vault-two-app" / self.namespace
        ready = self.wait_file(signer_exchange / "signer-ready.json", [signer, companion])
        self.envelope(ready, "vizor.offline-ordinary-signer-ready.v1")
        self.write_android("signer-ready.json", (json.dumps(ready, sort_keys=True) + "\n").encode())
        request = self.wait_android("request.json", [signer, companion], timeout=90)
        self.envelope(request, "vizor.offline-ordinary-request.v1")
        request_bytes = self.android_bytes("request.json", 96 * 1024)
        staging_deadline = time.monotonic() + 15
        self.android_screenshot(self.output / "companion-request.png")
        self.run(
            "request-pixel-decode",
            [self.output / "qr-decoder", self.output / "companion-request.png", self.output / "request-decoded.json"],
            timeout=max(0.1, staging_deadline - time.monotonic()),
        )
        decoded_request = read_json(self.output / "request-decoded.json")
        if decoded_request.get("frames", [None])[0] not in request["frames"]:
            raise RuntimeError("Actual Android companion QR differs from its native cycle")
        atomic_bytes(signer_exchange / "request.json", request_bytes)
        if time.monotonic() >= staging_deadline:
            raise RuntimeError("Request capture/staging exceeded its shared bounded deadline")
        self.write_android(
            "request-staged.json",
            (json.dumps({
                "schema": "vizor.offline-ordinary-request-staged.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "requestSha256": hashlib.sha256(request_bytes).hexdigest(),
            }, sort_keys=True) + "\n").encode(),
        )

        receipt_deadline = time.monotonic() + 113
        signed = self.wait_state(signer_exchange / "result.json", "signed_response", [signer, companion])
        self.envelope(signed, "vault.two-app.signer-result.v1")
        response = signer_data / "Documents/vault-app-e2e-signed-response.cbor"
        response_hash = digest(response)
        if (
            signed["nativeResponse"]["sha256"] != response_hash
            or signed["nativeResponse"]["bytes"] != response.stat().st_size
        ):
            raise RuntimeError("Signer result does not bind the fresh native response")
        shutil.copyfile(response, self.output / "response.cbor")
        self.run("response-screenshot", ["xcrun", "simctl", "io", self.signer, "screenshot",
                                         self.output / "signer-response.png"], timeout=15)
        self.run("response-pixel-decode", [self.output / "qr-decoder", self.output / "signer-response.png",
                                           self.output / "response-decoded.json"], timeout=15)
        if digest(self.response_verifier) != self.report["responseVerifierSha256"]:
            raise RuntimeError("Prebuilt response verifier changed during execution")
        self.run("response-cbor-verify", [self.response_verifier, "verify-response-transport",
                                          self.output / "response-decoded.json", response], timeout=30)
        frames = read_json(self.output / "response-decoded.json")["frames"]
        self.write_android(
            "response-frames.json",
            (json.dumps({
                "schema": "vizor.offline-ordinary-response.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "source": "signer-qr-screenshot",
                "responseSha256": response_hash,
                "screenshotSha256": digest(self.output / "signer-response.png"),
                "frames": frames,
            }, sort_keys=True) + "\n").encode(),
        )
        receipt = self.wait_android(
            "receipt.json", [signer, companion], timeout=max(0.1, receipt_deadline - time.monotonic())
        )
        validate_receipt(receipt, self.namespace, response_hash, fixture_url)
        self.report["companionReceipt"] = receipt
        self.save()
        atomic_json(
            signer_exchange / "handoff-complete.json",
            {"schema": "vizor.offline-ordinary-handoff-complete.v1", "syntheticOnly": True,
             "namespace": self.namespace, "responseSha256": response_hash},
        )

        for child in (signer, companion):
            if child.wait(timeout=90):
                raise RuntimeError("A two-app test process failed")
        completed = read_json(signer_exchange / "result.json")
        self.envelope(completed, "vault.two-app.signer-result.v1")
        if completed.get("state") != "complete":
            raise RuntimeError("Signer cleanup did not return to locked Home")
        self.report["signerTestEvidence"] = validate_retained_signer_test_evidence(
            response,
            self.output / "response.cbor",
            response_hash,
            signed.get("nativeResponse", {}),
            completed.get("nativeResponse", {}),
        )
        self.save()

        atomic_bytes(self.fixture_stop, b"stop\n")
        if host.wait(timeout=15):
            raise RuntimeError("Fixture host failed")
        self.fixture_cache.verify_unchanged()
        self.report["fixtureCache"]["verifiedUnchangedAfterExit"] = True
        rpc_report = read_json(fixture_root / "report.json")
        if rpc_report["unexpected_requests"] or rpc_report["request_counts"]["send_transaction"] != 1:
            raise RuntimeError("Unexpected or repeated fixture transaction submission")
        broadcasts = rpc_report.get("broadcasts", [])
        if len(broadcasts) != 1 or broadcasts[0].get("file") != "broadcast-0.bin":
            raise RuntimeError("Missing exact transmitted transaction bytes")
        broadcast = fixture_root / "broadcast-0.bin"
        if (
            broadcasts[0]["txid"] != receipt["txid"]
            or broadcasts[0]["sha256"] != digest(broadcast)
            or broadcasts[0]["length"] != broadcast.stat().st_size
        ):
            raise RuntimeError("Transmitted transaction does not match the adopted canonical txid")
        summary = json.loads(self.capture(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                           "--path", self.output / "Signer.xcresult"]))
        tests = json.loads(self.capture(["xcrun", "xcresulttool", "get", "test-results", "tests",
                                        "--path", self.output / "Signer.xcresult"]))
        checker["verify_test_result"](
            summary, tests, self.signer,
            TEST.removeprefix("RunnerAppUITests/") + "()",
        )
        validate_flutter_test_log((self.output / "companion-test.log").read_text())
        if (
            not cleanup_ownership_matches(
                self.owned_companion, self.current_companion_ownership()
            )
            or digest(self.output / "installed-companion.apk")
            != self.owned_companion["appSha256"]
        ):
            raise RuntimeError("Installed Android companion identity changed")
        capture_dir = self.output / "companion-captures"
        capture_dir.mkdir()
        captures = []
        for name in ("prepared-review", "request-qr", "response-scan", "transaction-sent"):
            image = self.android_bytes(f"captures/{name}.png", 16 * 1024 * 1024)
            if not image.startswith(b"\x89PNG\r\n\x1a\n"):
                raise RuntimeError("The settled Android companion capture is invalid")
            metadata = self.android_bytes(f"captures/{name}.json", 96 * 1024)
            details = json.loads(metadata)
            if not isinstance(details, dict):
                raise RuntimeError("Android companion capture metadata is not an object")
            if details.get("syntheticOnly") is not True or details.get("formFactor") != "mobile":
                raise RuntimeError("Android companion capture metadata escaped the isolated lane")
            image_path = capture_dir / f"{name}.png"
            metadata_path = capture_dir / f"{name}.json"
            atomic_bytes(image_path, image)
            atomic_bytes(metadata_path, metadata)
            captures.append({
                "name": name,
                "sha256": digest(image_path),
                "metadataSha256": digest(metadata_path),
                "geometry": details,
            })
        self.report["companionCaptures"] = captures
        self.companion_artifacts_copied = True
        if self.source() != initial_source:
            raise RuntimeError("Source changed during actual application execution")
        self.report.update(
            status="pass",
            companionReceipt=receipt,
            signerReceipt=completed,
            fixtureRpc=rpc_report,
            responseSha256=response_hash,
            signerScreenshotSha256=digest(self.output / "signer-response.png"),
            companionScreenshotSha256=digest(self.output / "companion-request.png"),
        )
        self.save()


    def close(self):
        cleanup_errors = []
        children_drained = True
        try:
            if self.fixture_stop and not self.fixture_stop.exists():
                atomic_bytes(self.fixture_stop, b"stop\n")
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            cleanup_errors.append(f"fixture stop cleanup failed: {error}")
        for name, child, stream, pgid in self.children:
            group_cleanup = None
            try:
                if child.poll() is None or owned_group_alive(pgid):
                    group_cleanup = terminate_owned_process_group(child, pgid)
                else:
                    child.wait()
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                cleanup_errors.append(f"{name} process cleanup failed: {error}")
                children_drained = False
            if owned_group_alive(pgid):
                cleanup_errors.append(f"{name} process group did not drain")
                children_drained = False
            try:
                stream.close()
            except OSError as error:
                cleanup_errors.append(f"{name} log cleanup failed: {error}")
            self.report.setdefault("processes", []).append(
                {
                    "name": name,
                    "pid": child.pid,
                    "processGroup": pgid,
                    "exitCode": child.returncode,
                    "ownedGroupCleanup": group_cleanup,
                }
            )
        if self.owned_companion is not None:
            artifacts_copied = getattr(self, "companion_artifacts_copied", False)
            try:
                current = self.current_companion_ownership()
                if exact_synthetic_cleanup_target(
                    self.owned_companion,
                    current,
                    self.namespace,
                    self.companion_package,
                    self.online,
                ):
                    stopped = subprocess.run(
                        [str(item) for item in self.adb_target]
                        + ["shell", "am", "force-stop", self.companion_package],
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                        timeout=10,
                    )
                    self.report["companionCleanup"] = {
                        "package": self.companion_package,
                        "ownershipRechecked": True,
                        "forceStopExitCode": stopped.returncode,
                        "childrenDrained": children_drained,
                        "artifactsCopied": artifacts_copied,
                        "uninstallAttempted": False,
                        "uninstalled": False,
                        "retained": True,
                    }
                    before_uninstall = None
                    if stopped.returncode:
                        self.report["companionCleanup"]["failure"] = cli_failure_evidence(
                            stopped.returncode, stopped.stdout, stopped.stderr
                        )
                        self.report["companionCleanup"]["retainedForForceStopFailure"] = True
                        cleanup_errors.append("owned companion force-stop failed")
                    elif not children_drained:
                        self.report["companionCleanup"]["retainedForProcessDrain"] = True
                    elif not artifacts_copied:
                        self.report["companionCleanup"]["retainedForArtifactRecovery"] = True
                        cleanup_errors.append(
                            "owned companion retained for artifact recovery"
                        )
                    else:
                        before_uninstall = self.current_companion_ownership()
                        if not exact_synthetic_cleanup_target(
                            self.owned_companion,
                            before_uninstall,
                            self.namespace,
                            self.companion_package,
                            self.online,
                        ):
                            self.report["companionCleanup"]["ownershipRechecked"] = False
                            self.report["companionCleanup"][
                                "identityChangedBeforeUninstall"
                            ] = True
                            cleanup_errors.append(
                                "owned companion identity changed before uninstall"
                            )
                            before_uninstall = None
                    if before_uninstall is not None:
                        removed = subprocess.run(
                            [str(item) for item in self.adb_target]
                            + ["uninstall", self.companion_package],
                            stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE,
                            timeout=30,
                        )
                        cleanup = self.report["companionCleanup"]
                        cleanup.update(
                            uninstallAttempted=True,
                            uninstallExitCode=removed.returncode,
                            uninstalled=uninstall_succeeded(removed),
                            retained=not uninstall_succeeded(removed),
                        )
                        if not uninstall_succeeded(removed):
                            cleanup["uninstallFailure"] = cli_failure_evidence(
                                removed.returncode, removed.stdout, removed.stderr
                            )
                            cleanup_errors.append("owned companion uninstall failed")
                else:
                    self.report["companionCleanup"] = {
                        "package": self.companion_package,
                        "ownershipRechecked": False,
                        "forceStopExitCode": None,
                        "childrenDrained": children_drained,
                        "artifactsCopied": artifacts_copied,
                        "uninstallAttempted": False,
                        "uninstalled": False,
                        "retained": True,
                    }
                    cleanup_errors.append("owned companion identity changed before cleanup")
            except subprocess.CalledProcessError as error:
                self.report["companionCleanup"] = {
                    "package": self.companion_package,
                    "ownershipRechecked": False,
                    "forceStopExitCode": None,
                    "childrenDrained": children_drained,
                    "artifactsCopied": artifacts_copied,
                    "uninstallAttempted": False,
                    "uninstalled": False,
                    "retained": True,
                    "error": str(error),
                    "failure": cli_failure_evidence(
                        error.returncode, error.output, error.stderr
                    ),
                }
                cleanup_errors.append("owned companion cleanup could not be verified")
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                self.report["companionCleanup"] = {
                    "package": self.companion_package,
                    "ownershipRechecked": False,
                    "forceStopExitCode": None,
                    "childrenDrained": children_drained,
                    "artifactsCopied": artifacts_copied,
                    "uninstallAttempted": False,
                    "uninstalled": False,
                    "retained": True,
                    "error": str(error),
                }
                cleanup_errors.append("owned companion cleanup could not be verified")
        if self.reverse_owner is not None:
            try:
                if not self.reverse_owner.get("verified"):
                    raise RuntimeError("Loopback reverse acquisition was never verified")
                listing = self.capture(self.adb_target + ["reverse", "--list"]).splitlines()
                verified = verify_reverse_acquisition(self.reverse_owner, listing)
                removed = subprocess.run(
                    [str(item) for item in self.adb_target]
                    + ["reverse", "--remove", f"tcp:{verified['port']}"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    timeout=10,
                )
                self.report["reverseCleanup"] = {
                    **verified,
                    "removed": removed.returncode == 0,
                    "retained": removed.returncode != 0,
                }
                if removed.returncode:
                    self.report["reverseCleanup"]["failure"] = cli_failure_evidence(
                        removed.returncode, removed.stdout, removed.stderr
                    )
                    cleanup_errors.append("owned reverse removal failed")
            except subprocess.CalledProcessError as error:
                self.report["reverseCleanup"] = {
                    **self.reverse_owner,
                    "removed": False,
                    "retained": True,
                    "error": str(error),
                    "failure": cli_failure_evidence(
                        error.returncode, error.output, error.stderr
                    ),
                }
                cleanup_errors.append("owned reverse cleanup could not be verified")
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                self.report["reverseCleanup"] = {
                    **self.reverse_owner,
                    "removed": False,
                    "retained": True,
                    "error": str(error),
                }
                cleanup_errors.append("owned reverse cleanup could not be verified")
            self.reverse_owner = None
        fixture_cache = getattr(self, "fixture_cache", None)
        if fixture_cache is not None:
            try:
                fixture_cache.close()
            except (OSError, RuntimeError) as error:
                cleanup_errors.append(f"fixture cache cleanup failed: {error}")
            finally:
                self.fixture_cache = None
        if cleanup_errors:
            self.report["cleanupErrors"] = cleanup_errors
        message = apply_cleanup_result(self.report, cleanup_errors)
        if message is not None:
            self.save()
            raise RuntimeError(message)
        self.save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--companion", type=Path,
                        default=Path("/Users/rowan/keplr-workspace/vizor-wallet-offline-local"))
    parser.add_argument("--resources", type=Path, default=ROOT / "artifacts/platform-test-resources.json")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    active = Run(args)
    try:
        active.execute()
    except Exception as error:
        active.report.update(status="fail", error=str(error))
        raise
    finally:
        active.close()


if __name__ == "__main__":
    main()
