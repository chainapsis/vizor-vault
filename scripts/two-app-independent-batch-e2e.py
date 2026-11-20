#!/usr/bin/env python3
"""Run the independent-batch Android signer against the iOS Vizor companion."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import runpy
import secrets
import shlex
import sqlite3
import stat
import subprocess
import sys
import time

from cargo_native_cache import prepare_companion_cache


ROOT = Path(__file__).resolve().parents[1]
SIGNER_PACKAGE = "com.keplr.vizor.vault.e2e"
SIGNER_TEST_PACKAGE = SIGNER_PACKAGE + ".test"
SIGNER_INSTRUMENTATION = (
    SIGNER_TEST_PACKAGE + "/com.keplr.vizor.vault.RecoveryInstrumentation"
)
COMPANION_BUNDLE = "com.keplr.vizor"
FIXTURE_TEST = (
    "wallet::sync::offline_app_fixture::"
    "export_public_independent_batch_wallet_and_serve_loopback_lightwalletd"
)
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
DEFAULT_RESOURCES = Path(
    "/Users/rowan/keplr-workspace/vizor-offline-wallet-poc/"
    "artifacts/platform-test-resources.json"
)
PROFILE = "independent_transaction_batch_v1"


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


def read_owned_bytes(path: Path, maximum: int, exact_size: int | None = None) -> bytes:
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError as error:
        raise RuntimeError(f"Owned handoff file is unavailable: {path.name}") from error
    try:
        info = os.fstat(descriptor)
        if (
            not stat.S_ISREG(info.st_mode)
            or info.st_nlink != 1
            or not 0 < info.st_size <= maximum
            or (exact_size is not None and info.st_size != exact_size)
        ):
            raise RuntimeError("Owned handoff must be a bounded, unlinked regular file")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            data = stream.read(maximum + 1)
        if len(data) != info.st_size:
            raise RuntimeError("Owned handoff changed while it was read")
        return data
    finally:
        os.close(descriptor)


def png_dimensions(value: bytes) -> tuple[int, int]:
    if (
        len(value) < 33
        or not value.startswith(b"\x89PNG\r\n\x1a\n")
        or int.from_bytes(value[8:12], "big") != 13
        or value[12:16] != b"IHDR"
    ):
        raise RuntimeError("Companion request evidence has no valid PNG IHDR")
    width = int.from_bytes(value[16:20], "big")
    height = int.from_bytes(value[20:24], "big")
    if not 0 < width <= 4096 or not 0 < height <= 4096:
        raise RuntimeError("Companion request PNG dimensions are outside bounds")
    return width, height


SHA256 = re.compile(r"[0-9a-f]{64}")
UUID = re.compile(
    r"[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
)


def validate_request_pixel_started(value: dict, namespace: str) -> None:
    if (
        not isinstance(value, dict)
        or set(value) != {"schema", "syntheticOnly", "namespace", "profile"}
        or value.get("schema") != "vizor.offline-request-pixel-started.v1"
        or value.get("syntheticOnly") is not True
        or value.get("namespace") != namespace
        or value.get("profile") != PROFILE
    ):
        raise RuntimeError("Companion request pixel start gate is not exact")


def request_time_remaining(deadline: float) -> float:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise RuntimeError("The request pixel handoff exceeded 19 seconds")
    return remaining


def decode_single_pczt_batch(value: bytes) -> bytes:
    if len(value) < 12 or value[:4] != b"VLB1":
        raise RuntimeError("Checkpoint PCZT batch is invalid")
    count = int.from_bytes(value[4:8], "little")
    length = int.from_bytes(value[8:12], "little")
    if count != 1 or length <= 0 or 12 + length != len(value):
        raise RuntimeError("Checkpoint child must contain one exact PCZT")
    return value[12:]


def encode_pczt_batch(values: list[bytes]) -> bytes:
    if len(values) != 3 or any(not 0 < len(value) <= 64 * 1024 for value in values):
        raise RuntimeError("Independent batch must contain three bounded PCZTs")
    output = bytearray(b"VLB1" + len(values).to_bytes(4, "little"))
    for value in values:
        output.extend(len(value).to_bytes(4, "little"))
        output.extend(value)
    return bytes(output)


def fixture_memo_matches(value: str, expected: str) -> bool:
    try:
        raw = bytes.fromhex(value)
    except ValueError:
        return False
    prefix = expected.encode()
    return raw.startswith(prefix) and all(byte == 0x00 for byte in raw[len(prefix):])


def validate_response_handoff(value: dict, response_hash: str) -> tuple[list[str], list[str]]:
    expected = {
        "schema", "syntheticOnly", "namespace", "profile", "source",
        "responseSha256", "screenshotSha256s", "frames",
    }
    frames = value.get("frames")
    hashes = value.get("screenshotSha256s")
    if (
        set(value) != expected
        or value.get("schema") != "vizor.offline-independent-batch-response.v1"
        or value.get("syntheticOnly") is not True
        or value.get("namespace") != "vizor.offline-independent-batch"
        or value.get("profile") != PROFILE
        or value.get("source") != "actual-signer-app-pixels"
        or value.get("responseSha256") != response_hash
        or not isinstance(frames, list)
        or len(frames) != 3
        or not isinstance(hashes, list)
        or len(hashes) != 3
        or any(SHA256.fullmatch(item or "") is None for item in hashes)
        or len(set(hashes)) != 3
    ):
        raise RuntimeError("Independent response handoff is not exact")
    for index, frame in enumerate(frames, 1):
        match = re.fullmatch(r"ur:bytes/([1-9][0-9]*)-([1-9][0-9]*)/[a-z]+", frame or "")
        if match is None or (int(match[1]), int(match[2])) != (index, 3):
            raise RuntimeError("Independent response frames are incomplete or reordered")
    return frames, hashes


def validate_checkpoint_ready(value: dict, namespace: str, db_path: Path) -> list[dict]:
    expected = {
        "schema", "syntheticOnly", "namespace", "profile", "operationUuid",
        "dbPath", "batchId", "batchDigest", "reviewHash", "items",
    }
    items = value.get("items")
    if (
        set(value) != expected
        or value.get("schema") != "vizor.offline-independent-batch-checkpoint-ready.v1"
        or value.get("syntheticOnly") is not True
        or value.get("namespace") != namespace
        or value.get("profile") != PROFILE
        or UUID.fullmatch(value.get("operationUuid", "")) is None
        or value.get("dbPath") != str(db_path)
        or any(SHA256.fullmatch(value.get(key, "")) is None for key in ("batchId", "batchDigest", "reviewHash"))
        or not isinstance(items, list)
        or len(items) != 3
    ):
        raise RuntimeError("Checkpoint parent binding is invalid")
    item_keys = {"index", "operationUuid", "requestId", "requestDigest", "itemReviewHash", "effectHash"}
    for index, item in enumerate(items):
        if (
            not isinstance(item, dict)
            or set(item) != item_keys
            or item.get("index") != index
            or UUID.fullmatch(item.get("operationUuid", "")) is None
            or any(SHA256.fullmatch(item.get(key, "")) is None for key in ("requestId", "requestDigest", "itemReviewHash", "effectHash"))
        ):
            raise RuntimeError("Checkpoint child binding is invalid")
    if len({item["operationUuid"] for item in items}) != 3:
        raise RuntimeError("Checkpoint child operations are not distinct")
    for key in ("requestId", "requestDigest", "itemReviewHash", "effectHash"):
        if len({item[key] for item in items}) != 3:
            raise RuntimeError(f"Checkpoint child {key} bindings are not distinct")
    return items


def validate_receipt(
    value: dict,
    namespace: str,
    checkpoint: dict,
    verification: dict,
    response_hash: str,
    screenshot_hashes: list[str],
    fixture: dict,
) -> None:
    items = value.get("items")
    verified = verification.get("items")
    if (
        value.get("schema") != "vizor.offline-independent-batch-receipt.v1"
        or value.get("syntheticOnly") is not True
        or value.get("localOnly") is not True
        or value.get("namespace") != namespace
        or value.get("profile") != PROFILE
        or value.get("fixtureId") != fixture.get("fixture_id")
        or value.get("operationUuid") != checkpoint.get("operationUuid")
        or value.get("batchDigest") != checkpoint.get("batchDigest")
        or value.get("reviewHash") != checkpoint.get("reviewHash")
        or value.get("itemCount") != 3
        or value.get("responseFrameCount") != 3
        or value.get("responseSha256") != response_hash
        or value.get("responseScreenshotSha256s") != screenshot_hashes
        or value.get("lightwalletdUrl") != fixture.get("lightwalletd_url")
        or not isinstance(items, list)
        or len(items) != 3
        or not isinstance(verified, list)
        or len(verified) != 3
        or any(value.get(key) is not True for key in (
            "allAdoptedBeforeParentAck", "parentAcknowledged", "outboxAbsentAfterAck",
            "transientOwnerRetired", "durableBatchRecoveredBeforeSubmit",
            "originalSubstitutionRejected",
        ))
    ):
        raise RuntimeError("Companion did not adopt and ACK the complete batch")
    for index, (item, child, checked) in enumerate(zip(items, checkpoint["items"], verified)):
        if (
            set(item) != {"index", "operationUuid", "txid", "status", "nativeHistoryObserved"}
            or item.get("index") != index
            or item.get("operationUuid") != child.get("operationUuid")
            or item.get("txid") != checked.get("txid")
            or item.get("status") != "broadcasted"
            or item.get("nativeHistoryObserved") is not True
        ):
            raise RuntimeError("Companion child adoption history is invalid")


class Run:
    def __init__(self, args):
        self.companion = args.companion.resolve()
        self.namespace = secrets.token_hex(8)
        self.output = args.output or (
            ROOT / "artifacts/two-app-independent-batch" / ("run-" + self.namespace)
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
            RUSTUP_TOOLCHAIN="1.97.1",
            CARGO_NET_OFFLINE="true",
            CARGO_TARGET_DIR=str(ROOT / "target"),
        )
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        self.android_sdk, _, self.aapt, _ = inspection["find_build_tools"]()
        self.adb = self.android_sdk / "platform-tools/adb"
        self.adb_target = [self.adb, "-s", self.signer]
        self.android_exchange = f"files/vault-two-app/{self.namespace}"
        self.report = {
            "schema": "vizor.two-app-independent-batch-e2e.v1",
            "status": "incomplete",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "signerEmulator": self.signer,
            "companionSimulator": self.online,
            "commands": [],
            "scope": "native-app-independent-batch-qr-sign-verify-submit-adopt-ack",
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

    def run_expect_failure(self, name, command, cwd=ROOT, timeout=900):
        print(name, flush=True)
        log = self.output / (name + ".log")
        with log.open("x") as stream:
            result = subprocess.run(
                [str(item) for item in command],
                cwd=cwd,
                env=self.environment,
                stdout=stream,
                stderr=subprocess.STDOUT,
                timeout=timeout,
            )
        self.report["commands"].append(
            {
                "name": name,
                "exitCode": result.returncode,
                "expectedFailure": True,
                "logSha256": digest(log),
            }
        )
        self.save()
        if result.returncode == 0:
            raise RuntimeError(f"{name} unexpectedly accepted substituted durable material")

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
            raise RuntimeError("The request pixel handoff exceeded 19 seconds")
        self.run(name, command, cwd=cwd, timeout=remaining)

    def wait_file(self, path, children=(), timeout=180):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.is_file():
                return read_json(path)
            self.require_running(children, path.name)
            time.sleep(0.1)
        raise RuntimeError(f"Timed out waiting for {path.name}; process output is retained")

    def wait_request_file_before(self, path, children, deadline):
        while True:
            remaining = request_time_remaining(deadline)
            if path.is_file():
                value = read_json(path)
                request_time_remaining(deadline)
                return value
            self.require_running(children, path.name)
            time.sleep(min(0.1, remaining))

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
        self.envelope(value, "vault.two-app.signer-result.v1")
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
        script = f"test ! -e '{remote}' && test ! -L '{remote}'"
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + [
                "shell",
                "-T",
                "run-as",
                SIGNER_PACKAGE,
                "sh",
                "-c",
                shlex.quote(script),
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
            raise RuntimeError("The request pixel handoff exceeded 19 seconds")
        remote = f"{self.android_exchange}/{name}"
        temporary = f"{remote}.pending"
        script = (
            "set -eu; umask 077; "
            f"test ! -e '{remote}'; test ! -L '{remote}'; "
            f"test ! -e '{temporary}'; test ! -L '{temporary}'; "
            f"head -c {len(data)} > '{temporary}'; "
            f"test \"$(wc -c < '{temporary}')\" -eq {len(data)}; "
            f"chmod 600 '{temporary}'; "
            f"mv '{temporary}' '{remote}'"
        )
        timeout = 10 if deadline is None else max(0.1, deadline - time.monotonic())
        result = subprocess.run(
            [str(item) for item in self.adb_target]
            + [
                "shell",
                "-T",
                "run-as",
                SIGNER_PACKAGE,
                "sh",
                "-c",
                shlex.quote(script),
            ],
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

    def acquire_companion_request_cycle(
        self, exchange, expected_frames, deadline, children=()
    ):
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
        request_time_remaining(deadline)
        exchange = Path(exchange)
        exchange_info = exchange.lstat()
        if not stat.S_ISDIR(exchange_info.st_mode) or exchange.is_symlink():
            raise RuntimeError("Owned exchange is not a real directory")
        manifest_path = exchange / "request-pixel-cycle.json"
        while not manifest_path.exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("Actual companion QR cycle was not published")
            self.require_running(children, manifest_path.name)
            time.sleep(0.02)
        request_time_remaining(deadline)
        manifest_bytes = read_owned_bytes(manifest_path, 1024 * 1024)
        try:
            manifest = json.loads(manifest_bytes)
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise RuntimeError("Request pixel cycle is not valid JSON") from error
        expected_keys = {
            "schema",
            "syntheticOnly",
            "namespace",
            "profile",
            "source",
            "pixelRatio",
            "logicalWidth",
            "logicalHeight",
            "frameCount",
            "frames",
        }
        frames = manifest.get("frames") if isinstance(manifest, dict) else None
        dimensions = (
            (manifest.get("logicalWidth"), manifest.get("logicalHeight"))
            if isinstance(manifest, dict)
            else (None, None)
        )
        if (
            not isinstance(manifest, dict)
            or set(manifest) != expected_keys
            or manifest.get("schema") != "vizor.offline-request-pixel-cycle.v1"
            or manifest.get("syntheticOnly") is not True
            or manifest.get("namespace") != self.namespace
            or manifest.get("profile") != PROFILE
            or manifest.get("source")
            != "actual-companion-rendered-repaint-boundary"
            or type(manifest.get("pixelRatio")) is not float
            or manifest.get("pixelRatio") != 2.0
            or any(
                type(value) not in (int, float)
                or isinstance(value, bool)
                or not math.isfinite(value)
                or not 0 < value <= 4096
                for value in dimensions
            )
            or type(manifest.get("frameCount")) is not int
            or manifest.get("frameCount") != len(expected_frames)
            or not isinstance(frames, list)
            or len(frames) != len(expected_frames)
        ):
            raise RuntimeError("Companion request pixel cycle metadata is not exact")

        validated = []
        seen_hashes = set()
        exchange_real = exchange.resolve(strict=True)
        for index, (entry, expected_frame) in enumerate(
            zip(frames, expected_frames), 1
        ):
            filename = f"request-frame-{index:03}.png"
            if (
                not isinstance(entry, dict)
                or set(entry) != {"index", "frame", "file", "sha256", "bytes"}
                or type(entry.get("index")) is not int
                or entry["index"] != index
                or entry.get("frame") != expected_frame
                or entry.get("file") != filename
                or not isinstance(entry.get("sha256"), str)
                or SHA256.fullmatch(entry["sha256"]) is None
                or type(entry.get("bytes")) is not int
                or not 0 < entry["bytes"] <= 8 * 1024 * 1024
                or entry["sha256"] in seen_hashes
            ):
                raise RuntimeError("Companion request pixel frames are incomplete or reordered")
            source = exchange / filename
            if source.parent.resolve(strict=True) != exchange_real:
                raise RuntimeError("Companion request PNG escaped its owned exchange")
            png = read_owned_bytes(source, 8 * 1024 * 1024, entry["bytes"])
            pixel_width, pixel_height = png_dimensions(png)
            if hashlib.sha256(png).hexdigest() != entry["sha256"]:
                raise RuntimeError("Companion request PNG hash differs from its manifest")
            seen_hashes.add(entry["sha256"])
            validated.append((dict(entry), source, pixel_width, pixel_height))

        request_time_remaining(deadline)
        atomic_bytes(self.output / "request-pixel-cycle.json", manifest_bytes)
        evidence_frames = []
        for index, ((entry, source, pixel_width, pixel_height), expected_frame) in enumerate(
            zip(validated, expected_frames), 1
        ):
            png = read_owned_bytes(source, 8 * 1024 * 1024, entry["bytes"])
            if (
                png_dimensions(png) != (pixel_width, pixel_height)
                or hashlib.sha256(png).hexdigest() != entry["sha256"]
            ):
                raise RuntimeError("Companion request PNG changed before evidence copy")
            screenshot = self.output / entry["file"]
            atomic_bytes(screenshot, png)
            decoded = self.output / f"request-decoded-{index:03}.json"
            self.run_before(
                f"request-pixel-decode-{index:03}",
                [self.output / "qr-decoder", screenshot, decoded],
                deadline,
            )
            request_time_remaining(deadline)
            value = read_json(decoded)
            if (
                set(value) != {"decoder", "frames", "height", "synthetic", "width"}
                or value.get("decoder") != "macOS Vision actual app screenshot"
                or value.get("synthetic") is not True
                or type(value.get("width")) is not int
                or type(value.get("height")) is not int
                or not 0 < value["width"] <= 4096
                or not 0 < value["height"] <= 4096
            ):
                raise RuntimeError("Companion request PNG decoder envelope is not exact")
            if (value["width"], value["height"]) != (pixel_width, pixel_height):
                raise RuntimeError("Companion request decoder dimensions differ from its PNG")
            if value.get("frames") != [expected_frame]:
                raise RuntimeError("Companion request PNG pixels differ from its native frame")
            evidence_frames.append(dict(entry))
        request_time_remaining(deadline)
        return {
            "schema": manifest["schema"],
            "syntheticOnly": manifest["syntheticOnly"],
            "namespace": manifest["namespace"],
            "profile": manifest["profile"],
            "source": manifest["source"],
            "manifestSha256": hashlib.sha256(manifest_bytes).hexdigest(),
            "pixelRatio": manifest["pixelRatio"],
            "logicalWidth": manifest["logicalWidth"],
            "logicalHeight": manifest["logicalHeight"],
            "frameCount": manifest["frameCount"],
            "frames": evidence_frames,
        }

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
                "cargo", "build", "--locked", "--offline", "-p", "vault-test-host",
                "--bin", "vault-test-host",
                "--bin", "verify_captured_independent_batch_response",
            ],
        )
        self.host_verifier = ROOT / "target/debug/vault-test-host"
        self.profile_verifier = (
            ROOT / "target/debug/verify_captured_independent_batch_response"
        )
        if not self.host_verifier.is_file() or not self.profile_verifier.is_file():
            raise RuntimeError("Prebuilt response verifier is missing")
        self.fixture_cache = prepare_companion_cache(
            self.companion,
            ROOT / "artifacts/vizor-integration-target",
            self.environment,
            FIXTURE_TEST,
            self.run,
        )
        self.report["fixtureCache"] = self.fixture_cache.receipt()

        gradle = gradle_wrapper()
        self.run(
            "signer-build",
            [
                gradle,
                "-PvaultNativeE2e=true",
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
            "VIZOR_OFFLINE_INDEPENDENT_BATCH_ACCEPTANCE=true",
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
                "--target=integration_test/offline_independent_batch_send_test.dart",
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
        items = fixture.get("items")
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
            or fixture.get("fixture_id") != "vizor-offline-independent-batch-bip39-entropy-zero-e2e-v1"
            or fixture.get("item_count") != 3
            or fixture.get("expected_broadcast_count") != 3
            or not isinstance(items, list)
            or len(items) != 3
            or [item.get("index") for item in items] != [0, 1, 2]
            or any(
                not isinstance(item, dict)
                or set(item) != {
                    "index", "address", "amount_zatoshi", "memo_hex",
                    "input_value_zatoshi", "expected_fee_zatoshi", "expected_change_zatoshi",
                }
                or not isinstance(item["address"], str)
                or type(item["amount_zatoshi"]) is not int
                or item["amount_zatoshi"] <= 0
                or not isinstance(item["memo_hex"], str)
                or re.fullmatch(r"[0-9a-f]*", item["memo_hex"]) is None
                or len(item["memo_hex"]) > 1024
                or len(item["memo_hex"]) % 2 != 0
                or item["input_value_zatoshi"] != 1_000_000
                or item["expected_fee_zatoshi"] != 10_000
                or item["expected_change_zatoshi"] != 1_000_000 - item["amount_zatoshi"] - 10_000
                or not fixture_memo_matches(
                    item["memo_hex"], f"Transaction {item['index'] + 1}"
                )
                for item in items
            )
            or [item["amount_zatoshi"] for item in items] != [100_000, 200_000, 300_000]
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
                "integration_test/offline_independent_batch_send_test.dart",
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
        self.envelope(online_ready, "vizor.offline-independent-batch-input-ready.v1")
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
                "schema": "vizor.offline-independent-batch-fixture-ready.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "walletDbSha256": digest(fixture_root / "wallet.db"),
                "fixtureManifestSha256": digest(fixture_manifest),
            },
        )

        ready = self.wait_android("signer-ready.json", [signer, companion])
        self.envelope(ready, "vizor.offline-independent-batch-signer-ready.v1")
        atomic_json(exchange / "signer-ready.json", ready)
        pixel_started = self.wait_file(
            exchange / "request-pixel-started.json", [signer, companion], timeout=90
        )
        validate_request_pixel_started(pixel_started, self.namespace)
        request_deadline = time.monotonic() + 19
        request = self.wait_request_file_before(
            exchange / "request.json", [signer, companion], request_deadline
        )
        self.envelope(request, "vizor.offline-independent-batch-request.v1")
        self.report["requestPixelAcquisition"] = self.acquire_companion_request_cycle(
            exchange, request.get("frames"), request_deadline, [signer, companion]
        )
        request_time_remaining(request_deadline)
        self.save()
        request_time_remaining(request_deadline)
        request_bytes = (exchange / "request.json").read_bytes()
        self.write_android("request.json", request_bytes, request_deadline)
        atomic_json(
            exchange / "request-staged.json",
            {
                "schema": "vizor.offline-independent-batch-request-staged.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "requestSha256": hashlib.sha256(request_bytes).hexdigest(),
            },
        )
        if time.monotonic() >= request_deadline:
            raise RuntimeError("The request pixel handoff exceeded 19 seconds")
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
        capture_manifest = self.android_json("response-captures.json", maximum=4096)
        if (
            set(capture_manifest) != {"schema", "syntheticOnly", "namespace", "profile", "screenshotSha256s"}
            or capture_manifest.get("schema") != "vault.two-app.independent-response-captures.v1"
            or capture_manifest.get("syntheticOnly") is not True
            or capture_manifest.get("namespace") != self.namespace
            or capture_manifest.get("profile") != PROFILE
            or not isinstance(capture_manifest.get("screenshotSha256s"), list)
            or len(capture_manifest["screenshotSha256s"]) != 3
        ):
            raise RuntimeError("Signer response capture manifest is invalid")
        frames = []
        screenshot_hashes = []
        for index in range(1, 4):
            screenshot = self.output / f"signer-response-{index:03}.png"
            atomic_bytes(
                screenshot,
                self.android_bytes(f"response-frame-{index:03}.png", 8 * 1024 * 1024),
            )
            screenshot_hash = digest(screenshot)
            if screenshot_hash != capture_manifest["screenshotSha256s"][index - 1]:
                raise RuntimeError("Signer response screenshot changed after capture")
            screenshot_hashes.append(screenshot_hash)
            decoded = self.output / f"response-decoded-{index:03}.json"
            self.run(
                f"response-pixel-decode-{index:03}",
                [self.output / "qr-decoder", screenshot, decoded],
                timeout=max(0.1, handoff_deadline - time.monotonic()),
            )
            decoded_frames = read_json(decoded).get("frames")
            if not isinstance(decoded_frames, list) or len(decoded_frames) != 1:
                raise RuntimeError("Signer screenshot did not contain exactly one QR frame")
            frames.append(decoded_frames[0])
        response_decoded = self.output / "response-decoded.json"
        atomic_json(response_decoded, {"frames": frames})
        if digest(self.host_verifier) != self.report["hostVerifierSha256"]:
            raise RuntimeError("Prebuilt response verifier identity changed")
        self.run(
            "response-cbor-verify",
            [
                self.host_verifier,
                "verify-independent-response-transport",
                self.output / "response-decoded.json",
                self.output / "response.cbor",
            ],
            timeout=max(0.1, handoff_deadline - time.monotonic()),
        )
        response_handoff = {
            "schema": "vizor.offline-independent-batch-response.v1",
            "syntheticOnly": True,
            "namespace": "vizor.offline-independent-batch",
            "profile": PROFILE,
            "source": "actual-signer-app-pixels",
            "responseSha256": response_hash,
            "screenshotSha256s": screenshot_hashes,
            "frames": frames,
        }
        validate_response_handoff(response_handoff, response_hash)
        atomic_json(exchange / "response-frames.json", response_handoff)
        checkpoint_timeout = min(receipt_deadline, handoff_deadline) - time.monotonic()
        if checkpoint_timeout <= 0:
            raise RuntimeError("Response verification exceeded the checkpoint deadline")
        checkpoint = self.wait_file(
            exchange / "checkpoint-ready.json",
            [signer, companion],
            timeout=checkpoint_timeout,
        )
        checkpoint_items = validate_checkpoint_ready(
            checkpoint, self.namespace, exchange / "wallet.db"
        )
        operation_uuid = checkpoint.get("operationUuid")
        connection = sqlite3.connect(
            f"file:{exchange / 'wallet.db'}?mode=ro", uri=True, timeout=5
        )
        try:
            connection.execute("PRAGMA query_only=ON")
            batch_rows = connection.execute(
                "SELECT item_index,item_operation_id,request_id,effect_hash,original_pczt,"
                "batch_id,batch_digest,review_hash,account_commitment FROM "
                "vizor_offline_independent_batches WHERE network='test' AND batch_operation_id=? "
                "ORDER BY item_index",
                (operation_uuid,),
            ).fetchall()
            child_rows = connection.execute(
                "SELECT operation_id,proof_pczt,signature_pczt,state,status FROM "
                "vizor_ledger_signed_operations WHERE network='test' AND signer_family='offline' "
                "AND kind='send' AND operation_id IN (?,?,?)",
                tuple(item["operationUuid"] for item in checkpoint_items),
            ).fetchall()
        finally:
            connection.close()
        children_by_id = {row[0]: row for row in child_rows}
        if len(batch_rows) != 3 or len(children_by_id) != 3:
            raise RuntimeError("Checkpoint did not persist the exact parent and three children")
        captured_items = []
        original_pczts = []
        proof_pczts = []
        signature_pczts = []
        for index, (batch_row, expected) in enumerate(zip(batch_rows, checkpoint_items)):
            (
                item_index, child_id, request_id, effect_hash, original_pczt,
                batch_id, batch_digest, parent_review_hash, account_commitment,
            ) = batch_row
            child = children_by_id.get(child_id)
            if (
                item_index != index
                or child_id != expected["operationUuid"]
                or not isinstance(request_id, bytes)
                or request_id.hex() != expected["requestId"]
                or not isinstance(effect_hash, bytes)
                or effect_hash.hex() != expected["effectHash"]
                or not isinstance(original_pczt, bytes)
                or not isinstance(batch_id, bytes)
                or batch_id.hex() != checkpoint["batchId"]
                or not isinstance(batch_digest, bytes)
                or batch_digest.hex() != checkpoint["batchDigest"]
                or not isinstance(parent_review_hash, bytes)
                or parent_review_hash.hex() != checkpoint["reviewHash"]
                or not isinstance(account_commitment, bytes)
                or account_commitment.hex() != fixture["account_commitment"]
                or child is None
                or not isinstance(child[1], bytes)
                or not isinstance(child[2], bytes)
                or child[3] != "signed_pending_broadcast"
                or child[4] is not None
            ):
                raise RuntimeError("Checkpoint child row differs from the reviewed batch")
            proof = decode_single_pczt_batch(child[1])
            signature = decode_single_pczt_batch(child[2])
            original_pczts.append(original_pczt)
            proof_pczts.append(proof)
            signature_pczts.append(signature)
            captured_items.append({
                **expected,
                "originalPcztSha256": hashlib.sha256(original_pczt).hexdigest(),
                "proofPcztSha256": hashlib.sha256(proof).hexdigest(),
                "signaturePcztSha256": hashlib.sha256(signature).hexdigest(),
            })
        atomic_bytes(self.output / "original-pczt-batch.bin", encode_pczt_batch(original_pczts))
        atomic_bytes(self.output / "proof-pczt-batch.bin", encode_pczt_batch(proof_pczts))
        atomic_bytes(self.output / "signature-pczt-batch.bin", encode_pczt_batch(signature_pczts))
        if digest(self.profile_verifier) != self.report["profileVerifierSha256"]:
            raise RuntimeError("Profile verifier identity changed")
        substituted_originals = [original_pczts[1], original_pczts[0], original_pczts[2]]
        atomic_bytes(
            self.output / "substituted-original-pczt-batch.bin",
            encode_pczt_batch(substituted_originals),
        )
        self.run_expect_failure(
            "substituted-original-pczt-rejected",
            [
                self.profile_verifier,
                fixture_root / "account-export.cbor",
                exchange / "request.json",
                self.output / "substituted-original-pczt-batch.bin",
                self.output / "proof-pczt-batch.bin",
                self.output / "signature-pczt-batch.bin",
                self.output / "response.cbor",
            ],
            timeout=max(0.1, handoff_deadline - time.monotonic()),
        )
        self.run(
            "original-pczt-response-verify",
            [
                self.profile_verifier,
                fixture_root / "account-export.cbor",
                exchange / "request.json",
                self.output / "original-pczt-batch.bin",
                self.output / "proof-pczt-batch.bin",
                self.output / "signature-pczt-batch.bin",
                self.output / "response.cbor",
            ],
            timeout=max(0.1, handoff_deadline - time.monotonic()),
        )
        verification = json.loads(
            (self.output / "original-pczt-response-verify.log").read_text()
        )
        if (
            verification.get("profile") != PROFILE
            or verification.get("itemCount") != 3
            or verification.get("recipientTotalZat") != 600_000
            or verification.get("feeZat") != 30_000
            or verification.get("totalDebitZat") != 630_000
            or verification.get("batchId") != checkpoint.get("batchId")
            or verification.get("batchDigest") != checkpoint.get("batchDigest")
            or verification.get("reviewHash") != checkpoint.get("reviewHash")
            or not isinstance(verification.get("items"), list)
            or len(verification["items"]) != 3
            or any(
                checked.get("index") != index
                or checked.get("requestId") != checkpoint_items[index]["requestId"]
                or checked.get("requestDigest") != checkpoint_items[index]["requestDigest"]
                or checked.get("reviewHash") != checkpoint_items[index]["itemReviewHash"]
                or checked.get("effectHash") != checkpoint_items[index]["effectHash"]
                or checked.get("originalBoundToRequest") is not True
                or checked.get("immutableRequestBound") is not True
                or checked.get("signedCheckpointBound") is not True
                or checked.get("provenCheckpointBound") is not True
                or type(checked.get("signatureCount")) is not int
                or checked["signatureCount"] <= 0
                for index, checked in enumerate(verification.get("items", []))
            )
        ):
            raise RuntimeError("Original-PCZT verification differs from fixture economics")
        for captured, checked in zip(captured_items, verification["items"]):
            captured["originalBoundToRequest"] = checked["originalBoundToRequest"]
        atomic_json(
            exchange / "checkpoint-captured.json",
            {
                "schema": "vizor.offline-independent-batch-checkpoint-captured.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": PROFILE,
                "operationUuid": operation_uuid,
                "batchId": checkpoint["batchId"],
                "batchDigest": checkpoint["batchDigest"],
                "reviewHash": checkpoint["reviewHash"],
                "responseSha256": response_hash,
                "originalSubstitutionRejected": True,
                "items": captured_items,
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
        validate_receipt(
            receipt, self.namespace, checkpoint, verification, response_hash,
            screenshot_hashes, fixture
        )
        self.write_android(
            "handoff-complete.json",
            (
                json.dumps(
                    {
                        "schema": "vizor.offline-independent-batch-handoff-complete.v1",
                        "syntheticOnly": True,
                        "namespace": self.namespace,
                        "profile": PROFILE,
                        "source": "actual-signer-app-pixels",
                        "responseSha256": response_hash,
                        "screenshotSha256s": screenshot_hashes,
                        "frames": frames,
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
            or rpc_report["request_counts"]["send_transaction"] != 3
        ):
            raise RuntimeError("Unexpected or repeated fixture transaction submission")
        broadcasts = rpc_report.get("broadcasts", [])
        if (
            len(broadcasts) != 3
            or [item.get("file") for item in broadcasts]
            != [f"broadcast-{index}.bin" for index in range(3)]
        ):
            raise RuntimeError("Missing exact ordered transmitted transaction bytes")
        for index, (broadcast_item, receipt_item) in enumerate(zip(broadcasts, receipt["items"])):
            broadcast = fixture_root / f"broadcast-{index}.bin"
            if (
                broadcast_item["txid"] != receipt_item["txid"]
                or broadcast_item["sha256"] != digest(broadcast)
                or broadcast_item["length"] != broadcast.stat().st_size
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
            signerScreenshotSha256s=screenshot_hashes,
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
        print(f"Independent-batch two-app E2E failed: {error}", file=sys.stderr)
        sys.exit(1)
