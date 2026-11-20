#!/usr/bin/env python3
"""Run the public ordinary fixture through two isolated native applications."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import secrets
import shutil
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
        self.output = args.output or ROOT / "artifacts/two-app-ios" / ("run-" + self.namespace)
        self.output = self.output.absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.resources = read_json(args.resources)
        if self.resources.get("owner") != OWNER:
            raise RuntimeError("Test resources belong to another task")
        self.signer = self.resources["ios_simulator"]["id"]
        self.online = self.resources["ios_companion_simulator"]["id"]
        if self.signer == self.online:
            raise RuntimeError("Separate simulators are required for the two foreground apps")
        self.children = []
        self.fixture_stop = None
        self.fixture_cache = None
        self.environment = dict(os.environ, RUSTUP_TOOLCHAIN="1.97.1", CARGO_NET_OFFLINE="true",
                                CARGO_TARGET_DIR=str(ROOT / "target"))
        self.report = {"schema": "vizor.two-app-ios-e2e.v1", "status": "incomplete",
                       "syntheticOnly": True, "namespace": self.namespace,
                       "signerSimulator": self.signer, "companionSimulator": self.online,
                       "commands": [], "scope": "native-app-ordinary-qr-sign-verify-submit-adopt-ack",
                       "limitations": ["synthetic custody and loopback chain",
                                       "decoded camera input injection; no physical camera acquisition",
                                       "no real OS key-access authentication or named-chain confirmation"]}

    def save(self):
        path = self.output / "report.json"
        temporary = path.with_suffix(".pending.json")
        temporary.write_text(json.dumps(self.report, indent=2) + "\n")
        temporary.replace(path)

    def capture(self, command, cwd=ROOT):
        return subprocess.check_output([str(x) for x in command], cwd=cwd, text=True,
                                       stderr=subprocess.PIPE).strip()

    def run(self, name, command, cwd=ROOT, environment=None, timeout=900):
        print(name, flush=True)
        log = self.output / (name + ".log")
        with log.open("x") as stream:
            result = subprocess.run([str(x) for x in command], cwd=cwd,
                                    env=environment or self.environment, stdout=stream,
                                    stderr=subprocess.STDOUT, timeout=timeout)
        self.report["commands"].append({"name": name, "exitCode": result.returncode,
                                       "logSha256": digest(log)})
        self.save()
        if result.returncode:
            raise RuntimeError(f"{name} failed; see its local log")

    def start(self, name, command, cwd=ROOT, environment=None):
        print(name, flush=True)
        stream = (self.output / (name + ".log")).open("x")
        child = subprocess.Popen([str(x) for x in command], cwd=cwd,
                                 env=environment or self.environment, stdout=stream, stderr=subprocess.STDOUT)
        self.children.append((name, child, stream))
        self.report["commands"].append({"name": name, "pid": child.pid, "state": "running"})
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
        for simulator in (self.signer, self.online):
            devices = json.loads(self.capture(["xcrun", "simctl", "list", "devices", "available", "--json"]))
            matches = [d for group in devices["devices"].values() for d in group if d["udid"] == simulator]
            if len(matches) != 1:
                raise RuntimeError("Owned simulator is unavailable")
            if matches[0]["state"] == "Shutdown":
                self.run("boot-" + simulator, ["xcrun", "simctl", "boot", simulator], timeout=60)
            self.run("bootstatus-" + simulator, ["xcrun", "simctl", "bootstatus", simulator, "-b"], timeout=180)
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
        configuration = self.output / "companion.xcconfig"
        configuration.write_text("SWIFT_ACTIVE_COMPILATION_CONDITIONS[config=Debug][sdk=iphonesimulator*] = "
                                 "$(inherited) DEBUG VIZOR_OFFLINE_PAIRING_ACCEPTANCE\n"
                                 f"VIZOR_OFFLINE_PAIRING_TEST_NAMESPACE = {self.namespace}\n")
        self.companion_environment = dict(self.environment, XCODE_XCCONFIG_FILE=str(configuration))
        self.defines = ["VIZOR_FORM_FACTOR=mobile", "VIZOR_OFFLINE_ORDINARY_ACCEPTANCE=true",
                        "VIZOR_OFFLINE_ORDINARY_CAPTURE=true",
                        "VIZOR_OFFLINE_PAIRING_ACCEPTANCE=true", "ZCASH_DEFAULT_NETWORK=test",
                        "ZCASH_E2E_LIGHTWALLETD_URL=http://127.0.0.1:1",
                        "VIZOR_OFFLINE_PAIRING_TEST_NAMESPACE=" + self.namespace,
                        "VIZOR_OFFLINE_PAIRING_BUNDLE=" + COMPANION_BUNDLE,
                        "VIZOR_OFFLINE_PAIRING_SIMULATOR=" + self.online]
        self.run("companion-build", ["fvm", "flutter", "build", "ios", "--simulator", "--debug", "--no-pub",
                                     "--target=integration_test/offline_ordinary_send_test.dart",
                                     *["--dart-define=" + d for d in self.defines]],
                 cwd=self.companion, environment=self.companion_environment)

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
        test_run = products / ("TwoApp_" + self.namespace + ".xctestrun")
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
        fixture_environment = dict(self.fixture_cache.environment,
                                   VIZOR_OFFLINE_E2E_FIXTURE_DIR=str(fixture_root))
        host = self.start("fixture-host", self.fixture_cache.fixture_command(FIXTURE_TEST),
                          cwd=self.companion, environment=fixture_environment)
        fixture_ready = self.wait_file(fixture_root / "ready.json", [host])
        self.fixture_cache.mark_ready()
        self.report["fixtureCache"]["markerCommittedAfterReady"] = True
        self.save()
        self.fixture_stop = fixture_root / "stop"
        if fixture_ready["stop_file"] != str(self.fixture_stop):
            raise RuntimeError("Fixture stop file differs from its owned directory")
        fixture_manifest = fixture_root / "manifest.json"
        fixture = read_json(fixture_manifest)
        if (fixture.get("synthetic_only") is not True or fixture.get("acceptance_evidence") is not False
                or fixture.get("account_commitment") != "275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44"
                or fixture["files"]["wallet.db"] != digest(fixture_root / "wallet.db")):
            raise RuntimeError("Unexpected public account fixture")

        companion = self.start("companion-test", ["fvm", "flutter", "test", "--no-pub", "--no-uninstall",
                                                  "integration_test/offline_ordinary_send_test.dart", "-d", self.online,
                                                  "--reporter=expanded", "--tags", "mobile", "--run-skipped",
                                                  *["--dart-define=" + d for d in self.defines]],
                               cwd=self.companion, environment=self.companion_environment)
        signer = self.start("signer-test", ["xcodebuild", "test-without-building", "-xctestrun", test_run,
                                            "-destination", f"platform=iOS Simulator,id={self.signer}",
                                            "-parallel-testing-enabled", "NO", "-only-testing:" + TEST,
                                            "-collect-test-diagnostics", "never",
                                            "-resultBundlePath", self.output / "Signer.xcresult"])
        deadline = time.monotonic() + 180
        while True:
            try:
                online_data = self.app_container(self.online, COMPANION_BUNDLE, "data")
                ready_paths = list(online_data.glob("Library/Application Support/**/companion-input-ready.json"))
                ready_paths = [p for p in ready_paths if p.parent.name == self.namespace]
                if len(ready_paths) == 1:
                    break
            except subprocess.CalledProcessError:
                pass
            if companion.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("Companion did not publish its owned input directory")
            time.sleep(0.2)
        online_ready = read_json(ready_paths[0])
        self.envelope(online_ready, "vizor.offline-ordinary-input-ready.v1")
        exchange = ready_paths[0].parent
        for key, filename in [("walletDbDestination", "wallet.db"),
                              ("fixtureManifestDestination", "fixture-manifest.json"),
                              ("fixtureReadyGate", "fixture-ready.json"), ("signerReadyGate", "signer-ready.json"),
                              ("requestStagedGate", "request-staged.json"),
                              ("responseFramesDestination", "response-frames.json")]:
            if online_ready[key] != str(exchange / filename):
                raise RuntimeError("Companion handoff escaped its owned namespace")
        atomic_bytes(exchange / "wallet.db", (fixture_root / "wallet.db").read_bytes())
        atomic_bytes(exchange / "fixture-manifest.json", fixture_manifest.read_bytes())
        atomic_json(exchange / "fixture-ready.json", {"schema": "vizor.offline-ordinary-fixture-ready.v1",
                    "syntheticOnly": True, "namespace": self.namespace,
                    "walletDbSha256": digest(fixture_root / "wallet.db"),
                    "fixtureManifestSha256": digest(fixture_manifest)})
        signer_data = self.app_container(self.signer, SIGNER_BUNDLE, "data")
        signer_exchange = signer_data / "Documents/vault-two-app" / self.namespace
        ready = self.wait_file(signer_exchange / "signer-ready.json", [signer, companion])
        self.envelope(ready, "vizor.offline-ordinary-signer-ready.v1")
        atomic_json(exchange / "signer-ready.json", ready)
        request = self.wait_file(exchange / "request.json", [signer, companion], timeout=90)
        self.envelope(request, "vizor.offline-ordinary-request.v1")
        staging_deadline = time.monotonic() + 15
        self.run("request-screenshot", ["xcrun", "simctl", "io", self.online, "screenshot",
                                        self.output / "companion-request.png"],
                 timeout=max(0.1, staging_deadline - time.monotonic()))
        self.run("request-pixel-decode", [self.output / "qr-decoder", self.output / "companion-request.png",
                                          self.output / "request-decoded.json"],
                 timeout=max(0.1, staging_deadline - time.monotonic()))
        decoded_request = read_json(self.output / "request-decoded.json")
        if decoded_request["frames"][0] not in request["frames"]:
            raise RuntimeError("Actual companion QR differs from its displayed native cycle")
        atomic_bytes(signer_exchange / "request.json", (exchange / "request.json").read_bytes())
        if time.monotonic() >= staging_deadline:
            raise RuntimeError("Request capture/staging exceeded its shared bounded deadline")
        atomic_json(exchange / "request-staged.json", {"schema": "vizor.offline-ordinary-request-staged.v1",
                    "syntheticOnly": True, "namespace": self.namespace,
                    "requestSha256": digest(exchange / "request.json")})
        receipt_deadline = time.monotonic() + 113
        signed = self.wait_state(signer_exchange / "result.json", "signed_response", [signer, companion])
        self.envelope(signed, "vault.two-app.signer-result.v1")
        response = signer_data / "Documents/vault-app-e2e-signed-response.cbor"
        response_hash = digest(response)
        if (signed["nativeResponse"]["sha256"] != response_hash
                or signed["nativeResponse"]["bytes"] != response.stat().st_size):
            raise RuntimeError("Signer result does not bind the fresh native response")
        shutil.copyfile(response, self.output / "response.cbor")
        self.run("response-screenshot", ["xcrun", "simctl", "io", self.signer, "screenshot",
                                         self.output / "signer-response.png"], timeout=15)
        self.run("response-pixel-decode", [self.output / "qr-decoder", self.output / "signer-response.png",
                                           self.output / "response-decoded.json"], timeout=15)
        if digest(self.response_verifier) != self.report["responseVerifierSha256"]:
            raise RuntimeError("Prebuilt response verifier changed during execution")
        self.run("response-cbor-verify", [self.response_verifier,
                                          "verify-response-transport", self.output / "response-decoded.json", response], timeout=30)
        frames = read_json(self.output / "response-decoded.json")["frames"]
        atomic_json(exchange / "response-frames.json", {"schema": "vizor.offline-ordinary-response.v1",
                    "syntheticOnly": True, "namespace": self.namespace, "source": "signer-qr-screenshot",
                    "responseSha256": response_hash, "screenshotSha256": digest(self.output / "signer-response.png"),
                    "frames": frames})
        receipt = self.wait_file(exchange / "receipt.json", [signer, companion],
                                 timeout=max(0.1, receipt_deadline - time.monotonic()))
        self.envelope(receipt, "vizor.offline-ordinary-receipt.v1")
        if (receipt.get("status") != "broadcasted" or receipt.get("responseSha256") != response_hash
                or any(receipt.get(k) is not True for k in
                       ["nativeHistoryObserved", "outboxAbsentAfterAck", "transientOwnerRetired"])):
            raise RuntimeError("Companion did not verify, adopt and ACK the exact signed transaction")
        atomic_json(signer_exchange / "handoff-complete.json", {"schema": "vizor.offline-ordinary-handoff-complete.v1",
                    "syntheticOnly": True, "namespace": self.namespace, "responseSha256": response_hash})
        for child in (signer, companion):
            if child.wait(timeout=90):
                raise RuntimeError("A two-app test process failed")
        completed = read_json(signer_exchange / "result.json")
        self.envelope(completed, "vault.two-app.signer-result.v1")
        if completed.get("state") != "complete":
            raise RuntimeError("Signer cleanup did not return to locked Home")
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
        if (broadcasts[0]["txid"] != receipt["txid"] or broadcasts[0]["sha256"] != digest(broadcast)
                or broadcasts[0]["length"] != broadcast.stat().st_size):
            raise RuntimeError("Transmitted transaction does not match the adopted canonical txid")
        summary = json.loads(self.capture(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                          "--path", self.output / "Signer.xcresult"]))
        tests = json.loads(self.capture(["xcrun", "xcresulttool", "get", "test-results", "tests",
                                        "--path", self.output / "Signer.xcresult"]))
        checker["verify_test_result"](
            summary, tests, self.signer,
            TEST.removeprefix("RunnerAppUITests/") + "()",
        )
        if "All tests passed!" not in (self.output / "companion-test.log").read_text():
            raise RuntimeError("Companion integration test did not pass")
        if self.source() != initial_source:
            raise RuntimeError("Source changed during actual application execution")
        capture_dir = self.output / "companion-captures"
        capture_dir.mkdir()
        captures = []
        for name in ("prepared-review", "request-qr", "response-scan", "transaction-sent"):
            image = exchange / "captures" / f"{name}.png"
            metadata = exchange / "captures" / f"{name}.json"
            if image.is_symlink() or not image.is_file() or image.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
                raise RuntimeError("The settled native handoff capture is missing or invalid")
            details = read_json(metadata)
            if details.get("syntheticOnly") is not True or details.get("formFactor") != "mobile":
                raise RuntimeError("The native handoff capture metadata is outside the isolated lane")
            shutil.copyfile(image, capture_dir / image.name)
            shutil.copyfile(metadata, capture_dir / metadata.name)
            captures.append({"name": name, "sha256": digest(image), "metadataSha256": digest(metadata),
                             "geometry": details})
        self.report["companionCaptures"] = captures
        self.report.update(status="pass", companionReceipt=receipt, signerReceipt=completed,
                           fixtureRpc=rpc_report, responseSha256=response_hash,
                           signerScreenshotSha256=digest(self.output / "signer-response.png"),
                           companionScreenshotSha256=digest(self.output / "companion-request.png"))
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
            self.report.setdefault("processes", []).append({"name": name, "pid": child.pid,
                                                            "exitCode": child.returncode})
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
