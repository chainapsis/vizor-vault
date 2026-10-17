#!/usr/bin/env python3
"""Run the Android signer against the isolated iOS Vizor companion."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shlex
import shutil
import stat
import subprocess
import sys
import time
import zipfile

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
    "export_public_wallet_and_serve_loopback_lightwalletd"
)
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
DEFAULT_RESOURCES = Path(
    "/Users/rowan/keplr-workspace/vizor-offline-wallet-poc/"
    "artifacts/platform-test-resources.json"
)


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


def require_apk_package(badging: str, expected: str) -> None:
    matches = re.findall(r"^package: name='([^']+)'", badging, re.MULTILINE)
    if matches != [expected]:
        raise RuntimeError("Android APK package differs from the isolated lane")


def require_unique_base_apk(pm_path: str) -> str:
    paths = pm_path.splitlines()
    if (
        len(paths) != 1
        or re.fullmatch(
            r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]
        ) is None
    ):
        raise RuntimeError("Installed signer package has no unique base APK")
    return paths[0].removeprefix("package:")


def require_file_hash(path: Path, expected: str, label: str) -> None:
    if not path.is_file() or digest(path) != expected:
        raise RuntimeError(f"{label} identity changed")


class Run:
    def __init__(self, args):
        self.companion = args.companion.resolve()
        self.namespace = secrets.token_hex(8)
        self.output = args.output or (
            ROOT / "artifacts/two-app-android-signer" / ("run-" + self.namespace)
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
            "schema": "vizor.two-app-android-signer-e2e.v1",
            "status": "incomplete",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "signerEmulator": self.signer,
            "companionSimulator": self.online,
            "commands": [],
            "scope": "native-app-ordinary-qr-sign-verify-submit-adopt-ack",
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
                "-T",
                "run-as",
                SIGNER_PACKAGE,
                "sh",
                "-c",
                shlex.quote(f"test ! -e '{remote}' && test ! -L '{remote}'"),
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
            f"head -c {len(data)} > '{temporary}'; chmod 600 '{temporary}'; "
            f"mv '{temporary}' '{remote}'"
        )
        timeout = 10 if deadline is None else max(0.1, deadline - time.monotonic())
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + ["shell", "-T", "run-as", SIGNER_PACKAGE, "sh", "-c", shlex.quote(script)],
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
            ["cargo", "build", "--locked", "--offline", "-p", "seal-test-host"],
        )
        self.host_verifier = ROOT / "target/debug/seal-test-host"
        if not self.host_verifier.is_file():
            raise RuntimeError("Prebuilt response verifier is missing")
        self.fixture_cache = prepare_companion_cache(
            self.companion, ROOT / "artifacts/vizor-integration-target",
            self.environment, FIXTURE_TEST, self.run,
        )
        self.report["fixtureCache"] = self.fixture_cache.receipt()

        self.run(
            "signer-build",
            [
                "./gradlew",
                "-PsealNativeE2e=true",
                "assembleE2e",
                "assembleE2eAndroidTest",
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
            "VIZOR_OFFLINE_ORDINARY_ACCEPTANCE=true",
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
                "--target=integration_test/offline_ordinary_send_test.dart",
                *["--dart-define=" + item for item in self.defines],
            ],
            cwd=self.companion,
            environment=self.companion_environment,
        )
        self.report["hostVerifierSha256"] = digest(self.host_verifier)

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
        if (
            fixture.get("synthetic_only") is not True
            or fixture.get("acceptance_evidence") is not False
            or re.fullmatch(
                r"http://127\.0\.0\.1:[0-9]+", fixture.get("lightwalletd_url", "")
            )
            is None
            or fixture.get("account_commitment")
            != "275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44"
            or fixture["files"]["wallet.db"] != digest(fixture_root / "wallet.db")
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
                "integration_test/offline_ordinary_send_test.dart",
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
        self.envelope(online_ready, "vizor.offline-ordinary-input-ready.v1")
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
        ]:
            if online_ready[key] != str(exchange / filename):
                raise RuntimeError("Companion handoff escaped its owned namespace")
        atomic_bytes(exchange / "wallet.db", (fixture_root / "wallet.db").read_bytes())
        atomic_bytes(exchange / "fixture-manifest.json", fixture_manifest.read_bytes())
        atomic_json(
            exchange / "fixture-ready.json",
            {
                "schema": "vizor.offline-ordinary-fixture-ready.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "walletDbSha256": digest(fixture_root / "wallet.db"),
                "fixtureManifestSha256": digest(fixture_manifest),
            },
        )

        ready = self.wait_android("signer-ready.json", [signer, companion])
        self.envelope(ready, "vizor.offline-ordinary-signer-ready.v1")
        atomic_json(exchange / "signer-ready.json", ready)
        request = self.wait_file(exchange / "request.json", [signer, companion], timeout=90)
        self.envelope(request, "vizor.offline-ordinary-request.v1")
        request_deadline = time.monotonic() + 19
        self.run_before(
            "request-screenshot",
            [
                "xcrun",
                "simctl",
                "io",
                self.online,
                "screenshot",
                self.output / "companion-request.png",
            ],
            request_deadline,
        )
        self.run_before(
            "request-pixel-decode",
            [
                self.output / "qr-decoder",
                self.output / "companion-request.png",
                self.output / "request-decoded.json",
            ],
            request_deadline,
        )
        decoded_request = read_json(self.output / "request-decoded.json")
        if decoded_request.get("frames", [None])[0] not in request["frames"]:
            raise RuntimeError("Actual companion QR differs from its native cycle")
        request_bytes = (exchange / "request.json").read_bytes()
        self.write_android("request.json", request_bytes, request_deadline)
        atomic_json(
            exchange / "request-staged.json",
            {
                "schema": "vizor.offline-ordinary-request-staged.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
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
                "schema": "vizor.offline-ordinary-response.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "source": "signer-qr-screenshot",
                "responseSha256": response_hash,
                "screenshotSha256": digest(self.output / "signer-response.png"),
                "frames": frames,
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
        self.envelope(receipt, "vizor.offline-ordinary-receipt.v1")
        if (
            receipt.get("status") != "broadcasted"
            or receipt.get("responseSha256") != response_hash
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
                        "schema": "vizor.offline-ordinary-handoff-complete.v1",
                        "syntheticOnly": True,
                        "namespace": self.namespace,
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


class SharedSpendRun:
    """Build and run the isolated Android shared-spend instrumentation lane."""

    def __init__(self, args):
        self.native_producer_profiles = getattr(args, "native_producer_profiles", False)
        self.namespace = secrets.token_hex(8)
        self.output = (args.output or (
            ROOT / "artifacts/android-shared-spend-e2e" / ("run-" + self.namespace)
        )).absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.resources = read_json(args.resources)
        if self.resources.get("owner") != OWNER:
            raise RuntimeError("Test resources belong to another task")
        android = self.resources["android_emulator"]
        self.serial = f"emulator-{android['port']}"
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        self.android_sdk, _, self.aapt, _ = inspection["find_build_tools"]()
        self.adb = self.android_sdk / "platform-tools/adb"
        self.adb_target = [self.adb, "-s", self.serial]
        self.environment = dict(
            os.environ,
            RUSTUP_TOOLCHAIN="1.95.0",
            CARGO_NET_OFFLINE="true",
            CARGO_TARGET_DIR=str(ROOT / "target"),
        )
        self.report = {
            "schema": "seal.android-shared-spend-run.v1",
            "status": "incomplete",
            "syntheticOnly": ["vault custody", "authentication", "decoded camera frames"],
            "emulator": self.serial,
            "commands": [],
        }

    def save(self):
        temporary = self.output / "report.pending.json"
        temporary.write_text(json.dumps(self.report, indent=2) + "\n")
        temporary.replace(self.output / "report.json")

    def run(self, name, command, cwd=ROOT, timeout=900, capture=False):
        print(name, flush=True)
        result = subprocess.run(
            [str(item) for item in command], cwd=cwd, env=self.environment,
            capture_output=True, text=True, timeout=timeout,
        )
        log = self.output / (name + ".log")
        log.write_text(result.stdout + result.stderr)
        self.report["commands"].append({
            "name": name, "exitCode": result.returncode, "logSha256": digest(log),
        })
        self.save()
        if result.returncode:
            raise RuntimeError(f"{name} failed; see its local log")
        return result.stdout if capture else ""

    @staticmethod
    def source_identity():
        paths = []
        generated_library = ROOT / "app/android/app/src/main/jniLibs/arm64-v8a/libseal_mobile.so"
        for name in (
            "app/android/app/src/main", "app/android/app/src/e2e",
            "app/android/app/src/nativeE2eTest", "app/lib", "crates",
        ):
            paths.extend(path for path in (ROOT / name).rglob("*")
                         if path.is_file() and path != generated_library)
        paths.extend(path for path in (ROOT / "fixtures/native-vault-producer").rglob("*")
                     if path.is_file())
        paths.extend(ROOT / name for name in (
            "Cargo.toml", "Cargo.lock", "app/pubspec.yaml", "app/pubspec.lock",
            "app/android/app/build.gradle.kts", "fixtures/native-vault/request.cbor",
            "fixtures/native-vault/request-frames.json",
            "scripts/two-app-android-signer-e2e.py",
            "scripts/verify-shared-route-app-e2e.py",
            "scripts/verify-response-qr.py", "scripts/decode-qr-raster.swift",
        ))
        return {str(path.relative_to(ROOT)): digest(path) for path in sorted(set(paths))}

    @staticmethod
    def hex_bytes(value, name, maximum):
        if not isinstance(value, str) or len(value) % 2 or len(value) > maximum * 2:
            raise RuntimeError(f"Invalid {name} hex evidence")
        try:
            data = bytes.fromhex(value)
        except ValueError as error:
            raise RuntimeError(f"Invalid {name} hex evidence") from error
        if not data:
            raise RuntimeError(f"Empty {name} evidence")
        return data

    def install_receipts(self, artifacts):
        receipts = []
        for package, apk, expected_hash, evidence_name in artifacts:
            badging = self.run(
                "inspect-" + package.rsplit(".", 1)[-1],
                [self.aapt, "dump", "badging", apk],
                capture=True,
            )
            require_apk_package(badging, package)
            self.run(
                "install-" + package.rsplit(".", 1)[-1],
                self.adb_target + ["install", str(apk)],
            )
            remote = require_unique_base_apk(self.run(
                "path-" + package.rsplit(".", 1)[-1],
                self.adb_target + ["shell", "pm", "path", package],
                capture=True,
            ))
            evidence = self.output / evidence_name
            self.run(
                "pull-" + package.rsplit(".", 1)[-1],
                self.adb_target + ["pull", remote, evidence],
                timeout=90,
            )
            require_file_hash(evidence, expected_hash, "Installed signer APK")
            receipts.append({
                "package": package,
                "remotePath": remote,
                "sha256": expected_hash,
                "evidence": evidence_name,
                "network": "testnet",
            })
            self.report["installedArtifacts"] = list(receipts)
            self.save()
        return receipts

    def assert_installed_receipts(self, receipts):
        for receipt in receipts:
            remote = require_unique_base_apk(self.run(
                "final-path-" + receipt["package"].rsplit(".", 1)[-1],
                self.adb_target + ["shell", "pm", "path", receipt["package"]],
                capture=True,
            ))
            if remote != receipt["remotePath"]:
                raise RuntimeError("Installed signer APK path changed")
            final = self.output / (receipt["evidence"] + ".final")
            self.run(
                "final-pull-" + receipt["package"].rsplit(".", 1)[-1],
                self.adb_target + ["pull", remote, final],
                timeout=90,
            )
            require_file_hash(final, receipt["sha256"], "Installed signer APK")
            require_file_hash(
                self.output / receipt["evidence"],
                receipt["sha256"],
                "Installed signer receipt",
            )

    @staticmethod
    def assert_local_artifacts(
        app_apk, app_hash, test_apk, test_hash,
        native_library, native_hash, stripped_library, stripped_hash,
    ):
        for path, expected, label in (
            (app_apk, app_hash, "Built app APK"),
            (test_apk, test_hash, "Built test APK"),
            (native_library, native_hash, "Native library"),
            (stripped_library, stripped_hash, "Stripped native library"),
        ):
            require_file_hash(path, expected, label)
        with zipfile.ZipFile(app_apk) as archive:
            packaged = hashlib.sha256(
                archive.read("lib/arm64-v8a/libseal_mobile.so")
            ).hexdigest()
        if packaged != stripped_hash:
            raise RuntimeError("Packaged native signer identity changed")

    @staticmethod
    def verify_evidence(evidence, expected_review):
        required = {
            "schema", "syntheticOnly", "captures", "cameraStops",
            "authenticationEvents", "protectedReads", "reviewPacketHex",
            "responseHex", "responseMatrices", "assistiveApproval",
            "viewingStatusBeforeScan", "beforeSlide", "afterSign",
            "failureAuthenticationEvents", "failureProtectedReads",
        }
        if (not isinstance(evidence, dict) or set(evidence) != required or
                evidence["schema"] != "seal.android-shared-spend-e2e.v2" or
                evidence["syntheticOnly"] is not True):
            raise RuntimeError("Invalid focused Android shared-spend evidence")
        if type(evidence["protectedReads"]) is not int or evidence["protectedReads"] != 1 \
                or evidence["assistiveApproval"] is not True:
            raise RuntimeError("Fresh protected reads or assistive approval are missing")
        captures = evidence["captures"]
        if not isinstance(captures, list) or len(captures) != 3:
            raise RuntimeError("Expected denial, background, and successful captures")
        handles = []
        for capture in captures:
            if set(capture) != {"handle", "responses"}:
                raise RuntimeError("Invalid shared-spend capture envelope")
            handle, responses = capture["handle"], capture["responses"]
            if (not isinstance(handle, str) or not re.fullmatch(r"[0-9a-f]{64}", handle) or
                    not isinstance(responses, list) or len(responses) != 6 or
                    responses[-1].get("status") != "sharedSpendAccepted" or
                    responses[-1].get("handle") != handle):
                raise RuntimeError("Shared-spend capture did not consume six frozen frames")
            handles.append(handle)
        if len(set(handles)) != 3:
            raise RuntimeError("Shared-spend owners reused a native handle")
        stops = evidence["cameraStops"]
        if (not isinstance(stops, list) or len(stops) != 3 or
                [item.get("handle") for item in stops] != handles or any(
                    set(item) != {"handle", "wasRunning", "confirmed"} or
                    item["wasRunning"] is not True or item["confirmed"] is not True
                    for item in stops)):
            raise RuntimeError("Camera stop was not acknowledged before native scan-ready")
        verify_transition = runpy.run_path(str(ROOT / "scripts/verify-shared-route-app-e2e.py"))["verify_viewing_transition"]
        verify_transition(evidence)
        if type(evidence["failureProtectedReads"]) is not int or evidence["failureProtectedReads"] != 2:
            raise RuntimeError("Denied/background signing must use two separate protected reads")
        expected_failures = [
            {"sequence": 1, "event": "presented"},
            {"sequence": 1, "event": "resolved", "source": "deny"},
            {"sequence": 2, "event": "presented"},
            {"sequence": 2, "event": "resolved", "source": "background"},
            {"sequence": 2, "event": "lateIgnored", "source": "delayedAllow"},
        ]
        if evidence["failureAuthenticationEvents"] != expected_failures:
            raise RuntimeError("Authentication denial/background/late-result ordering changed")
        if evidence["authenticationEvents"] != [
            {"sequence": 1, "event": "presented"},
            {"sequence": 1, "event": "resolved", "source": "allow"},
        ]:
            raise RuntimeError("Successful signing must use exactly one fresh authentication")
        packet = SharedSpendRun.hex_bytes(evidence["reviewPacketHex"], "review packet", 132 * 1024)
        if len(packet) <= 224:
            raise RuntimeError("Shared-spend review packet lacks its seven-field binding")
        try:
            review = json.loads(packet[224:])
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise RuntimeError("Shared-spend review packet is not canonical JSON evidence") from error
        if review != expected_review:
            raise RuntimeError("Native schema-2 review differs from the frozen fixture")
        binding = [packet[index:index + 32].hex() for index in range(0, 224, 32)]
        expected_binding = [handles[2]] + [expected_review[name] for name in (
            "request_id", "request_digest", "account_commitment", "review_hash",
            "effect_hash", "shielded_sighash",
        )]
        if binding != expected_binding:
            raise RuntimeError("Native binding identities differ from the schema-2 review")
        matrices = evidence["responseMatrices"]
        if (not isinstance(matrices, dict) or set(matrices) != {"version", "frames"} or
                matrices["version"] != 1 or not isinstance(matrices["frames"], list) or
                not 1 <= len(matrices["frames"]) <= 12):
            raise RuntimeError("Invalid native response matrix evidence")
        frames = matrices["frames"]
        for index, frame in enumerate(frames):
            if (not isinstance(frame, dict) or
                    set(frame) != {"index", "count", "size", "modules"} or
                    type(frame["index"]) is not int or type(frame["count"]) is not int or
                    frame["index"] != index or frame["count"] != len(frames)):
                raise RuntimeError("Invalid native response matrix geometry")
        return SharedSpendRun.hex_bytes(evidence["responseHex"], "response", 1536), matrices

    @staticmethod
    def verify_native_producer_evidence(evidence, profile):
        required = {
            "schema", "profile", "syntheticOnly", "captures", "cameraStops",
            "authenticationEvents", "protectedReads", "reviewPacketHex",
            "responseHex", "responseMatrices", "assistiveApproval",
            "responseHiddenOwnerCount", "proofAndFinalTransaction",
        }
        if (not isinstance(evidence, dict) or set(evidence) != required or
                evidence["schema"] != "seal.android-native-producer-spend-e2e.v1" or
                evidence["profile"] != profile or evidence["syntheticOnly"] != [
                    "vault custody", "authentication", "decoded camera frames",
                ]):
            raise RuntimeError("Invalid native-producer Android evidence")
        if (evidence["protectedReads"] != 2 or
                evidence["assistiveApproval"] is not True or
                evidence["responseHiddenOwnerCount"] != 0 or
                evidence["proofAndFinalTransaction"] !=
                "pending-proven-pczt-and-sapling-verification-keys"):
            raise RuntimeError("Protected review, finish, or response retirement evidence is missing")
        captures = evidence["captures"]
        if not isinstance(captures, list) or len(captures) != 1:
            raise RuntimeError("Expected one decoded-camera capture")
        capture = captures[0]
        if (set(capture) != {"handle", "responses"} or
                not re.fullmatch(r"[0-9a-f]{64}", capture["handle"]) or
                not capture["responses"] or
                capture["responses"][-1].get("status") != "sharedSpendAccepted" or
                capture["responses"][-1].get("handle") != capture["handle"]):
            raise RuntimeError("Native producer capture did not reach exact terminal preflight")
        stops = evidence["cameraStops"]
        if (not isinstance(stops, list) or len(stops) != 1 or
                stops[0] != {"handle": capture["handle"], "wasRunning": True, "confirmed": True}):
            raise RuntimeError("Native producer camera stop was not confirmed")
        if evidence["authenticationEvents"] != [
            {"sequence": 1, "event": "presented"},
            {"sequence": 1, "event": "resolved", "source": "allow"},
            {"sequence": 2, "event": "presented"},
            {"sequence": 2, "event": "resolved", "source": "allow"},
        ]:
            raise RuntimeError("Native producer review and finish were not freshly authenticated")
        packet = SharedSpendRun.hex_bytes(
            evidence["reviewPacketHex"], "native producer review packet", 132 * 1024,
        )
        if len(packet) <= 224:
            raise RuntimeError("Native producer review packet lacks its binding")
        review = json.loads(packet[224:])
        binding = [packet[index:index + 32].hex() for index in range(0, 224, 32)]
        expected_binding = [capture["handle"]] + [review[name] for name in (
            "request_id", "request_digest", "account_commitment", "review_hash",
            "effect_hash", "shielded_sighash",
        )]
        if binding != expected_binding:
            raise RuntimeError("Native producer review identities are not self-consistent")
        expected = {
            "maximum-no-change": (6, 105000, 15000, 120000, 3),
            "v5-external-sapling": (5, 10000, 20000, 30000, 2),
            "v5-owned-internal-sapling": (5, 0, 20000, 20000, 2),
        }[profile]
        observed = (
            review["transaction_version"], review["external_payment_zat"],
            review["fee_zat"], review["external_debit_zat"],
            len(review["required_signatures"]),
        )
        if observed != expected:
            raise RuntimeError("Native producer review differs from captured producer facts")
        matrices = evidence["responseMatrices"]
        if (not isinstance(matrices, dict) or set(matrices) != {"version", "frames"} or
                matrices["version"] != 1 or not 1 <= len(matrices["frames"]) <= 12):
            raise RuntimeError("Invalid native producer response matrices")
        return SharedSpendRun.hex_bytes(
            evidence["responseHex"], "native producer response", 192 * 1024,
        ), matrices

    def execute_native_producer_profiles(self):
        profiles = (
            "maximum-no-change", "v5-external-sapling", "v5-owned-internal-sapling",
        )
        results = []
        raster = runpy.run_path(str(ROOT / "scripts/verify-response-qr.py"))["raster"]
        for profile in profiles:
            profile_output = self.output / profile
            profile_output.mkdir()
            instrument = self.run(
                "run-native-producer-" + profile,
                self.adb_target + [
                    "shell", "am", "instrument", "-w", "-r",
                    "-e", "lane", "shared-spend",
                    "-e", "nativeProducerProfile", profile,
                    SIGNER_INSTRUMENTATION,
                ],
                timeout=900,
                capture=True,
            )
            matches = re.findall(
                r"^INSTRUMENTATION_RESULT: sharedSpendEvidence=(\{.*\})$",
                instrument,
                re.MULTILINE,
            )
            if len(matches) != 1 or re.search(
                    r"^INSTRUMENTATION_CODE: -1\s*$", instrument, re.MULTILINE) is None:
                raise RuntimeError(f"{profile} instrumentation did not return passing evidence")
            evidence = json.loads(matches[0])
            response, matrices = self.verify_native_producer_evidence(evidence, profile)
            evidence_path = profile_output / "native-evidence.json"
            evidence_path.write_text(json.dumps(evidence, indent=2) + "\n")
            response_path = profile_output / "response.cbor"
            response_path.write_bytes(response)
            self.run("verify-native-producer-" + profile, [
                "cargo", "run", "--locked", "-p", "seal-test-host", "--bin",
                "verify_native_producer_spend_response", "--", profile, response_path,
            ], timeout=180)
            qr = profile_output / "response-qr"
            self.run("generate-native-producer-qr-" + profile, [
                "cargo", "run", "--locked", "-p", "seal-test-host", "--",
                "native-producer-response-qr-fixture", profile, response_path, qr,
            ], timeout=180)
            expected_matrices = json.loads((qr / "expected-matrices.json").read_text())
            if expected_matrices != matrices:
                raise RuntimeError(f"{profile} native matrices differ from canonical response")
            rendered = profile_output / "native-response-matrices"
            rendered.mkdir()
            shutil.copyfile(qr / "frames.json", rendered / "frames.json")
            for index, frame in enumerate(matrices["frames"]):
                (rendered / f"frame-{index:03}.pgm").write_bytes(raster({
                    "size": frame["size"], "modules": frame["modules"],
                }))
            self.run("decode-native-producer-qr-" + profile, [
                "swift", ROOT / "scripts/decode-qr-raster.swift", rendered,
            ], timeout=180)
            decoded = rendered / "decoded-frames.json"
            self.run("verify-native-producer-frames-" + profile, [
                "cargo", "run", "--locked", "-p", "seal-test-host", "--",
                "verify-native-producer-response-frames", profile, decoded, response_path,
            ], timeout=180)
            results.append({
                "profile": profile,
                "evidenceSha256": digest(evidence_path),
                "responseSha256": digest(response_path),
                "decodedFramesSha256": digest(decoded),
                "proofAndFinalTransaction": "pending-proven-pczt-and-sapling-verification-keys",
            })
        return results

    def execute(self):
        source = self.source_identity()
        head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True,
        ).strip()
        state = self.run("adb-state", self.adb_target + ["get-state"], capture=True).strip()
        if state != "device":
            raise RuntimeError("Owned Android emulator is unavailable")
        expected_review = None
        if not self.native_producer_profiles:
            fixture = self.output / "shared-fixture"
            self.run("generate-shared-fixture", [
                "cargo", "run", "--locked", "-p", "seal-test-host", "--",
                "vault-shared-fixture", fixture,
            ], timeout=180)
            expected_review = json.loads((fixture / "review.json").read_text())
        self.run("build-shared-spend-app", [
            "./gradlew", ":app:assembleE2e", ":app:assembleE2eAndroidTest",
            "-PsealNativeE2e=true",
        ], cwd=ROOT / "app/android")
        app_apk = ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk"
        test_apk = ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"
        if not app_apk.is_file() or not test_apk.is_file():
            raise RuntimeError("Focused Android E2E APKs were not produced")
        app_hash, test_hash = digest(app_apk), digest(test_apk)
        native_library = ROOT / "app/android/app/src/main/jniLibs/arm64-v8a/libseal_mobile.so"
        native_hash = digest(native_library)
        stripped_library = (ROOT / "app/build/app/intermediates/stripped_native_libs/e2e"
                            / "stripE2eDebugSymbols/out/lib/arm64-v8a/libseal_mobile.so")
        stripped_hash = digest(stripped_library)
        with zipfile.ZipFile(app_apk) as archive:
            packaged_native_hash = hashlib.sha256(
                archive.read("lib/arm64-v8a/libseal_mobile.so")
            ).hexdigest()
        if packaged_native_hash != stripped_hash:
            raise RuntimeError("Packaged native signer differs from its stripped build artifact")
        subprocess.run([str(item) for item in self.adb_target + ["uninstall", SIGNER_PACKAGE]],
                       capture_output=True, timeout=60)
        subprocess.run([str(item) for item in self.adb_target + ["uninstall", SIGNER_TEST_PACKAGE]],
                       capture_output=True, timeout=60)
        self.report["installedArtifacts"] = []
        self.report["network"] = "testnet"
        self.save()
        installed_receipts = self.install_receipts((
            (SIGNER_PACKAGE, app_apk, app_hash, "installed-app.apk"),
            (SIGNER_TEST_PACKAGE, test_apk, test_hash, "installed-test.apk"),
        ))
        self.run("grant-camera", self.adb_target + [
            "shell", "pm", "grant", SIGNER_PACKAGE, "android.permission.CAMERA",
        ])
        if self.native_producer_profiles:
            profiles = self.execute_native_producer_profiles()
            self.assert_installed_receipts(installed_receipts)
            self.assert_local_artifacts(
                app_apk, app_hash, test_apk, test_hash,
                native_library, native_hash, stripped_library, stripped_hash,
            )
            if self.source_identity() != source or subprocess.check_output(
                    ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() != head:
                raise RuntimeError("Source identity changed during native producer app runs")
            self.report.update(
                status="pass", head=head, sourceHashes=source,
                appSha256=app_hash, testApkSha256=test_hash,
                nativeLibrarySha256=native_hash,
                packagedNativeLibrarySha256=stripped_hash,
                profiles=profiles,
                verified=[
                    "authenticated BIP39-zero Vault pairing equals every captured kind-9 envelope",
                    "decoded request frames stop capture before fresh protected review",
                    "slide approval performs a second fresh protected read",
                    "kind-3 and kind-11 signatures apply to retained original PCZTs with unchanged effects",
                    "native response matrices decode and reassemble to each exact response",
                    "response-hidden acknowledgement releases the exact native owner",
                ],
                proofAndFinalTransaction="pending-proven-pczt-and-sapling-verification-keys",
            )
            self.save()
            return
        output = self.run("run-shared-spend-instrumentation", self.adb_target + [
            "shell", "am", "instrument", "-w", "-r", "-e", "lane", "shared-spend",
            SIGNER_INSTRUMENTATION,
        ], timeout=900, capture=True)
        matches = re.findall(r"^INSTRUMENTATION_RESULT: sharedSpendEvidence=(\{.*\})$", output, re.MULTILINE)
        if len(matches) != 1 or re.search(r"^INSTRUMENTATION_CODE: -1\s*$", output, re.MULTILINE) is None:
            raise RuntimeError("Focused instrumentation did not return one passing evidence object")
        evidence = json.loads(matches[0])
        response, matrices = self.verify_evidence(evidence, expected_review)
        evidence_path = self.output / "native-evidence.json"
        evidence_path.write_text(json.dumps(evidence, indent=2) + "\n")
        response_path = self.output / "shared-spend-response.cbor"
        response_path.write_bytes(response)
        self.run("verify-shared-response", [
            "cargo", "run", "--locked", "-p", "seal-test-host", "--",
            "verify-vault-shared-response", response_path,
        ], timeout=180)
        qr = self.output / "response-qr"
        self.run("generate-shared-response-qr", [
            "cargo", "run", "--locked", "-p", "seal-test-host", "--",
            "shared-response-qr-fixture", response_path, qr,
        ], timeout=180)
        if json.loads((qr / "expected-matrices.json").read_text()) != matrices:
            raise RuntimeError("Displayed Android QR matrices differ from the canonical response")
        rendered = self.output / "native-response-matrices"
        rendered.mkdir()
        shutil.copyfile(qr / "frames.json", rendered / "frames.json")
        raster = runpy.run_path(str(ROOT / "scripts/verify-response-qr.py"))["raster"]
        for index, frame in enumerate(matrices["frames"]):
            geometry = {"size": frame["size"], "modules": frame["modules"]}
            (rendered / f"frame-{index:03}.pgm").write_bytes(raster(geometry))
        self.run("decode-native-response-matrices", [
            "swift", ROOT / "scripts/decode-qr-raster.swift", rendered,
        ], timeout=180)
        decoded_frames = rendered / "decoded-frames.json"
        self.run("verify-shared-response-frames", [
            "cargo", "run", "--locked", "-p", "seal-test-host", "--",
            "verify-shared-response-frames", decoded_frames, response_path,
        ], timeout=180)
        if self.source_identity() != source or subprocess.check_output(
                ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() != head:
            raise RuntimeError("Source identity changed during the focused Android run")
        self.assert_installed_receipts(installed_receipts)
        self.assert_local_artifacts(
            app_apk, app_hash, test_apk, test_hash,
            native_library, native_hash, stripped_library, stripped_hash,
        )
        self.report.update(
            status="pass", head=head, sourceHashes=source,
            appSha256=app_hash, testApkSha256=test_hash,
            nativeLibrarySha256=native_hash,
            packagedNativeLibrarySha256=stripped_hash,
            evidenceSha256=digest(evidence_path), responseSha256=digest(response_path),
            decodedFramesSha256=digest(decoded_frames),
            verified=[
                "three native owners cover denial, background cancellation, and success",
                "camera stop acknowledgement precedes viewing-only review with no protected read",
                "schema-2 review and seven identities equal the frozen public fixture",
                "assistive activation performs one fresh protected finish read after approval",
                "actual native QR matrices rasterize, Vision-decode, and reassemble to the host-verified canonical response",
            ],
        )
        self.save()

    def close(self):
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
    parser.add_argument("--shared-spend-harness", action="store_true")
    parser.add_argument("--native-producer-profiles", action="store_true")
    args = parser.parse_args()
    if args.native_producer_profiles and not args.shared_spend_harness:
        parser.error("--native-producer-profiles requires --shared-spend-harness")
    active = SharedSpendRun(args) if args.shared_spend_harness else Run(args)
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
        print(f"Android signer two-app E2E failed: {error}", file=sys.stderr)
        sys.exit(1)
