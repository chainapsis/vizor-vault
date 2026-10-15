#!/usr/bin/env python3
"""Run the public mixed-pool signer app against the prebuilt manual worker."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import shlex
import secrets
import stat
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import cargo_native_cache  # noqa: E402


SHARED = runpy.run_path(str(ROOT / "scripts/verify-expanded-one-app.py"))
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
PACKAGE = "com.chainapsis.seal.e2e"
TEST_PACKAGE = PACKAGE + ".test"
PROFILE = "mixed_pool_v1"
TEST_ID = "AppFlowUITests/testNativeRecoveryAccountSigningAndReceiveAddressOwnership()"
WORKER_TEST = (
    "wallet::sync::offline_app_fixture::mixed_pool::"
    "run_public_mixed_pool_file_exchange_worker"
)
SIDE_CAR_SCHEMA = "haze.mixed-pool-worker-test-binary.v1"
UR_SINGLE = re.compile(r"ur:bytes/[a-z]+")
UR_MULTI = re.compile(r"ur:bytes/([1-9][0-9]*)-([1-9][0-9]*)/[a-z]+")


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def read_regular(path: Path, maximum: int) -> bytes:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise RuntimeError(f"Invalid bounded regular file: {path}")
    descriptor = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    with os.fdopen(descriptor, "rb") as stream:
        opened = os.fstat(stream.fileno())
        value = stream.read(maximum + 1)
        after = os.fstat(stream.fileno())
    if len(value) != info.st_size or len(value) > maximum or (
        info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns
    ) != (opened.st_dev, opened.st_ino, opened.st_size, opened.st_mtime_ns) or (
        opened.st_dev, opened.st_ino, opened.st_size, opened.st_mtime_ns
    ) != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"File changed while reading: {path}")
    return value


def json_object(raw: bytes, *, keys: set[str] | None = None) -> dict:
    value = json.loads(raw)
    if not isinstance(value, dict) or (keys is not None and set(value) != keys):
        raise RuntimeError("JSON object has unexpected fields")
    return value


def command(arguments, *, timeout=60, cwd=ROOT, environment=None) -> str:
    result = subprocess.run(
        [str(item) for item in arguments], cwd=cwd, env=environment,
        capture_output=True, text=True, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(f"{Path(str(arguments[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def source_identity() -> dict[str, str]:
    identity = SHARED["source_identity"]()
    for name in (
        "scripts/two-app-mixed-pool-worker-e2e.py",
        "scripts/test-two-app-mixed-pool-worker-e2e.py",
    ):
        path = ROOT / name
        identity[name] = SHARED["digest"](path)
    for family in ("native-vault", "native-vault-advanced-account", "native-vault-mixed-pool"):
        fixtures = ROOT / "fixtures" / family
        if fixtures.is_symlink() or not fixtures.is_dir():
            raise RuntimeError("Signer fixture tree is not a regular directory")
        for path in sorted(fixtures.rglob("*")):
            if path.is_symlink():
                raise RuntimeError("Signer fixture tree contains a symlink")
            if path.is_dir():
                continue
            if not path.is_file():
                raise RuntimeError("Signer fixture tree contains a non-regular leaf")
            identity[str(path.relative_to(ROOT))] = SHARED["digest"](path)
    return dict(sorted(identity.items()))


def companion_source_identity(root: Path) -> dict[str, str]:
    names = command(
        ["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--", "rust"],
        cwd=root,
    ).split("\0")
    result = {}
    for name in sorted(set(names) - {""}):
        path = root / name
        if path.is_symlink() or not path.is_file():
            raise RuntimeError("Companion source inventory contains a non-regular leaf")
        result[name] = SHARED["digest"](path)
    return result


def _successful_command(receipt: dict, name: str) -> dict:
    matches = [item for item in receipt.get("commands", []) if item.get("name") == name]
    if len(matches) != 1 or matches[0].get("exitCode") != 0 or not isinstance(matches[0].get("argv"), list):
        raise RuntimeError(f"Worker runtime receipt lacks passing {name}")
    return matches[0]


def validate_runtime_receipt(receipt: dict, *, worker_module="wallet::sync::offline_app_fixture::mixed_pool::",
                             regression_name="mixed-regression") -> None:
    if receipt.get("status") not in {"PASS", "PARTIAL"} or receipt.get("liveJobs") != 0:
        raise RuntimeError("Worker runtime receipt is not terminal")
    if receipt.get("focusedTestsPassed") is not True or receipt.get("sourcePreserved") is not True \
            or receipt.get("headPreserved") is not True:
        raise RuntimeError("Worker runtime receipt did not preserve tested source and HEAD")
    worker = _successful_command(receipt, "worker-tests")
    regression = _successful_command(receipt, regression_name)
    if worker_module not in worker["argv"] or \
            "wallet::offline::" not in regression["argv"]:
        raise RuntimeError("Worker runtime receipt covers the wrong focused tests")
    clippy = receipt.get("clippy")
    if not isinstance(clippy, dict) or clippy.get("ownedLeafDiagnostics") != []:
        raise RuntimeError("Worker runtime receipt has owned-leaf diagnostics")
    commands = receipt.get("commands")
    if not isinstance(commands, list) or any(not isinstance(item, dict) for item in commands):
        raise RuntimeError("Worker runtime receipt has invalid commands")
    failed = [item for item in commands if item.get("exitCode") != 0]
    if receipt["status"] == "PARTIAL":
        limitation = receipt.get("limitation")
        if clippy.get("overallPass") is not False or not isinstance(limitation, str) \
                or "Clippy" not in limitation \
                or len(failed) != 1 or failed[0].get("name") != "root-test-clippy" \
                or failed[0].get("exitCode") != clippy.get("exitCode"):
            raise RuntimeError("PARTIAL receipt is not limited only by documented root Clippy")
    elif clippy.get("overallPass") is not True or failed:
        raise RuntimeError("PASS receipt has a failing root Clippy result")
    if not isinstance(receipt.get("head"), str) or not isinstance(receipt.get("sourceHashes"), dict):
        raise RuntimeError("Worker runtime receipt lacks source identity")


def validate_worker_artifacts(receipt_path: Path, *, worker_test=WORKER_TEST, sidecar_schema=SIDE_CAR_SCHEMA,
                              worker_module="wallet::sync::offline_app_fixture::mixed_pool::",
                              regression_name="mixed-regression") -> dict:
    receipt_path = receipt_path.resolve(strict=True)
    receipt_raw = read_regular(receipt_path, 8 * 1024 * 1024)
    receipt = json_object(receipt_raw)
    validate_runtime_receipt(receipt, worker_module=worker_module, regression_name=regression_name)
    sidecar_path = receipt_path.with_name("worker-test-binary.json")
    sidecar = json_object(read_regular(sidecar_path, 4 * 1024 * 1024), keys={
        "schema", "syntheticOnly", "runtimeReceiptPath", "runtimeReceiptSha256",
        "companionRoot", "companionHead", "companionSourceHashes", "targetDirectory",
        "binaryPath", "binarySha256", "binaryBytes", "testName",
    })
    if sidecar["schema"] != sidecar_schema or sidecar["syntheticOnly"] is not True \
            or sidecar["testName"] != worker_test:
        raise RuntimeError("Worker binary sidecar has the wrong identity")
    receipt_hash = sha256_bytes(receipt_raw)
    if sidecar["runtimeReceiptPath"] != str(receipt_path) or \
            sidecar["runtimeReceiptSha256"] != receipt_hash:
        raise RuntimeError("Worker binary sidecar does not bind the runtime receipt")
    companion = Path(sidecar["companionRoot"])
    target = Path(sidecar["targetDirectory"])
    binary = Path(sidecar["binaryPath"])
    if not companion.is_absolute() or companion.is_symlink() or not companion.is_dir() \
            or not target.is_absolute() or target.is_symlink() or not target.is_dir() \
            or not binary.is_absolute() or not binary.is_relative_to(target):
        raise RuntimeError("Worker sidecar paths are not bounded absolute paths")
    binary_raw = read_regular(binary, 512 * 1024 * 1024)
    if not os.access(binary, os.X_OK) or sidecar["binaryBytes"] != len(binary_raw) \
            or sidecar["binarySha256"] != sha256_bytes(binary_raw):
        raise RuntimeError("Worker binary differs from the tested sidecar artifact")
    head = command(["git", "rev-parse", "HEAD"], cwd=companion)
    current_sources = companion_source_identity(companion)
    if head != receipt["head"] or head != sidecar["companionHead"] \
            or current_sources != receipt["sourceHashes"] \
            or current_sources != sidecar["companionSourceHashes"]:
        raise RuntimeError("Companion HEAD or source differs from the tested worker")
    cache = receipt.get("cacheIdentity")
    if not isinstance(cache, dict) or set(cache) != {"schema", "helperSha256", "identitySha256", "inputs"} \
            or cache.get("schema") != cargo_native_cache.SCHEMA \
            or cache.get("helperSha256") != SHARED["digest"](ROOT / "scripts/cargo_native_cache.py") \
            or not isinstance(cache.get("inputs"), dict) or receipt.get("target") != str(target):
        raise RuntimeError("Worker runtime receipt lacks its cache identity")
    identity = cargo_native_cache.CacheIdentity(**cache["inputs"])
    if identity.identity_sha256 != cache["identitySha256"] \
            or Path(identity.checkout) != companion:
        raise RuntimeError("Worker cache identity digest differs")
    return {
        "receipt": receipt,
        "receiptPath": receipt_path,
        "receiptSha256": receipt_hash,
        "sidecar": sidecar,
        "sidecarPath": sidecar_path,
        "companion": companion,
        "target": target,
        "binary": binary,
        "binarySha256": sidecar["binarySha256"],
        "identity": identity,
    }


def same_worker_selection(left: dict, right: dict) -> bool:
    return all(left[key] == right[key] for key in (
        "receiptPath", "receiptSha256", "companion", "target", "binary",
        "binarySha256", "identity",
    ))


def validate_ur_cycle(frames: list[str]) -> None:
    if not 1 <= len(frames) <= 6 or len(set(frames)) != len(frames):
        raise RuntimeError("Response frame cycle must contain 1 to 6 unique frames")
    for offset, frame in enumerate(frames, start=1):
        if not isinstance(frame, str) or not 1 <= len(frame.encode()) <= 4096:
            raise RuntimeError("Response frame is not bounded text")
        if len(frames) == 1:
            if UR_SINGLE.fullmatch(frame) is None:
                raise RuntimeError("Single response frame is not a canonical byte UR")
        else:
            match = UR_MULTI.fullmatch(frame)
            if match is None or (int(match[1]), int(match[2])) != (offset, len(frames)):
                raise RuntimeError("Multipart response frames are not exact and ordered")


def validate_signer_ready(value: dict, namespace: str) -> None:
    if value != {
        "schema": "vizor.offline-mixed-pool-signer-ready.v1",
        "syntheticOnly": True,
        "namespace": namespace,
        "profile": PROFILE,
    }:
        raise RuntimeError("Signer ready receipt is outside the mixed-pool contract")


def validate_capture_manifest(value: dict, namespace: str, pngs: list[bytes]) -> list[str]:
    if set(value) != {"schema", "syntheticOnly", "namespace", "profile", "screenshotSha256s"} \
            or value.get("schema") != "seal.two-app.mixed-pool-response-captures.v1" \
            or value.get("syntheticOnly") is not True or value.get("namespace") != namespace \
            or value.get("profile") != PROFILE:
        raise RuntimeError("Invalid mixed-pool response capture manifest")
    hashes = value.get("screenshotSha256s")
    actual = [sha256_bytes(png) for png in pngs]
    if hashes != actual or not 1 <= len(actual) <= 6 or len(set(actual)) != len(actual) \
            or any(not png.startswith(b"\x89PNG\r\n\x1a\n") or len(png) > 8 * 1024 * 1024 for png in pngs):
        raise RuntimeError("Capture manifest does not bind the exact ordered PNG cycle")
    return actual


def validate_worker_request(request: dict, ready: dict, namespace: str) -> list[str]:
    if set(request) != {"schema", "syntheticOnly", "namespace", "profile", "frames"} \
            or request.get("schema") != "vizor.offline-mixed-pool-request.v1" \
            or request.get("syntheticOnly") is not True or request.get("namespace") != namespace \
            or request.get("profile") != PROFILE or not isinstance(request.get("frames"), list):
        raise RuntimeError("Worker request is outside the exact mixed-pool contract")
    if set(ready) != {
        "schema", "syntheticOnly", "namespace", "profile", "responseDeadlineUnixMs",
        "accountUuid", "bindings", "artifacts", "economics",
    } or ready.get("schema") != "vizor.offline-mixed-pool-worker-ready.v1" \
            or ready.get("syntheticOnly") is not True or ready.get("namespace") != namespace \
            or ready.get("profile") != PROFILE:
        raise RuntimeError("Worker ready receipt is outside the exact mixed-pool contract")
    frames = request["frames"]
    if not 1 <= len(frames) <= 128 or len(set(frames)) != len(frames) \
            or any(not isinstance(frame, str) or not frame.startswith("ur:bytes/") for frame in frames):
        raise RuntimeError("Worker request frames are invalid")
    if ready.get("artifacts", {}).get("requestFrameCount") != len(frames):
        raise RuntimeError("Worker ready receipt does not bind its request frame count")
    return frames


def validate_finalized_receipt(
    raw: bytes,
    namespace: str,
    ready: dict,
    response_raw: bytes,
    response_hash: str,
    screenshot_hashes: list[str],
    frame_count: int,
) -> dict:
    value = json_object(raw, keys={
        "schema", "syntheticOnly", "namespace", "profile", "ackDeadlineUnixMs",
        "bindings", "artifacts", "economics", "verification",
    })
    if value["schema"] != "vizor.offline-mixed-pool-worker-finalized.v1" \
            or value["syntheticOnly"] is not True or value["namespace"] != namespace \
            or value["profile"] != PROFILE or value["bindings"] != ready["bindings"] \
            or value["economics"] != ready["economics"]:
        raise RuntimeError("Finalized receipt changed the admitted worker request")
    artifacts = value.get("artifacts")
    expected_keys = {
        "sourceAccountExportSha256", "advancedAccountExportSha256", "originalPcztSha256",
        "reviewSha256", "requestSha256", "responseSha256", "responseEnvelopeSha256",
        "responseScreenshotSha256s", "responseFrameCount", "finalTransactionSha256",
        "finalTransactionBytes", "transactionId",
    }
    if not isinstance(artifacts, dict) or set(artifacts) != expected_keys:
        raise RuntimeError("Finalized receipt has unexpected artifact fields")
    for key in (
        "sourceAccountExportSha256", "advancedAccountExportSha256", "originalPcztSha256",
        "reviewSha256", "requestSha256",
    ):
        if artifacts[key] != ready["artifacts"][key]:
            raise RuntimeError("Finalized receipt changed a ready artifact")
    fixture = json_object((ROOT / "fixtures/native-vault-mixed-pool/manifest.json").read_bytes())
    final = fixture["artifacts"]["final.tx"]
    if artifacts["responseSha256"] != response_hash \
            or artifacts["responseEnvelopeSha256"] != sha256_bytes(response_raw) \
            or artifacts["responseScreenshotSha256s"] != screenshot_hashes \
            or artifacts["responseFrameCount"] != frame_count \
            or artifacts["transactionId"] != fixture["bindings"]["final_txid"] \
            or not isinstance(artifacts["finalTransactionSha256"], str) \
            or re.fullmatch(r"[0-9a-f]{64}", artifacts["finalTransactionSha256"]) is None \
            or artifacts["finalTransactionBytes"] != final["bytes"]:
        raise RuntimeError("Finalized receipt does not bind the exact response and transaction")
    # Fresh proofs and authorizing signatures may change the serialized bytes.
    # The pinned worker verifies extraction against the original effects; its
    # exact receipt binds this run's raw-transaction hash through the ACK.
    if value.get("verification") != {
        "pixelProvenance": "external-e2e-assertion-not-cryptographic-proof",
        "responseQrReassembled": True,
        "originalSignaturesVerified": True,
        "proofsGenerated": True,
        "transactionExtracted": True,
    }:
        raise RuntimeError("Finalized receipt lacks strict worker verification")
    return value


def create_once(path: Path, value: bytes) -> None:
    temporary = path.with_name(f".{path.name}.{secrets.token_hex(8)}.pending")
    with temporary.open("xb") as stream:
        stream.write(value)
        stream.flush()
        os.fsync(stream.fileno())
    try:
        os.link(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)
    if read_regular(path, max(1, len(value))) != value:
        raise RuntimeError("Create-once publication changed bytes")


def json_bytes(value: dict) -> bytes:
    return (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode()


class LocalStore:
    def __init__(self, root: Path):
        self.root = root

    def read(self, name: str, maximum: int) -> bytes:
        return read_regular(self.root / name, maximum)

    def create(self, name: str, value: bytes) -> None:
        create_once(self.root / name, value)

    def exists(self, name: str) -> bool:
        return (self.root / name).exists() or (self.root / name).is_symlink()


class IOSStore:
    def __init__(self, simulator: str, namespace: str, *, ready_validator=validate_signer_ready):
        self.simulator = simulator
        self.namespace = namespace
        self.ready_validator = ready_validator
        self.container = None

    def current_root(self) -> Path:
        container = Path(command([
            "xcrun", "simctl", "get_app_container", self.simulator, PACKAGE, "data",
        ]))
        if self.container is not None and container != self.container:
            raise RuntimeError("Pinned iOS signer data container changed")
        return container / "Documents/seal-two-app" / self.namespace

    def read(self, name: str, maximum: int) -> bytes:
        root = self.current_root()
        value = read_regular(root / name, maximum)
        if self.container is None:
            if name != "signer-ready.json":
                raise RuntimeError("iOS signer readiness must pin the data container first")
            self.ready_validator(json_object(value), self.namespace)
            self.container = root.parents[2]
        return value

    def create(self, name: str, value: bytes) -> None:
        if self.container is None:
            raise RuntimeError("iOS signer data container is not pinned")
        create_once(self.current_root() / name, value)

    def exists(self, name: str) -> bool:
        if self.container is None:
            raise RuntimeError("iOS signer data container is not pinned")
        path = self.current_root() / name
        return path.exists() or path.is_symlink()


class AndroidStore:
    def __init__(self, adb: Path, serial: str, namespace: str):
        self.target = [str(adb), "-s", serial]
        self.relative = f"files/seal-two-app/{namespace}"

    def read(self, name: str, maximum: int) -> bytes:
        result = subprocess.run(
            self.target + ["shell", "-T", "run-as", PACKAGE, "cat", f"{self.relative}/{name}"],
            capture_output=True, timeout=30,
        )
        if result.returncode or not 0 < len(result.stdout) <= maximum:
            raise FileNotFoundError(name)
        return result.stdout

    def create(self, name: str, value: bytes) -> None:
        if re.fullmatch(r"[a-z][a-z0-9.-]{0,63}", name) is None:
            raise RuntimeError("Invalid signer exchange artifact name")
        destination = f"{self.relative}/{name}"
        temporary = f"{self.relative}/.{name}.{secrets.token_hex(8)}.tmp"
        # Publish only after stdin is complete. Writing the final path directly
        # lets the native reader reject a still-empty or partial request.
        cleanup = shlex.quote(f"rm -f {shlex.quote(temporary)}")
        script = (f"umask 077; set -Ce; : > {shlex.quote(temporary)}; "
                  f"trap {cleanup} EXIT; cat >> {shlex.quote(temporary)}; "
                  f"test ! -e {shlex.quote(destination)}; test ! -L {shlex.quote(destination)}; "
                  f"mv -n {shlex.quote(temporary)} {shlex.quote(destination)}; "
                  f"test ! -e {shlex.quote(temporary)}")
        result = subprocess.run(
            self.target + ["shell", "-T", "run-as", PACKAGE, "sh", "-c", shlex.quote(script)],
            input=value, capture_output=True, timeout=30,
        )
        if result.returncode or self.read(name, len(value)) != value:
            raise RuntimeError(f"Could not create signer exchange artifact {name}")

    def exists(self, name: str) -> bool:
        result = subprocess.run(
            self.target + ["shell", "run-as", PACKAGE, "test", "-e", f"{self.relative}/{name}"],
            capture_output=True, timeout=10,
        )
        return result.returncode == 0


def wait_read(store, name: str, maximum: int, processes: list[subprocess.Popen], timeout: float) -> bytes:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            return store.read(name, maximum)
        except (FileNotFoundError, OSError, RuntimeError):
            if any(process.poll() is not None for process in processes):
                raise RuntimeError(f"Process exited before publishing {name}")
            time.sleep(0.05)
    raise RuntimeError(f"Timed out waiting for {name}")


def wait_result_state(store, state: str, processes: list[subprocess.Popen], timeout: float) -> dict:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            value = json_object(store.read("result.json", 512 * 1024))
        except (OSError, RuntimeError, ValueError):
            # Atomic publication can replace the file between lstat and open.
            value = None
        if value is not None:
            if value.get("state") == state:
                return value
            if value.get("state") in {"request_rejected", "handoff_rejected"}:
                raise RuntimeError(f"Signer rejected exchange: {value.get('failure')}")
        if any(process.poll() is not None for process in processes):
            raise RuntimeError(f"Signer exited before state {state}")
        time.sleep(0.05)
    raise RuntimeError(f"Timed out waiting for signer state {state}")


def write_two_app_test_manifest(base: Path, namespace: str) -> Path:
    manifest = plistlib.loads(base.read_bytes())
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected iOS test-run target set")
    environment = manifest["RunnerAppUITests"].setdefault("EnvironmentVariables", {})
    environment["SEAL_TWO_APP_NAMESPACE"] = namespace
    environment["SEAL_SIGNING_PROFILE"] = PROFILE
    destination = base.with_name(f"MixedPoolTwoApp-{namespace}.xctestrun")
    with destination.open("xb") as stream:
        plistlib.dump(manifest, stream)
    return destination


def public_platform_evidence(platform: str, metadata: dict) -> dict:
    if platform == "android":
        return metadata
    evidence = {
        "simulator": metadata["simulator"],
        "resultBundle": str(metadata["result"]),
        "testRun": str(metadata["testRun"]),
        "testRunSha256": SHARED["digest"](metadata["testRun"]),
    }
    for name, identity_name in (("app", "expectedApp"), ("runner", "expectedRunner")):
        identity = metadata[identity_name]
        evidence[name] = {
            "path": str(metadata[name]),
            "fileCount": len(identity),
            "treeIdentitySha256": sha256_bytes(json_bytes(identity)),
        }
    return evidence


class Run:
    profile = PROFILE
    schema_stem = "mixed-pool"
    environment_prefix = "HAZE_MIXED_APP"
    worker_test = WORKER_TEST
    source_identity = staticmethod(source_identity)
    validate_worker_artifacts = staticmethod(validate_worker_artifacts)
    validate_signer_ready = staticmethod(validate_signer_ready)
    validate_capture_manifest = staticmethod(validate_capture_manifest)
    validate_worker_request = staticmethod(validate_worker_request)
    validate_finalized_receipt = staticmethod(validate_finalized_receipt)
    write_two_app_test_manifest = staticmethod(write_two_app_test_manifest)

    def schema(self, suffix: str) -> str:
        return f"vizor.offline-{self.schema_stem}-{suffix}.v1"

    @staticmethod
    def transaction_fields(finalized: dict) -> dict:
        return {"transactionId": finalized["artifacts"]["transactionId"]}

    def __init__(self, args):
        self.args = args
        self.namespace = secrets.token_hex(8)
        self.output = (args.output or ROOT / f"artifacts/two-app-{self.schema_stem}-worker" /
                       f"{args.platform}-{self.namespace}").absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.children: list[subprocess.Popen] = []
        self.logs = []
        self.report = {
            "schema": f"seal.two-app-{self.schema_stem}-worker-e2e.v1",
            "status": "incomplete",
            "syntheticOnly": True,
            "platform": args.platform,
            "profile": self.profile,
            "namespace": self.namespace,
            "limitations": [
                "public synthetic fixture only",
                "native companion worker plus actual signer app only; full companion Flutter UI not run",
                "decoded request injection; no camera sensor acquisition",
                "simulated protected storage/authentication; no physical custody claim",
                "chain/network-isolation acceptance and physical-device acceptance not run",
                "host-only finalization worker; no RPC, sync, submission, or broadcast",
                "captured pixels establish provenance evidence, not cryptographic proof",
            ],
        }
        self.write_report()

    def write_report(self):
        pending = self.output / "receipt.json.pending"
        pending.write_text(json.dumps(self.report, indent=2, sort_keys=True) + "\n")
        pending.replace(self.output / "receipt.json")

    def spawn(self, name: str, arguments, *, cwd=ROOT, environment=None):
        log = (self.output / f"{name}.log").open("wb")
        process = subprocess.Popen(
            [str(item) for item in arguments], cwd=cwd, env=environment,
            stdout=log, stderr=subprocess.STDOUT,
        )
        self.logs.append(log)
        self.children.append(process)
        return process

    def start_android(self, resources: dict):
        android = resources["android_emulator"]
        serial = f"emulator-{android['port']}"
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        sdk, _, aapt, _ = inspection["find_build_tools"]()
        adb = sdk / "platform-tools/adb"
        target = [adb, "-s", serial]
        if command(target + ["emu", "avd", "name"]).splitlines()[0] != android["name"] \
                or command(target + ["shell", "getprop", "ro.kernel.qemu"]) != "1" \
                or command(target + ["shell", "settings", "get", "global", "airplane_mode_on"]) != "1":
            raise RuntimeError("Android target is not the owned offline emulator")
        gradle = SHARED["gradle_wrapper"]()
        with (self.output / "signer-build.log").open("wb") as log:
            subprocess.run(
                [str(gradle), "--offline", "--dependency-verification=strict", "-PsealNativeE2e=true",
                 ":app:assembleE2e", ":app:assembleE2eAndroidTest"],
                cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                check=True,
            )
        app = ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk"
        test = ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"
        artifacts = []
        for role, apk, package in (("app", app, PACKAGE), ("test", test, TEST_PACKAGE)):
            if re.search(rf"^package: name='{re.escape(package)}'", command([aapt, "dump", "badging", apk]), re.M) is None:
                raise RuntimeError("Android artifact has the wrong package")
            expected = SHARED["digest"](apk)
            command(target + ["install", "-r", apk], timeout=180)
            paths = command(target + ["shell", "pm", "path", package]).splitlines()
            if len(paths) != 1 or not paths[0].startswith("package:/data/app/") \
                    or not paths[0].endswith("/base.apk"):
                raise RuntimeError("Installed Android package does not have one bounded base APK")
            remote = paths[0].removeprefix("package:")
            pulled = self.output / f"installed-{role}-before.apk"
            command(target + ["pull", remote, pulled], timeout=180)
            installed_hash = SHARED["digest"](pulled)
            if installed_hash != expected:
                raise RuntimeError("Installed Android APK differs from the selected build")
            artifacts.append({
                "role": role,
                "package": package,
                "buildPath": str(apk),
                "remotePath": remote,
                "builtSha256": expected,
                "beforeInstalledSha256": installed_hash,
                "beforePull": str(pulled),
            })
        command(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])
        signer = self.spawn("signer", target + [
            "shell", "am", "instrument", "-r", "-w", "-e", "lane", "two-app",
            "-e", "profile", self.profile, "-e", "namespace", self.namespace,
            TEST_PACKAGE + "/com.chainapsis.seal.RecoveryInstrumentation",
        ])
        return AndroidStore(adb, serial, self.namespace), signer, {
            "serial": serial, "adb": str(adb), "artifacts": artifacts,
        }

    def start_ios(self, resources: dict):
        simulator = resources["ios_simulator"]["id"]
        devices = json.loads(command(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
        matches = [item for group in devices.values() for item in group if item["udid"] == simulator]
        if len(matches) != 1:
            raise RuntimeError("Owned iOS Simulator is unavailable")
        if matches[0]["state"] == "Shutdown":
            command(["xcrun", "simctl", "boot", simulator])
        command(["xcrun", "simctl", "bootstatus", simulator, "-b"], timeout=180)
        build = self.output / "build"
        xcode = [
            "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
            "-configuration", "Debug", "-sdk", "iphonesimulator",
            "-destination", f"platform=iOS Simulator,id={simulator}", "-derivedDataPath", build,
            "CODE_SIGNING_ALLOWED=NO", "SEAL_APP_TEST_CONDITIONS=SEAL_APP_E2E",
            "SEAL_APP_BUNDLE_IDENTIFIER=" + PACKAGE, "-parallel-testing-enabled", "NO",
        ]
        with (self.output / "signer-build.log").open("wb") as log:
            subprocess.run(xcode + ["build-for-testing"], cwd=ROOT, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
        manifests = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
        if len(manifests) != 1:
            raise RuntimeError("Expected one iOS test manifest")
        test_run = self.write_two_app_test_manifest(manifests[0], self.namespace)
        app = build / "Build/Products/Debug-iphonesimulator/Runner.app"
        runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
        expected_app = SHARED["tree_identity"](app)
        expected_runner = SHARED["tree_identity"](runner)
        command(["xcrun", "simctl", "install", simulator, app], timeout=180)
        installed = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        if SHARED["tree_identity"](installed) != expected_app:
            raise RuntimeError("Installed iOS signer differs from the build")
        result = self.output / "Signer.xcresult"
        signer = self.spawn("signer", [
            "xcodebuild", "test-without-building", "-xctestrun", test_run,
            "-destination", f"platform=iOS Simulator,id={simulator}",
            "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
            "-only-testing:RunnerAppUITests/" + TEST_ID.removesuffix("()"),
            "-resultBundlePath", result,
        ])
        # XCTest may reinstall the target after this process starts. Pin the
        # current container only once the fresh namespace publishes readiness.
        store = IOSStore(simulator, self.namespace, ready_validator=self.validate_signer_ready)
        return store, signer, {
            "simulator": simulator, "result": result, "app": app, "runner": runner,
            "testRun": test_run, "expectedApp": expected_app, "expectedRunner": expected_runner,
        }

    def decode_response(self, pngs: list[bytes]) -> list[str]:
        decoded = []
        for index, png in enumerate(pngs, start=1):
            image = self.output / f"response-frame-{index:03}.png"
            image.write_bytes(png)
            receipt = self.output / f"decoded-frame-{index:03}.json"
            command(["swift", ROOT / "scripts/decode-qr-screenshot.swift", image, receipt], timeout=180)
            decoded.append(receipt)
        merged = self.output / "decoded-response-frames.json"
        SHARED["merge_decoded_frames"](decoded, merged)
        frames = json_object(merged.read_bytes()).get("frames")
        if not isinstance(frames, list):
            raise RuntimeError("QR decoder did not return a response frame list")
        validate_ur_cycle(frames)
        return frames

    def finish_signer(
        self,
        store,
        signer,
        platform_meta: dict,
        native_response: bytes,
        response_hash: str,
        screenshot_hashes: list[str],
        worker_ready: dict,
    ) -> dict:
        if signer.wait(timeout=180) != 0:
            raise RuntimeError("Signer app test failed")
        result = wait_result_state(store, "complete", [], 2)
        if result.get("schema") != "seal.two-app.signer-result.v1" \
                or result.get("syntheticOnly") is not True \
                or result.get("namespace") != self.namespace \
                or result.get("profile") != self.profile \
                or result.get("nativeResponse") != {
                    "bytes": len(native_response), "sha256": response_hash,
                } \
                or "failure" in result:
            raise RuntimeError("Signer completion does not bind the mixed-pool response")
        if self.args.platform == "ios" and (
            result.get("responseCaptureManifestFinalized") is not True
            or result.get("responseCaptureSha256s") != screenshot_hashes
        ):
            raise RuntimeError("iOS signer completion lacks mixed-pool capture evidence")
        if store.exists("native-response.cbor"):
            raise RuntimeError("Signer did not retire native-response.cbor")
        if self.args.platform == "android":
            raw = (self.output / "signer.log").read_text(errors="replace")
            if re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.M) is None:
                raise RuntimeError("Android signer instrumentation did not pass")
            target = [Path(platform_meta["adb"]), "-s", platform_meta["serial"]]
            for artifact in platform_meta["artifacts"]:
                build = Path(artifact["buildPath"])
                if SHARED["digest"](build) != artifact["builtSha256"]:
                    raise RuntimeError("Built Android APK identity changed during execution")
                current = command(target + ["shell", "pm", "path", artifact["package"]]).splitlines()
                if current != ["package:" + artifact["remotePath"]]:
                    raise RuntimeError("Installed Android APK path changed during execution")
                pulled = self.output / f"installed-{artifact['role']}-after.apk"
                command(target + ["pull", artifact["remotePath"], pulled], timeout=180)
                installed_hash = SHARED["digest"](pulled)
                if installed_hash != artifact["builtSha256"]:
                    raise RuntimeError("Installed Android APK identity changed during execution")
                artifact["afterPull"] = str(pulled)
                artifact["afterInstalledSha256"] = installed_hash
        else:
            summary = json.loads(command([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", platform_meta["result"],
            ]))
            tests = json.loads(command([
                "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", platform_meta["result"],
            ]))
            SHARED["verify_ios_test_result"](summary, tests, platform_meta["simulator"])
            installed = Path(command([
                "xcrun", "simctl", "get_app_container", platform_meta["simulator"], PACKAGE, "app",
            ]))
            if SHARED["tree_identity"](installed) != platform_meta["expectedApp"] \
                    or SHARED["tree_identity"](platform_meta["runner"]) != platform_meta["expectedRunner"]:
                raise RuntimeError("iOS signer artifact identity changed")
        return result

    def run(self):
        app_head = command(["git", "rev-parse", "HEAD"])
        app_sources = self.source_identity()
        worker = self.validate_worker_artifacts(self.args.worker_runtime_receipt)
        resources = json_object(read_regular(self.args.resources, 256 * 1024))
        SHARED["require_resource_owner"](resources, self.args.resource_owner)
        self.report.update({
            "head": app_head,
            "sourceHashes": app_sources,
            "workerRuntimeReceipt": str(worker["receiptPath"]),
            "workerRuntimeReceiptSha256": worker["receiptSha256"],
            "workerBinary": str(worker["binary"]),
            "workerBinarySha256": worker["binarySha256"],
            "workerCompanionRoot": str(worker["companion"]),
            "workerCompanionHead": worker["sidecar"]["companionHead"],
        })
        self.write_report()
        store, signer, platform_meta = self.start_android(resources) if self.args.platform == "android" \
            else self.start_ios(resources)
        signer_ready = json_object(wait_read(store, "signer-ready.json", 4096, [signer], 180))
        self.validate_signer_ready(signer_ready, self.namespace)
        if self.args.platform == "ios":
            self.report["signerDataContainer"] = str(store.container)
            self.write_report()

        with cargo_native_cache.CacheLease(worker["target"], worker["identity"]):
            leased_worker = self.validate_worker_artifacts(self.args.worker_runtime_receipt)
            if not same_worker_selection(worker, leased_worker):
                raise RuntimeError("Worker selection changed before the cache lease")
            worker = leased_worker
            exchange_path = self.output / "worker-exchange"
            environment = dict(os.environ)
            environment.update({
                f"{self.environment_prefix}_EXCHANGE": str(exchange_path),
                f"{self.environment_prefix}_NAMESPACE": self.namespace,
            })
            worker_process = self.spawn("worker", [
                worker["binary"], self.worker_test, "--exact", "--ignored", "--nocapture", "--test-threads=1",
            ], cwd=worker["companion"], environment=environment)
            exchange = LocalStore(exchange_path)
            ready_raw = wait_read(exchange, "ready.json", 96 * 1024, [worker_process, signer], 600)
            request_raw = wait_read(exchange, "request.json", 96 * 1024, [worker_process, signer], 5)
            ready = json_object(ready_raw)
            request = json_object(request_raw)
            self.validate_worker_request(request, ready, self.namespace)
            store.create("request.json", request_raw)
            wait_result_state(store, "signed_response", [signer, worker_process], 120)
            native_response = wait_read(store, "native-response.cbor", 1536, [signer, worker_process], 30)
            capture_manifest_raw = wait_read(
                store, "response-captures.json", 96 * 1024, [signer, worker_process], 60,
            )
            capture_manifest = json_object(capture_manifest_raw)
            hashes = capture_manifest.get("screenshotSha256s")
            if not isinstance(hashes, list) or not 1 <= len(hashes) <= 6:
                raise RuntimeError("Capture manifest has an invalid frame count")
            pngs = [wait_read(
                store, f"response-frame-{index:03}.png", 8 * 1024 * 1024,
                [signer, worker_process], 10,
            ) for index in range(1, len(hashes) + 1)]
            screenshot_hashes = self.validate_capture_manifest(capture_manifest, self.namespace, pngs)
            frames = self.decode_response(pngs)
            if len(frames) != len(screenshot_hashes):
                raise RuntimeError("Decoded response frame count differs from captured pixels")
            response_hash = sha256_bytes(native_response)
            response = {
                "schema": self.schema("response"),
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": self.profile,
                "source": "actual-haze-app-qr-pixels",
                "screenshotSha256s": screenshot_hashes,
                "frames": frames,
            }
            response_raw = json_bytes(response)
            exchange.create("response.json", response_raw)
            finalized_raw = wait_read(exchange, "finalized.json", 96 * 1024, [worker_process, signer], 900)
            finalized = self.validate_finalized_receipt(
                finalized_raw, self.namespace, ready, response_raw, response_hash,
                screenshot_hashes, len(frames),
            )
            finalized_hash = sha256_bytes(finalized_raw)
            ack = {
                "schema": self.schema("worker-ack"),
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": self.profile,
                "finalizedReceiptSha256": finalized_hash,
                "responseSha256": response_hash,
                **self.transaction_fields(finalized),
            }
            exchange.create("ack.json", json_bytes(ack))
            if worker_process.wait(timeout=120) != 0:
                raise RuntimeError("Mixed-pool finalization worker failed")
            handoff = {
                "schema": self.schema("handoff-complete"),
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": self.profile,
                "source": "actual-haze-app-qr-pixels",
                "responseSha256": response_hash,
                "screenshotSha256s": screenshot_hashes,
                "frames": frames,
                **self.transaction_fields(finalized),
                "finalizedReceiptSha256": finalized_hash,
            }
            store.create("handoff-complete.json", json_bytes(handoff))
            result = self.finish_signer(
                store, signer, platform_meta, native_response, response_hash, screenshot_hashes, ready,
            )
            if not same_worker_selection(
                worker, self.validate_worker_artifacts(self.args.worker_runtime_receipt),
            ):
                raise RuntimeError("Worker selection changed during the cache lease")

        if command(["git", "rev-parse", "HEAD"]) != app_head or self.source_identity() != app_sources:
            raise RuntimeError("Signer source or HEAD changed during the exchange")
        self.report.update({
            "status": "pass",
            "platformEvidence": public_platform_evidence(self.args.platform, platform_meta),
            "responseSha256": response_hash,
            "screenshotSha256s": screenshot_hashes,
            "responseFrameCount": len(frames),
            **self.transaction_fields(finalized),
            "finalizedReceiptSha256": finalized_hash,
            "workerExitCode": 0,
            "signerResult": result,
            "sourcePreserved": True,
            "headPreserved": True,
            "nativeResponseRetired": True,
            "lockedHomeAfterAck": True,
        })
        self.write_report()

    def close(self):
        for process in reversed(self.children):
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=10)
        for log in self.logs:
            log.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("android", "ios"), required=True)
    parser.add_argument("--resources", type=Path,
                        default=ROOT / "artifacts/platform-test-resources.json")
    parser.add_argument("--resource-owner", default=OWNER)
    parser.add_argument("--worker-runtime-receipt", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    runner = None
    try:
        runner = Run(args)
        runner.run()
        print(f"Mixed-pool worker app exchange passed: {runner.output / 'receipt.json'}")
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        if runner is not None:
            runner.report.update({"status": "failed", "error": str(error)})
            runner.write_report()
            print(f"Failed artifacts preserved: {runner.output}", file=sys.stderr)
        print(f"Mixed-pool worker app exchange failed: {error}", file=sys.stderr)
        sys.exit(1)
    finally:
        if runner is not None:
            runner.close()


if __name__ == "__main__":
    main()
