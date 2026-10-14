#!/usr/bin/env python3
"""Run the multiple-recipient Android signer against the iOS Vizor companion."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import sqlite3
import stat
import subprocess
import sys
import time

from cargo_native_cache import prepare_companion_cache


ROOT = Path(__file__).resolve().parents[1]
SIGNER_PACKAGE = "com.chainapsis.seal.e2e"
SIGNER_TEST_PACKAGE = SIGNER_PACKAGE + ".test"
SIGNER_INSTRUMENTATION = (
    SIGNER_TEST_PACKAGE + "/com.chainapsis.seal.RecoveryInstrumentation"
)
COMPANION_BUNDLE = "com.keplr.vizor"
FIXTURE_TEST = (
    "wallet::sync::offline_app_fixture::"
    "export_public_multiple_recipient_wallet_and_serve_loopback_lightwalletd"
)
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
DEFAULT_RESOURCES = Path(
    "/Users/rowan/keplr-workspace/vizor-offline-wallet-poc/"
    "artifacts/platform-test-resources.json"
)
PROFILE = "multiple_recipient_v1"


def gradle_wrapper() -> Path:
    android = ROOT / "app/android"
    wrapper = android / "gradlew"
    jar = android / "gradle/wrapper/gradle-wrapper.jar"
    properties = (android / "gradle/wrapper/gradle-wrapper.properties").read_text()
    expected_url = "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.3.1-all.zip"
    expected_sum = "distributionSha256Sum=17f277867f6914d61b1aa02efab1ba7bb439ad652ca485cd8ca6842fccec6e43"
    if expected_url not in properties.splitlines() or expected_sum not in properties.splitlines():
        raise RuntimeError("Gradle 9.3.1 distribution pin is missing")
    actual_jar = hashlib.sha256(jar.read_bytes()).hexdigest() if jar.is_file() else None
    if actual_jar != "b3a875ddc1f044746e1b1a55f645584505f4a10438c1afea9f15e92a7c42ec13":
        raise RuntimeError("Gradle 9.3.1 Wrapper JAR checksum differs")
    if not wrapper.is_file() or not os.access(wrapper, os.X_OK):
        raise RuntimeError("Tracked Gradle Wrapper entrypoint is unavailable")
    return wrapper


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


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
    if (
        not stat.S_ISREG(info.st_mode)
        or info.st_nlink != 1
        or not 0 < info.st_size <= maximum
    ):
        raise RuntimeError("Handoff must be a bounded, unlinked regular file")
    value = json.loads(path.read_bytes())
    if not isinstance(value, dict):
        raise RuntimeError("Invalid handoff object")
    return value


class Run:
    def __init__(self, args):
        self.companion = args.companion.resolve()
        self.namespace = secrets.token_hex(8)
        self.output = args.output or (
            ROOT / "artifacts/two-app-multiple-recipient" / ("run-" + self.namespace)
        )
        self.output = self.output.absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.resources = read_json(args.resources)
        if self.resources.get("owner") != OWNER:
            raise RuntimeError("Test resources belong to another task")
        android = self.resources["android_emulator"]
        self.signer = f"emulator-{android['port']}"
        self.avd = android["name"]
        self.online = self.resources["ios_companion_simulator"]["id"]
        self.children = []
        self.fixture_stop = None
        self.fixture_cache = None
        self.environment = dict(
            os.environ,
            RUSTUP_TOOLCHAIN="1.95.0",
            CARGO_NET_OFFLINE="true",
            CARGO_TARGET_DIR=str(ROOT / "target"),
        )
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        self.android_sdk, _, self.aapt, _ = inspection["find_build_tools"]()
        self.adb = self.android_sdk / "platform-tools/adb"
        self.adb_target = [self.adb, "-s", self.signer]
        self.android_exchange = f"files/seal-two-app/{self.namespace}"
        self.report = {
            "schema": "vizor.two-app-multiple-recipient-e2e.v1",
            "status": "incomplete",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "signerEmulator": self.signer,
            "companionSimulator": self.online,
            "commands": [],
            "scope": "native-app-multiple-recipient-qr-sign-verify-submit-adopt-ack",
            "limitations": [
                "synthetic custody and loopback chain",
                "decoded camera input injection; no physical camera acquisition",
                "no real OS key-access authentication or named-chain confirmation",
            ],
        }

    def save(self):
        path = self.output / "report.json"
        temporary = path.with_suffix(".pending.json")
        temporary.write_text(json.dumps(self.report, indent=2) + "\n")
        temporary.replace(path)

    def capture(self, command, cwd=ROOT, timeout=60):
        return subprocess.check_output(
            [str(item) for item in command],
            cwd=cwd,
            env=self.environment,
            text=True,
            timeout=timeout,
        ).strip()

    def run(self, name, command, cwd=ROOT, environment=None, timeout=900):
        print(name, flush=True)
        log = self.output / (name + ".log")
        with log.open("x") as stream:
            result = subprocess.run(
                [str(item) for item in command],
                cwd=cwd,
                env=environment or self.environment,
                stdout=stream,
                stderr=subprocess.STDOUT,
                timeout=timeout,
            )
        self.report["commands"].append(
            {
                "name": name,
                "exitCode": result.returncode,
                "logSha256": digest(log),
            }
        )
        self.save()
        if result.returncode:
            raise RuntimeError(f"{name} failed; see its local log")

    def start(self, name, command, cwd=ROOT, environment=None):
        print(name, flush=True)
        stream = (self.output / (name + ".log")).open("x")
        child = subprocess.Popen(
            [str(item) for item in command],
            cwd=cwd,
            env=environment or self.environment,
            stdout=stream,
            stderr=subprocess.STDOUT,
        )
        self.children.append((name, child, stream))
        self.report["commands"].append(
            {"name": name, "pid": child.pid, "state": "running"}
        )
        self.save()
        return child

    def run_before(self, name, command, deadline, cwd=ROOT):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError("The request screenshot handoff exceeded 20 seconds")
        self.run(name, command, cwd=cwd, timeout=remaining)

    def wait_file(self, path, children=(), timeout=180):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.is_file():
                return read_json(path)
            self.require_running(children, path.name)
            time.sleep(0.1)
        raise RuntimeError(f"Timed out waiting for {path.name}; process output is retained")

    @staticmethod
    def require_running(children, expected):
        for child in children:
            if child.poll() is not None:
                raise RuntimeError(f"Owned process exited before {expected}")

    def app_container(self, simulator, bundle, kind):
        return Path(
            self.capture(
                ["xcrun", "simctl", "get_app_container", simulator, bundle, kind]
            )
        )

    def envelope(self, value, schema):
        if (
            value.get("schema") != schema
            or value.get("syntheticOnly") is not True
            or value.get("namespace") != self.namespace
            or value.get("profile") != PROFILE
        ):
            raise RuntimeError("Handoff schema/namespace differs from this run")

    def signer_result(self, value):
        self.envelope(value, "seal.two-app.signer-result.v1")
        if (
            type(value.get("protectedReads")) is not int
            or value["protectedReads"] != 2
            or type(value.get("nativeCreations")) is not int
            or value["nativeCreations"] != 1
            or not isinstance(value.get("captures"), list)
            or len(value["captures"]) != 1
            or value.get("profile") != PROFILE
        ):
            raise RuntimeError("Signer result lacks exact synthetic custody evidence")

    def android_bytes(self, name, maximum, missing_ok=False):
        remote = f"{self.android_exchange}/{name}"
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + ["exec-out", "run-as", SIGNER_PACKAGE, "cat", remote],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
        )
        if result.returncode:
            if missing_ok and b"No such file" in result.stderr:
                return None
            raise RuntimeError(f"Android signer did not expose {name}")
        if not 0 < len(result.stdout) <= maximum:
            raise RuntimeError(f"Android signer file is outside bounds: {name}")
        return result.stdout

    def android_json(self, name, maximum=96 * 1024, missing_ok=False):
        data = self.android_bytes(name, maximum, missing_ok)
        if data is None:
            return None
        value = json.loads(data)
        if not isinstance(value, dict):
            raise RuntimeError("Android signer handoff is not an object")
        return value

    def require_android_absent(self, name):
        remote = f"{self.android_exchange}/{name}"
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + [
                "shell",
                "run-as",
                SIGNER_PACKAGE,
                "sh",
                "-c",
                f"test ! -e '{remote}' && test ! -L '{remote}'",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
        )
        if result.returncode:
            raise RuntimeError(f"Android signer retained {name}")

    def wait_android(self, name, children=(), state=None, timeout=180):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = self.android_json(name, missing_ok=True)
            if value is not None:
                if state is None or value.get("state") == state:
                    return value
                if str(value.get("state", "")).endswith("rejected"):
                    raise RuntimeError("Android signer rejected the two-app handoff")
            self.require_running(children, name if state is None else state)
            time.sleep(0.1)
        raise RuntimeError(f"Android signer did not publish {state or name}")

    def write_android(self, name, data, deadline=None):
        if deadline is not None and time.monotonic() >= deadline:
            raise RuntimeError("The request screenshot handoff exceeded 20 seconds")
        remote = f"{self.android_exchange}/{name}"
        temporary = f"{remote}.pending"
        script = (
            "set -eu; umask 077; "
            f"test ! -e '{remote}'; test ! -L '{remote}'; "
            f"test ! -e '{temporary}'; test ! -L '{temporary}'; "
            f"cat > '{temporary}'; chmod 600 '{temporary}'; "
            f"mv '{temporary}' '{remote}'"
        )
        timeout = 10 if deadline is None else max(0.1, deadline - time.monotonic())
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + ["exec-out", "run-as", SIGNER_PACKAGE, "sh", "-c", script],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
        if result.returncode:
            raise RuntimeError(f"Failed to atomically stage Android {name}")

    def android_screenshot(self, destination, deadline):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError("Android response capture left no handoff time")
        result = subprocess.run(
            [str(item) for item in self.adb_target] + ["exec-out", "screencap", "-p"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=remaining,
        )
        if result.returncode or not result.stdout.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Android response screenshot failed")
        if not 0 < len(result.stdout) <= 16 * 1024 * 1024:
            raise RuntimeError("Android response screenshot is outside bounds")
        atomic_bytes(destination, result.stdout)

    def capture_companion_request_cycle(self, expected_frames, deadline):
        if (
            not isinstance(expected_frames, list)
            or not 1 <= len(expected_frames) <= 128
            or any(
                not isinstance(frame, str)
                or len(frame) not in range(1, 4097)
                or re.fullmatch(r"ur:bytes/(?:[0-9]+-[0-9]+/)?[a-z]+", frame) is None
                for frame in expected_frames
            )
            or len(set(expected_frames)) != len(expected_frames)
        ):
            raise RuntimeError("Companion request cycle is invalid")
        observed = []
        attempt = 0
        while set(observed) != set(expected_frames):
            if time.monotonic() >= deadline:
                raise RuntimeError("Actual companion QR cycle was not fully observed")
            attempt += 1
            screenshot = self.output / f"companion-request-{attempt:03}.png"
            decoded = self.output / f"request-decoded-{attempt:03}.json"
            self.run_before(
                f"request-screenshot-{attempt:03}",
                ["xcrun", "simctl", "io", self.online, "screenshot", screenshot],
                deadline,
            )
            self.run_before(
                f"request-pixel-decode-{attempt:03}",
                [self.output / "qr-decoder", screenshot, decoded],
                deadline,
            )
            value = read_json(decoded)
            frames = value.get("frames")
            if not isinstance(frames, list) or len(frames) != 1:
                raise RuntimeError("Actual companion screenshot did not contain one QR frame")
            frame = frames[0]
            if frame not in expected_frames:
                raise RuntimeError("Actual companion QR differs from its native cycle")
            if frame not in observed:
                observed.append(frame)
            time.sleep(0.08)
        atomic_json(
            self.output / "request-pixel-cycle.json",
            {
                "synthetic": True,
                "source": "actual-companion-qr-pixels",
                "frames": observed,
            },
        )
        return observed

    def source(self):
        support = runpy.run_path(
            str(self.companion / "scripts/e2e/offline_pairing_runner_support.py")
        )
        signer = runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))
        return {
            "companion": support["source_tree"](self.companion),
            "signerHead": self.capture(["git", "rev-parse", "HEAD"]),
            "signerInputs": signer["source_identity"](),
            "runnerSha256": digest(Path(__file__)),
            "decoderSha256": digest(ROOT / "scripts/decode-qr-screenshot.swift"),
        }

    def build(self):
        devices = json.loads(
            self.capture(
                ["xcrun", "simctl", "list", "devices", "available", "--json"]
            )
        )
        matches = [
            device
            for group in devices["devices"].values()
            for device in group
            if device["udid"] == self.online
        ]
        if len(matches) != 1:
            raise RuntimeError("Owned companion simulator is unavailable")
        if matches[0]["state"] == "Shutdown":
            self.run(
                "boot-companion",
                ["xcrun", "simctl", "boot", self.online],
                timeout=60,
            )
        self.run(
            "bootstatus-companion",
            ["xcrun", "simctl", "bootstatus", self.online, "-b"],
            timeout=180,
        )
        avd = self.capture(self.adb_target + ["emu", "avd", "name"]).splitlines()
        if not avd or avd[0].strip() != self.avd:
            raise RuntimeError("Emulator AVD does not match the task-owned resource")
        if self.capture(self.adb_target + ["shell", "getprop", "ro.kernel.qemu"]) != "1":
            raise RuntimeError("Signer target is not an Android emulator")
        if (
            self.capture(
                self.adb_target
                + ["shell", "settings", "get", "global", "airplane_mode_on"]
            )
            != "1"
        ):
            raise RuntimeError("Prepare the signer emulator in airplane mode")

        self.run(
            "decoder-build",
            [
                "xcrun",
                "swiftc",
                ROOT / "scripts/decode-qr-screenshot.swift",
                "-o",
                self.output / "qr-decoder",
            ],
        )
        self.run(
            "host-verifier-build",
            [
                "cargo", "build", "--locked", "--offline", "-p", "seal-test-host",
                "--bin", "seal-test-host",
                "--bin", "verify_captured_multiple_recipient_response",
            ],
        )
        self.host_verifier = ROOT / "target/debug/seal-test-host"
        self.profile_verifier = (
            ROOT / "target/debug/verify_captured_multiple_recipient_response"
        )
        if not self.host_verifier.is_file() or not self.profile_verifier.is_file():
            raise RuntimeError("Prebuilt response verifier is missing")
        self.fixture_cache = prepare_companion_cache(
            self.companion, ROOT / "artifacts/vizor-integration-target",
            self.environment, FIXTURE_TEST, self.run,
        )
        self.report["fixtureCache"] = self.fixture_cache.receipt()

        gradle = gradle_wrapper()
        self.run(
            "signer-build",
            [
                gradle,
                "-PsealNativeE2e=true",
                ":app:assembleE2e",
                ":app:assembleE2eAndroidTest",
            ],
            cwd=ROOT / "app/android",
        )
        self.signer_apks = [
            (
                ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
                SIGNER_PACKAGE,
                "installed-signer.apk",
            ),
            (
                ROOT
                / "app/build/app/outputs/apk/androidTest/e2e/"
                "app-e2e-androidTest.apk",
                SIGNER_TEST_PACKAGE,
                "installed-signer-test.apk",
            ),
        ]
        self.expected_apks = []
        for apk, package, evidence in self.signer_apks:
            badging = self.capture([self.aapt, "dump", "badging", apk])
            if re.search(
                rf"^package: name='{re.escape(package)}'", badging, re.MULTILINE
            ) is None:
                raise RuntimeError("Android APK package escaped the isolated lane")
            self.expected_apks.append(
                {"package": package, "sha256": digest(apk), "evidence": evidence}
            )

        configuration = self.output / "companion.xcconfig"
        configuration.write_text(
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS[config=Debug]"
            "[sdk=iphonesimulator*] = $(inherited) DEBUG "
            "VIZOR_OFFLINE_PAIRING_ACCEPTANCE\n"
            f"VIZOR_OFFLINE_PAIRING_TEST_NAMESPACE = {self.namespace}\n"
        )
        self.companion_environment = dict(
            self.environment, XCODE_XCCONFIG_FILE=str(configuration)
        )
        self.defines = [
            "VIZOR_FORM_FACTOR=mobile",
            "VIZOR_OFFLINE_MULTIPLE_RECIPIENT_ACCEPTANCE=true",
            "VIZOR_OFFLINE_PAIRING_ACCEPTANCE=true",
            "ZCASH_DEFAULT_NETWORK=test",
            "ZCASH_E2E_LIGHTWALLETD_URL=http://127.0.0.1:1",
            "VIZOR_OFFLINE_PAIRING_TEST_NAMESPACE=" + self.namespace,
            "VIZOR_OFFLINE_PAIRING_BUNDLE=" + COMPANION_BUNDLE,
            "VIZOR_OFFLINE_PAIRING_SIMULATOR=" + self.online,
        ]
        self.run(
            "companion-build",
            [
                "fvm",
                "flutter",
                "build",
                "ios",
                "--simulator",
                "--debug",
                "--no-pub",
                "--target=integration_test/offline_multiple_recipient_send_test.dart",
                *["--dart-define=" + item for item in self.defines],
            ],
            cwd=self.companion,
            environment=self.companion_environment,
        )
        self.report["hostVerifierSha256"] = digest(self.host_verifier)
        self.report["profileVerifierSha256"] = digest(self.profile_verifier)
        self.report["gradle"] = {"path": str(gradle), "sha256": digest(gradle)}

    def install_signer(self):
        installed = []
        for (apk, package, _), expected in zip(self.signer_apks, self.expected_apks):
            self.run(
                "install-" + package.rsplit(".", 1)[-1],
                self.adb_target + ["install", "-r", apk],
                timeout=90,
            )
            paths = self.capture(
                self.adb_target + ["shell", "pm", "path", package]
            ).splitlines()
            if (
                len(paths) != 1
                or re.fullmatch(
                    r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]
                )
                is None
            ):
                raise RuntimeError("Installed signer package has no unique base APK")
            remote = paths[0].removeprefix("package:")
            evidence = self.output / expected["evidence"]
            self.run(
                "pull-" + package.rsplit(".", 1)[-1],
                self.adb_target + ["pull", remote, evidence],
                timeout=90,
            )
            if digest(evidence) != expected["sha256"]:
                raise RuntimeError("Installed signer APK differs from the selected build")
            installed.append({**expected, "remotePath": remote})
        self.run(
            "grant-signer-camera",
            self.adb_target
            + ["shell", "pm", "grant", SIGNER_PACKAGE, "android.permission.CAMERA"],
        )
        self.report["signerArtifacts"] = installed

    def assert_signer_identity(self):
        for item in self.report["signerArtifacts"]:
            paths = self.capture(
                self.adb_target + ["shell", "pm", "path", item["package"]]
            ).splitlines()
            remote_hash = self.capture(
                self.adb_target + ["shell", "sha256sum", item["remotePath"]]
            ).split()
            evidence = self.output / item["evidence"]
            if (
                paths != ["package:" + item["remotePath"]]
                or not remote_hash
                or remote_hash[0] != item["sha256"]
                or digest(evidence) != item["sha256"]
            ):
                raise RuntimeError("Installed signer APK identity changed")

    def execute(self):
        initial_source = self.source()
        self.report["source"] = initial_source
        self.save()
        self.build()
        if self.source() != initial_source:
            raise RuntimeError("Source changed during two-app build")
        self.install_signer()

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
        recipients = fixture.get("recipients")
        recipient_total = fixture.get("send_amount_zatoshi")
        fee = fixture.get("expected_fee_zatoshi")
        if (
            fixture.get("synthetic_only") is not True
            or fixture.get("acceptance_evidence") is not False
            or fixture.get("profile") != PROFILE
            or re.fullmatch(
                r"http://127\.0\.0\.1:[0-9]+", fixture.get("lightwalletd_url", "")
            )
            is None
            or fixture.get("account_commitment")
            != "275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44"
            or not isinstance(recipients, list)
            or len(recipients) not in range(2, 5)
            or any(not isinstance(item, dict) for item in recipients)
            or [item.get("index") for item in recipients] != list(range(len(recipients)))
            or any(
                not isinstance(item, dict)
                or set(item) != {"index", "address", "amount_zatoshi", "memo_hex"}
                or not isinstance(item["address"], str)
                or type(item["amount_zatoshi"]) is not int
                or item["amount_zatoshi"] <= 0
                or not isinstance(item["memo_hex"], str)
                or re.fullmatch(r"[0-9a-f]*", item["memo_hex"]) is None
                or len(item["memo_hex"]) > 1024
                or len(item["memo_hex"]) % 2 != 0
                for item in recipients
            )
            or type(recipient_total) is not int
            or recipient_total != sum(item["amount_zatoshi"] for item in recipients)
            or type(fee) is not int
            or fee <= 0
            or fixture.get("input_value_zatoshi") != 1_000_000
            or recipient_total + fee >= fixture["input_value_zatoshi"]
            or fixture["files"]["wallet.db"] != digest(fixture_root / "wallet.db")
            or fixture["files"]["account-export.cbor"]
            != digest(fixture_root / "account-export.cbor")
        ):
            raise RuntimeError("Unexpected public account fixture")

        companion = self.start(
            "companion-test",
            [
                "fvm",
                "flutter",
                "test",
                "--no-pub",
                "--no-uninstall",
                "integration_test/offline_multiple_recipient_send_test.dart",
                "-d",
                self.online,
                "--reporter=expanded",
                "--tags",
                "mobile",
                "--run-skipped",
                *["--dart-define=" + item for item in self.defines],
            ],
            cwd=self.companion,
            environment=self.companion_environment,
        )
        signer = self.start(
            "signer-test",
            self.adb_target
            + [
                "shell",
                "am",
                "instrument",
                "-r",
                "-w",
                "-e",
                "lane",
                "two-app",
                "-e",
                "namespace",
                self.namespace,
                "-e",
                "profile",
                PROFILE,
                SIGNER_INSTRUMENTATION,
            ],
        )

        deadline = time.monotonic() + 180
        while True:
            try:
                online_data = self.app_container(
                    self.online, COMPANION_BUNDLE, "data"
                )
                ready_paths = list(
                    online_data.glob(
                        "Library/Application Support/**/companion-input-ready.json"
                    )
                )
                ready_paths = [
                    path for path in ready_paths if path.parent.name == self.namespace
                ]
                if len(ready_paths) == 1:
                    break
            except subprocess.CalledProcessError:
                pass
            self.require_running([companion, signer], "companion input directory")
            if time.monotonic() >= deadline:
                raise RuntimeError("Companion did not publish its owned input directory")
            time.sleep(0.2)
        online_ready = read_json(ready_paths[0])
        self.envelope(online_ready, "vizor.offline-multiple-recipient-input-ready.v1")
        exchange = ready_paths[0].parent
        if (
            online_ready.get("bundle") != COMPANION_BUNDLE
            or online_ready.get("simulator") != self.online
            or online_ready.get("supportDirectory") != str(exchange)
        ):
            raise RuntimeError("Companion identity differs from the owned simulator")
        for key, filename in [
            ("walletDbDestination", "wallet.db"),
            ("fixtureManifestDestination", "fixture-manifest.json"),
            ("fixtureReadyGate", "fixture-ready.json"),
            ("signerReadyGate", "signer-ready.json"),
            ("requestStagedGate", "request-staged.json"),
            ("responseFramesDestination", "response-frames.json"),
            ("checkpointReadyGate", "checkpoint-ready.json"),
            ("checkpointCapturedGate", "checkpoint-captured.json"),
        ]:
            if online_ready[key] != str(exchange / filename):
                raise RuntimeError("Companion handoff escaped its owned namespace")
        atomic_bytes(exchange / "wallet.db", (fixture_root / "wallet.db").read_bytes())
        atomic_bytes(exchange / "fixture-manifest.json", fixture_manifest.read_bytes())
        atomic_json(
            exchange / "fixture-ready.json",
            {
                "schema": "vizor.offline-multiple-recipient-fixture-ready.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "walletDbSha256": digest(fixture_root / "wallet.db"),
                "fixtureManifestSha256": digest(fixture_manifest),
            },
        )

        ready = self.wait_android("signer-ready.json", [signer, companion])
        self.envelope(ready, "vizor.offline-multiple-recipient-signer-ready.v1")
        atomic_json(exchange / "signer-ready.json", ready)
        request = self.wait_file(exchange / "request.json", [signer, companion], timeout=90)
        self.envelope(request, "vizor.offline-multiple-recipient-request.v1")
        request_deadline = time.monotonic() + 19
        self.capture_companion_request_cycle(request.get("frames"), request_deadline)
        request_bytes = (exchange / "request.json").read_bytes()
        self.write_android("request.json", request_bytes, request_deadline)
        atomic_json(
            exchange / "request-staged.json",
            {
                "schema": "vizor.offline-multiple-recipient-request-staged.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "requestSha256": hashlib.sha256(request_bytes).hexdigest(),
            },
        )
        if time.monotonic() >= request_deadline:
            raise RuntimeError("The request screenshot handoff exceeded 20 seconds")
        receipt_deadline = time.monotonic() + 113

        signed = self.wait_android(
            "result.json", [signer, companion], state="signed_response", timeout=90
        )
        self.signer_result(signed)
        handoff_deadline = time.monotonic() + 118
        response = self.android_bytes("native-response.cbor", 1536)
        response_hash = hashlib.sha256(response).hexdigest()
        native = signed.get("nativeResponse", {})
        if native.get("sha256") != response_hash or native.get("bytes") != len(response):
            raise RuntimeError("Signer result does not bind the fresh native response")
        atomic_bytes(self.output / "response.cbor", response)
        self.android_screenshot(self.output / "signer-response.png", handoff_deadline)
        self.run(
            "response-pixel-decode",
            [
                self.output / "qr-decoder",
                self.output / "signer-response.png",
                self.output / "response-decoded.json",
            ],
            timeout=max(0.1, handoff_deadline - time.monotonic()),
        )
        if digest(self.host_verifier) != self.report["hostVerifierSha256"]:
            raise RuntimeError("Prebuilt response verifier identity changed")
        self.run(
            "response-cbor-verify",
            [
                self.host_verifier,
                "verify-response-transport",
                self.output / "response-decoded.json",
                self.output / "response.cbor",
            ],
            timeout=max(0.1, handoff_deadline - time.monotonic()),
        )
        frames = read_json(self.output / "response-decoded.json")["frames"]
        atomic_json(
            exchange / "response-frames.json",
            {
                "schema": "vizor.offline-multiple-recipient-response.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "source": "actual-signer-qr-pixels",
                "responseSha256": response_hash,
                "screenshotSha256": digest(self.output / "signer-response.png"),
                "frames": frames,
            },
        )
        checkpoint_timeout = min(receipt_deadline, handoff_deadline) - time.monotonic()
        if checkpoint_timeout <= 0:
            raise RuntimeError("Response verification exceeded the checkpoint deadline")
        checkpoint = self.wait_file(
            exchange / "checkpoint-ready.json",
            [signer, companion],
            timeout=checkpoint_timeout,
        )
        self.envelope(
            checkpoint,
            "vizor.offline-multiple-recipient-checkpoint-ready.v1",
        )
        operation_uuid = checkpoint.get("operationUuid")
        if (
            not isinstance(operation_uuid, str)
            or re.fullmatch(
                r"[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}",
                operation_uuid,
            ) is None
            or checkpoint.get("dbPath") != str(exchange / "wallet.db")
        ):
            raise RuntimeError("Checkpoint evidence escaped the exact operation or DB")
        connection = sqlite3.connect(
            f"file:{exchange / 'wallet.db'}?mode=ro", uri=True, timeout=5
        )
        try:
            connection.execute("PRAGMA query_only=ON")
            rows = connection.execute(
                "SELECT proof_pczt, signature_pczt, state, status FROM "
                "vizor_ledger_signed_operations WHERE network='test' AND operation_id=? "
                "AND signer_family='offline' AND kind='send'",
                (operation_uuid,),
            ).fetchall()
        finally:
            connection.close()
        if (
            len(rows) != 1
            or rows[0][2] != "signed_pending_broadcast"
            or rows[0][3] is not None
        ):
            raise RuntimeError("Checkpoint row is absent, duplicated or already submitted")
        proof_pczt, signature_pczt = rows[0][0], rows[0][1]
        if not isinstance(proof_pczt, bytes) or not isinstance(signature_pczt, bytes):
            raise RuntimeError("Checkpoint PCZT columns are not exact blobs")
        atomic_bytes(self.output / "proof-pczt-batch.bin", proof_pczt)
        atomic_bytes(self.output / "signature-pczt-batch.bin", signature_pczt)
        if digest(self.profile_verifier) != self.report["profileVerifierSha256"]:
            raise RuntimeError("Profile verifier identity changed")
        self.run(
            "original-pczt-response-verify",
            [
                self.profile_verifier,
                fixture_root / "account-export.cbor",
                exchange / "request.json",
                self.output / "proof-pczt-batch.bin",
                self.output / "response.cbor",
            ],
            timeout=max(0.1, handoff_deadline - time.monotonic()),
        )
        verification = json.loads(
            (self.output / "original-pczt-response-verify.log").read_text()
        )
        if (
            verification.get("profile") != PROFILE
            or verification.get("recipientCount") != len(recipients)
            or verification.get("recipientTotalZat") != recipient_total
            or verification.get("feeZat") != fee
            or verification.get("totalDebitZat") != recipient_total + fee
        ):
            raise RuntimeError("Original-PCZT verification differs from fixture economics")
        atomic_json(
            exchange / "checkpoint-captured.json",
            {
                "schema": "vizor.offline-multiple-recipient-checkpoint-captured.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "operationUuid": operation_uuid,
                "proofPcztSha256": hashlib.sha256(proof_pczt).hexdigest(),
                "signaturePcztSha256": hashlib.sha256(signature_pczt).hexdigest(),
                "responseSha256": response_hash,
            },
        )
        receipt_timeout = min(receipt_deadline, handoff_deadline) - time.monotonic()
        if receipt_timeout <= 0:
            raise RuntimeError("Response verification exceeded the receipt deadline")
        receipt = self.wait_file(
            exchange / "receipt.json",
            [signer, companion],
            timeout=receipt_timeout,
        )
        self.envelope(receipt, "vizor.offline-multiple-recipient-receipt.v1")
        if (
            receipt.get("status") != "broadcasted"
            or receipt.get("operationUuid") != operation_uuid
            or receipt.get("recipientCount") != len(recipients)
            or receipt.get("responseSha256") != response_hash
            or receipt.get("txid") != verification["txid"]
            or receipt.get("lightwalletdUrl") != fixture["lightwalletd_url"]
            or any(
                receipt.get(key) is not True
                for key in [
                    "nativeHistoryObserved",
                    "outboxAbsentAfterAck",
                    "transientOwnerRetired",
                ]
            )
        ):
            raise RuntimeError("Companion did not adopt and ACK the signed transaction")
        self.write_android(
            "handoff-complete.json",
            (
                json.dumps(
                    {
                        "schema": "vizor.offline-multiple-recipient-handoff-complete.v1",
                        "syntheticOnly": True,
                        "namespace": self.namespace,
                        "profile": PROFILE,
                        "responseSha256": response_hash,
                    },
                    sort_keys=True,
                )
                + "\n"
            ).encode(),
            handoff_deadline,
        )

        if signer.wait(timeout=30):
            raise RuntimeError("Android signer instrumentation failed")
        if companion.wait(timeout=90):
            raise RuntimeError("Companion integration test failed")
        signer_log = (self.output / "signer-test.log").read_text()
        if re.search(r"^INSTRUMENTATION_CODE: -1\s*$", signer_log, re.MULTILINE) is None:
            raise RuntimeError("Android signer did not complete instrumentation")
        if (
            re.search(
                rf"^INSTRUMENTATION_RESULT: twoAppNamespace={self.namespace}\s*$",
                signer_log,
                re.MULTILINE,
            )
            is None
            or re.search(
                rf"^INSTRUMENTATION_RESULT: twoAppResponseSha256={response_hash}\s*$",
                signer_log,
                re.MULTILINE,
            )
            is None
            or re.search(
                rf"^INSTRUMENTATION_RESULT: twoAppProfile={PROFILE}\s*$",
                signer_log,
                re.MULTILINE,
            )
            is None
            or re.search(
                r"^INSTRUMENTATION_RESULT: twoAppComplete=true\s*$",
                signer_log,
                re.MULTILINE,
            )
            is None
        ):
            raise RuntimeError("Android signer completion evidence is incomplete")
        completed = self.android_json("result.json")
        self.signer_result(completed)
        if completed.get("state") != "complete":
            raise RuntimeError("Signer cleanup did not return to locked Home")
        self.require_android_absent("native-response.cbor")

        atomic_bytes(self.fixture_stop, b"stop\n")
        if host.wait(timeout=15):
            raise RuntimeError("Fixture host failed")
        self.fixture_cache.verify_unchanged()
        self.report["fixtureCache"]["verifiedUnchangedAfterExit"] = True
        rpc_report = read_json(fixture_root / "report.json")
        if (
            rpc_report["unexpected_requests"]
            or rpc_report["request_counts"]["send_transaction"] != 1
        ):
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
            raise RuntimeError("Broadcast bytes differ from the adopted canonical txid")
        if "All tests passed!" not in (
            self.output / "companion-test.log"
        ).read_text():
            raise RuntimeError("Companion integration test did not pass")
        self.assert_signer_identity()
        if digest(self.host_verifier) != self.report["hostVerifierSha256"]:
            raise RuntimeError("Prebuilt response verifier identity changed")
        if digest(self.profile_verifier) != self.report["profileVerifierSha256"]:
            raise RuntimeError("Profile verifier identity changed")
        if self.source() != initial_source:
            raise RuntimeError("Source changed during actual application execution")
        self.report.update(
            status="pass",
            companionReceipt=receipt,
            signerReceipt=completed,
            fixtureRpc=rpc_report,
            responseSha256=response_hash,
            originalPcztVerification=verification,
            signerScreenshotSha256=digest(self.output / "signer-response.png"),
            companionRequestCycleSha256=digest(
                self.output / "request-pixel-cycle.json"
            ),
        )
        self.save()

    def close(self):
        cleanup_errors = []
        try:
            if self.fixture_stop and not self.fixture_stop.exists():
                atomic_bytes(self.fixture_stop, b"stop\n")
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            cleanup_errors.append(f"fixture stop cleanup failed: {error}")
        for name, child, stream in self.children:
            try:
                if child.poll() is None:
                    try:
                        child.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        child.terminate()
                        child.wait(timeout=10)
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                cleanup_errors.append(f"{name} process cleanup failed: {error}")
            try:
                stream.close()
            except OSError as error:
                cleanup_errors.append(f"{name} log cleanup failed: {error}")
            self.report.setdefault("processes", []).append(
                {"name": name, "pid": child.pid, "exitCode": child.returncode}
            )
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
            if self.report.get("status") == "pass":
                message = "; ".join(cleanup_errors)
                self.report.update(status="fail", error=message)
                self.save()
                raise RuntimeError(message)
        self.save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--companion",
        type=Path,
        default=Path("/Users/rowan/keplr-workspace/vizor-wallet-offline-local"),
    )
    parser.add_argument("--resources", type=Path, default=DEFAULT_RESOURCES)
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
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Multiple-recipient two-app E2E failed: {error}", file=sys.stderr)
        sys.exit(1)
