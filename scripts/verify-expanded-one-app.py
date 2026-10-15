#!/usr/bin/env python3
"""Run one fixed expanded signing profile in the isolated one-app test lane."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import secrets
import shutil
import stat
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
PACKAGE = "com.chainapsis.seal.e2e"
TEST_PACKAGE = PACKAGE + ".test"
TEST_ID = "AppFlowUITests/testNativeRecoveryAccountSigningAndReceiveAddressOwnership()"
PROFILES = {
    "multiple_recipient_v1": {
        "fixture": ROOT / "crates/haze-mobile/test-fixtures/multiple-recipient-native-vault",
        "request_asset": "multiple-recipient-native-vault/request-frames.json",
        "ios_request_name": "multiple-recipient-request-frames.json",
        "android_response": "flutterMultipleRecipientResponseHex",
        "attachment_prefix": "multiple-recipient",
        "verifier": "verify_native_vault_multiple_recipient_response",
        "transport_verifier": "verify-response-transport",
        "scope": {"transactions": 1, "recipients": 4},
        "manifest_constraints": {"recipient_count": 4},
    },
    "independent_transaction_batch_v1": {
        "fixture": ROOT / "crates/haze-mobile/test-fixtures/independent-batch-native-vault",
        "request_asset": "independent-batch-native-vault/request-frames.json",
        "ios_request_name": "independent-batch-request-frames.json",
        "android_response": "flutterIndependentBatchResponseHex",
        "attachment_prefix": "independent-transaction-batch",
        "verifier": "verify_native_vault_independent_batch_response",
        "transport_verifier": "verify-independent-response-transport",
        "scope": {"transactions": 3, "recipientsPerTransaction": 1},
        "manifest_constraints": {"item_count": 3},
    },
    "mixed_pool_v1": {
        "fixture": ROOT / "fixtures/native-vault-mixed-pool",
        "request_asset": "native-vault-mixed-pool/request-frames.json",
        "ios_request_name": "mixed-pool-request-frames.json",
        "android_response": "flutterMixedPoolResponseHex",
        "attachment_prefix": "mixed-pool",
        "verifier": "verify_native_vault_mixed_pool_response",
        "transport_verifier": "verify-response-transport",
        "scope": {"transactions": 1, "recipients": 1, "inputPools": ["orchard", "ironwood"]},
        "manifest_constraints": {"schema": "seal-mobile-mixed-pool-native-vault-fixture-v1"},
    },
    "linked_tex_v1": {
        "fixture": ROOT / "crates/haze-mobile/test-fixtures/linked-tex-native-vault",
        "request_asset": "linked-tex-native-vault/request-frames.json",
        "ios_request_name": "linked-tex-request-frames.json",
        "android_response": "flutterLinkedTexResponseHex",
        "attachment_prefix": "linked-tex",
        "verifier": "verify-vault-linked-tex-response",
        "transport_verifier": "verify-linked-tex-response-transport",
        "scope": {"transactions": 2, "recipients": 1, "dependency": "funding-before-payment"},
        "manifest_constraints": {"schema": "haze-mobile-linked-tex-native-vault-fixture-v1"},
    },
}


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def tree_identity(root: Path):
    entries = list(root.rglob("*"))
    if any(path.is_symlink() for path in entries):
        raise RuntimeError(f"Artifact tree contains a symlink: {root}")
    return {str(path.relative_to(root)): digest(path) for path in sorted(entries) if path.is_file()}


def command(arguments, *, timeout=60, cwd=ROOT, environment=None) -> str:
    result = subprocess.run(
        [str(item) for item in arguments], cwd=cwd, capture_output=True, text=True,
        timeout=timeout, env=environment,
    )
    if result.returncode:
        raise RuntimeError(f"{Path(str(arguments[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def bounded_json(path: Path, maximum=96 * 1024):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise RuntimeError(f"Invalid bounded JSON file: {path}")
    return json.loads(path.read_bytes())


def require_resource_owner(resources, expected_owner):
    if not isinstance(expected_owner, str) or re.fullmatch(
        r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", expected_owner
    ) is None or not isinstance(resources, dict) or resources.get("owner") != expected_owner:
        raise RuntimeError("Platform test resources belong to another task")


def write_profile_test_manifest(base_test_run: Path, profile: str) -> Path:
    if profile not in PROFILES:
        raise RuntimeError("Unsupported expanded iOS test profile")
    manifest = plistlib.loads(base_test_run.read_bytes())
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected iOS test-run target set")
    environment = manifest["RunnerAppUITests"].setdefault("EnvironmentVariables", {})
    environment.pop("SEAL_TWO_APP_NAMESPACE", None)
    environment["SEAL_SIGNING_PROFILE"] = profile
    # __TESTROOT__ resolves relative to the xctestrun's parent directory.
    selected = base_test_run.with_name(f"ExpandedApp-{profile}.xctestrun")
    with selected.open("xb") as stream:
        plistlib.dump(manifest, stream)
    return selected


def capture_current_ios_response(simulator: str, destination: Path):
    data = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
    source = data / "Documents/seal-app-e2e-signed-response.cbor"
    descriptor = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 1 <= info.st_size <= 1536:
            raise RuntimeError("Missing bounded expanded iOS response")
        payload = stream.read(1537)
    if not 1 <= len(payload) <= 1536:
        raise RuntimeError("Missing bounded expanded iOS response")
    destination.write_bytes(payload)
    return {"dataContainer": str(data), "bytes": len(payload), "sha256": digest(destination)}


def source_identity():
    names = command([
        "git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--",
        "app/android", "app/ios", "app/lib", "app/assets", "crates", "Cargo.toml",
        "Cargo.lock", "rust-toolchain.toml", "app/pubspec.yaml", "app/pubspec.lock",
        "scripts/verify-expanded-one-app.py", "scripts/prepare-ios-app-e2e.py",
        "scripts/verify-android-recovery.py",
        "scripts/decode-qr-screenshot.swift", "scripts/inspect-android-artifact.py",
    ]).split("\0")
    return {name: digest(ROOT / name) for name in sorted(set(names) - {""})}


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


def merge_decoded_frames(paths: list[Path], destination: Path):
    frames = []
    dimensions = []
    for path in paths:
        value = bounded_json(path, 16 * 1024)
        if set(value) != {"synthetic", "decoder", "width", "height", "frames"} or \
                value["synthetic"] is not True or value["decoder"] != "macOS Vision actual app screenshot" or \
                not isinstance(value["frames"], list) or len(value["frames"]) != 1:
            raise RuntimeError("Invalid screenshot QR decoder receipt")
        frame = value["frames"][0]
        if not isinstance(frame, str) or not frame.startswith("ur:") or len(frame.encode()) > 4096:
            raise RuntimeError("Invalid decoded response frame")
        frames.append(frame)
        dimensions.append({"width": value["width"], "height": value["height"]})
    if not 1 <= len(frames) <= 6 or len(set(frames)) != len(frames):
        raise RuntimeError("Expanded response screenshot cycle is incomplete or duplicated")
    destination.write_text(json.dumps({
        "synthetic": True,
        "decoder": "macOS Vision actual app screenshot cycle",
        "dimensions": dimensions,
        "frames": frames,
    }, sort_keys=True) + "\n")


def verify_ios_test_result(summary, tests, simulator):
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("The expanded iOS app test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations", [])
    if len(configurations) != 1:
        raise RuntimeError("Expected one expanded iOS app test configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("Expanded iOS app test has failed, missing or skipped results")
    devices = tests.get("devices", [])
    if len(devices) != 1:
        raise RuntimeError("Expected one expanded iOS app test device")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("Expanded iOS app result does not match the owned Simulator")
    cases = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != TEST_ID or cases[0].get("result") != "Passed":
        raise RuntimeError("The required expanded iOS app test was not the passing test")
    identifier_url = cases[0].get("nodeIdentifierURL")
    if not isinstance(identifier_url, str) or not identifier_url.startswith("test://com.apple.xcode/"):
        raise RuntimeError("Expanded iOS test has no exact result identifier URL")
    return identifier_url


def select_ios_screenshot_attachments(records, prefix):
    pattern = re.compile(rf"^{re.escape(prefix)}([0-9]{{3}})_0_[A-F0-9-]{{36}}\.png$")
    selected = []
    for entry in records:
        match = pattern.fullmatch(entry.get("suggestedHumanReadableName", ""))
        if match is not None:
            selected.append((int(match.group(1)), entry))
    selected.sort(key=lambda item: item[0])
    if not 1 <= len(selected) <= 6 or any(
            entry.get("isAssociatedWithFailure") for _, entry in selected):
        raise RuntimeError("Missing exact expanded iOS response screenshot cycle")
    if [index for index, _ in selected] != list(range(1, len(selected) + 1)):
        raise RuntimeError("Expanded iOS response screenshot cycle is not exact or ordered")
    return selected


def verify_response(profile, fixture, response, screenshots, output):
    decoded = []
    for index, screenshot in enumerate(screenshots, start=1):
        destination = output / f"decoded-frame-{index:03}.json"
        command(["swift", ROOT / "scripts/decode-qr-screenshot.swift", screenshot, destination], timeout=180)
        decoded.append(destination)
    merged = output / "decoded-response-frames.json"
    merge_decoded_frames(decoded, merged)
    command([
        "cargo", "run", "--locked", "-p", "haze-test-host", "--",
        PROFILES[profile]["transport_verifier"], merged, response,
    ], timeout=180)
    verifier = PROFILES[profile]["verifier"]
    if profile == "linked_tex_v1":
        report_path = output / "linked-tex-original-verification.json"
        command([
            "cargo", "run", "--locked", "-p", "haze-test-host", "--",
            verifier, fixture, response, report_path,
        ], timeout=600)
        report = bounded_json(report_path)
        validate_linked_verification(report, fixture, response)
        verification = json.dumps(report, sort_keys=True)
    else:
        verification = command([
            "cargo", "run", "--locked", "-p", "haze-test-host", "--bin", verifier,
            "--", fixture, response,
        ], timeout=180)
    (output / "host-verification.txt").write_text(verification + "\n")
    return merged, verification


def validate_linked_verification(report, fixture, response):
    manifest = bounded_json(fixture / "manifest.json")
    expected = manifest["bindings"]
    if not isinstance(report, dict) or set(report) != {
        "schema", "synthetic_only", "profile", "proofsGenerated", "actualResponse",
        "request", "fundingFinal", "paymentFinal",
    } or report["schema"] != "haze-mobile-linked-tex-native-response-verification-v1" \
            or report["synthetic_only"] is not True or report["profile"] != "linked_tex_v1" \
            or report["proofsGenerated"] is not True:
        raise RuntimeError("Linked-TEX verification did not cover the complete public pair")
    nested_keys = {
        "actualResponse": {"bytes", "sha256", "provenance"},
        "request": {"bytes", "sha256", "linkedDigest", "reviewHash"},
        "fundingFinal": {"bytes", "sha256", "txid", "effectHash", "freshProofBytes"},
        "paymentFinal": {"bytes", "sha256", "txid", "effectHash"},
    }
    if any(not isinstance(report[field], dict) or set(report[field]) != keys
           for field, keys in nested_keys.items()):
        raise RuntimeError("Linked-TEX verification has incomplete or unexpected nested fields")
    if report["actualResponse"].get("bytes") != response.stat().st_size \
            or report["actualResponse"].get("sha256") != digest(response) \
            or report["request"].get("sha256") != digest(fixture / "request.cbor") \
            or report["request"].get("bytes") != (fixture / "request.cbor").stat().st_size \
            or report["request"].get("linkedDigest") != expected["linked_digest"] \
            or report["request"].get("reviewHash") != expected["review_hash"]:
        raise RuntimeError("Linked-TEX verification changed the actual response or immutable request")
    for field, binding in (("fundingFinal", "funding_effect_hash"), ("paymentFinal", "payment_effect_hash")):
        result = report[field]
        if not isinstance(result, dict) or result.get("txid") != expected[binding] \
                or result.get("effectHash") != expected[binding] \
                or type(result.get("bytes")) is not int or not 1 <= result["bytes"] <= 64 * 1024 \
                or not isinstance(result.get("sha256"), str) \
                or re.fullmatch(r"[0-9a-f]{64}", result["sha256"]) is None:
            raise RuntimeError("Linked-TEX verification lacks either finalized original effect")
    if type(report["fundingFinal"].get("freshProofBytes")) is not int \
            or not 1 <= report["fundingFinal"]["freshProofBytes"] <= 64 * 1024:
        raise RuntimeError("Linked-TEX verification did not generate a fresh funding proof")


def verify_tex_account_capture(fixture: Path, screenshot: Path, output: Path):
    decoded = output / "decoded-tex-account-frame.json"
    command(["swift", ROOT / "scripts/decode-qr-screenshot.swift", screenshot, decoded], timeout=180)
    merged = output / "decoded-tex-account-frames.json"
    merge_decoded_frames([decoded], merged)
    extension = fixture / "tex-account-extension.cbor"
    command([
        "cargo", "run", "--locked", "-p", "haze-test-host", "--",
        "verify-tex-account-extension-transport", merged, extension,
    ], timeout=180)
    return {"schema": "haze.tex-account-app-qr.v1", "syntheticOnly": True,
            "extensionBytes": extension.stat().st_size, "extensionSha256": digest(extension),
            "screenshotSha256": digest(screenshot), "decodedFramesSha256": digest(merged),
            "scope": "protected public-fixture reveal and actual app pixels; no physical camera or real OS authentication"}


def decode_android_packets(raw: str, index: int, prefix="expandedResponseQr") -> bytes:
    if prefix not in {"expandedResponseQr", "linkedTexAccountQr"}:
        raise RuntimeError("Unexpected expanded screenshot purpose")
    key = f"{prefix}{index}Part"
    values = re.findall(rf"^INSTRUMENTATION_STATUS: {re.escape(key)}=([^\r\n]*)", raw, re.MULTILINE)
    if not 1 <= len(values) <= 384:
        raise RuntimeError(f"Missing expanded response screenshot {index}")
    pieces = []
    total = None
    for expected, value in enumerate(values):
        match = re.fullmatch(r"([0-9]{1,3})/([0-9]{1,3}):([A-Za-z0-9+/=]{1,32768})", value)
        if match is None or int(match.group(1)) != expected:
            raise RuntimeError("Malformed expanded response screenshot packets")
        total = total if total is not None else int(match.group(2))
        if int(match.group(2)) != total:
            raise RuntimeError("Inconsistent expanded response screenshot packet count")
        pieces.append(match.group(3))
    if total != len(pieces):
        raise RuntimeError("Incomplete expanded response screenshot packets")
    pixels = base64.b64decode("".join(pieces), validate=True)
    if not pixels.startswith(b"\x89PNG\r\n\x1a\n") or not 1 <= len(pixels) <= 8 * 1024 * 1024:
        raise RuntimeError("Invalid expanded response screenshot PNG")
    return pixels


class ExpandedOneAppRun:
    def __init__(self, args):
        self.platform = args.platform
        self.profile = args.profile
        self.definition = PROFILES[self.profile]
        self.fixture = self.definition["fixture"]
        self.resources_path = args.resources
        self.resource_owner = args.resource_owner
        namespace = secrets.token_hex(8)
        self.output = (args.output or ROOT / "artifacts/expanded-one-app" /
                       f"{self.platform}-{self.profile}" / f"run-{namespace}").absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.report = {
            "schema": "seal.expanded-one-app-e2e.v1",
            "status": "incomplete",
            "syntheticOnly": True,
            "platform": self.platform,
            "profile": self.profile,
            "scope": self.definition["scope"],
            "limitations": [
                "public synthetic BIP39 fixture only",
                "decoded camera input injection; no sensor acquisition",
                "simulated protected storage/authentication; no physical custody claim",
                "software acceptance only; no certificate or distribution claim",
            ],
        }
        self.write_report()

    def write_report(self):
        temporary = self.output / "receipt.json.pending"
        temporary.write_text(json.dumps(self.report, indent=2, sort_keys=True) + "\n")
        temporary.replace(self.output / "receipt.json")

    def run(self):
        self.resources = bounded_json(self.resources_path)
        require_resource_owner(self.resources, self.resource_owner)
        head = command(["git", "rev-parse", "HEAD"])
        sources = source_identity()
        fixture_manifest = bounded_json(self.fixture / "manifest.json")
        if fixture_manifest.get("synthetic_only") is not True or \
                fixture_manifest.get("synthetic_seed_public") is not True or \
                fixture_manifest.get("profile") != self.profile:
            raise RuntimeError("Fixture manifest is outside the selected public profile")
        if any(fixture_manifest.get(key) != expected
               for key, expected in self.definition["manifest_constraints"].items()):
            raise RuntimeError("Fixture manifest is outside the exact expanded scope")
        fixture_hashes = {
            str(path.relative_to(self.fixture)): digest(path)
            for path in sorted(self.fixture.iterdir()) if path.is_file()
        }
        self.report.update({"head": head, "sourceHashes": sources, "fixtureHashes": fixture_hashes,
                            "fixtureManifest": fixture_manifest})
        self.write_report()
        if self.platform == "android":
            evidence = self.run_android()
        else:
            evidence = self.run_ios()
        if source_identity() != sources or command(["git", "rev-parse", "HEAD"]) != head:
            raise RuntimeError("Source identity changed during expanded one-app run")
        if {str(path.relative_to(self.fixture)): digest(path)
                for path in sorted(self.fixture.iterdir()) if path.is_file()} != fixture_hashes:
            raise RuntimeError("Pinned public fixture changed during expanded one-app run")
        self.report.update(evidence)
        self.report["status"] = "pass"
        self.write_report()

    def run_android(self):
        android = self.resources["android_emulator"]
        serial = f"emulator-{android['port']}"
        avd = android["name"]
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        sdk, _, aapt, _ = inspection["find_build_tools"]()
        adb = sdk / "platform-tools/adb"
        target = [adb, "-s", serial]
        if command(target + ["emu", "avd", "name"]).splitlines()[0] != avd or \
                command(target + ["shell", "getprop", "ro.kernel.qemu"]) != "1":
            raise RuntimeError("Android target is not the task-owned emulator")
        if command(target + ["shell", "settings", "get", "global", "airplane_mode_on"]) != "1":
            raise RuntimeError("Owned Android emulator must already be in airplane mode")
        gradle = gradle_wrapper()
        with (self.output / "build.log").open("w") as log:
            subprocess.run([str(gradle), "-PsealNativeE2e=true", ":app:assembleE2e", ":app:assembleE2eAndroidTest"],
                           cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=600)
        app_apk = ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk"
        test_apk = ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"
        installed = []
        for apk, package, name in ((app_apk, PACKAGE, "installed-app.apk"),
                                   (test_apk, TEST_PACKAGE, "installed-test.apk")):
            badging = command([aapt, "dump", "badging", apk])
            if re.search(rf"^package: name='{re.escape(package)}'", badging, re.MULTILINE) is None:
                raise RuntimeError("APK package is outside the isolated debug test lane")
            expected_hash = digest(apk)
            command(target + ["install", "-r", apk], timeout=180)
            paths = command(target + ["shell", "pm", "path", package]).splitlines()
            if len(paths) != 1 or not paths[0].startswith("package:/data/app/") or not paths[0].endswith("/base.apk"):
                raise RuntimeError("Installed package does not have one bounded base APK")
            remote = paths[0].removeprefix("package:")
            artifact = self.output / name
            command(target + ["pull", remote, artifact], timeout=180)
            if digest(artifact) != expected_hash:
                raise RuntimeError("Installed APK differs from the selected build")
            installed.append({"package": package, "remotePath": remote, "sha256": expected_hash,
                              "artifact": str(artifact.relative_to(ROOT))})
        command(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])
        raw = command(target + [
            "shell", "am", "instrument", "-r", "-w", "-e", "lane", "app", "-e", "profile", self.profile,
            TEST_PACKAGE + "/com.chainapsis.seal.RecoveryInstrumentation",
        ], timeout=240)
        (self.output / "instrumentation.txt").write_text(raw)
        if re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE) is None:
            raise RuntimeError("Expanded Android instrumentation did not pass")
        response_chrome = runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))["verify_response_chrome"](raw, self.profile)
        response_match = re.search(
            rf"^INSTRUMENTATION_RESULT: {self.definition['android_response']}=([0-9a-f]{{2,3072}})\s*$",
            raw, re.MULTILINE,
        )
        if response_match is None or len(response_match.group(1)) % 2:
            raise RuntimeError("Missing bounded expanded Android response")
        response = self.output / "response.cbor"
        response.write_bytes(bytes.fromhex(response_match.group(1)))
        count_match = re.search(r"^INSTRUMENTATION_RESULT: expandedResponseFrameCount=([1-6])\s*$", raw, re.MULTILINE)
        if count_match is None:
            raise RuntimeError("Missing expanded Android response frame count")
        screenshots = []
        for index in range(1, int(count_match.group(1)) + 1):
            screenshot = self.output / f"response-frame-{index:03}.png"
            screenshot.write_bytes(decode_android_packets(raw, index))
            screenshots.append(screenshot)
        with zipfile.ZipFile(self.output / "installed-app.apk") as archive:
            request_name = "assets/" + self.definition["request_asset"]
            entry = archive.getinfo(request_name)
            if not 1 <= entry.file_size <= 96 * 1024:
                raise RuntimeError("Installed expanded request fixture exceeds bounds")
            installed_request = self.output / "installed-request-frames.json"
            installed_request.write_bytes(archive.read(entry))
        if digest(installed_request) != digest(self.fixture / "request-frames.json"):
            raise RuntimeError("Installed expanded request fixture differs from pinned source")
        merged, verification = verify_response(self.profile, self.fixture, response, screenshots, self.output)
        extra = {}
        if self.profile == "linked_tex_v1":
            if re.findall(r"^INSTRUMENTATION_RESULT: flutterLinkedTexAccountRevealFlow=([^\r\n]*)$",
                          raw, re.MULTILINE) != ["true"]:
                raise RuntimeError("Missing or ambiguous protected TEX account app flow")
            account_screenshot = self.output / "tex-account-frame-001.png"
            account_screenshot.write_bytes(decode_android_packets(raw, 1, "linkedTexAccountQr"))
            extra["texAccountConnection"] = verify_tex_account_capture(
                self.fixture, account_screenshot, self.output)
        for item in installed:
            current = command(target + ["shell", "pm", "path", item["package"]]).splitlines()
            remote_hash = command(target + ["shell", "sha256sum", item["remotePath"]]).split()[0]
            if current != ["package:" + item["remotePath"]] or remote_hash != item["sha256"]:
                raise RuntimeError("Installed Android artifact identity changed during execution")
        return {"device": {"serial": serial, "avd": avd, "airplaneMode": True}, "artifacts": installed,
                "gradle": {"path": str(gradle), "sha256": digest(gradle)},
                "responseSha256": digest(response), "responseScreenshots": [digest(path) for path in screenshots],
                "responseChrome": response_chrome,
                "decodedFrames": str(merged.relative_to(ROOT)), "hostVerification": verification,
                "result": {"instrumentationCode": -1, "lockedHomeAfterAck": True}, **extra}

    def run_ios(self):
        simulator = self.resources["ios_simulator"]["id"]
        devices = json.loads(command(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
        matches = [device for values in devices.values() for device in values if device["udid"] == simulator]
        if len(matches) != 1:
            raise RuntimeError("Task-owned iOS Simulator is unavailable")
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
        with (self.output / "build.log").open("w") as log:
            subprocess.run([str(item) for item in xcode + ["build-for-testing"]], cwd=ROOT,
                           stdout=log, stderr=subprocess.STDOUT, check=True, timeout=600)
        manifests = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
        if len(manifests) != 1:
            raise RuntimeError("Expected one exact iOS app test manifest")
        base_test_run = manifests[0]
        test_run = write_profile_test_manifest(base_test_run, self.profile)
        runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
        app = build / "Build/Products/Debug-iphonesimulator/Runner.app"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        if info.get("CFBundleIdentifier") != PACKAGE:
            raise RuntimeError("iOS app is outside the isolated debug test identity")
        expected_app = tree_identity(app)
        expected_runner = tree_identity(runner)
        test_run_hash = digest(test_run)
        fixture_path = app / "seal-app-e2e" / self.definition["ios_request_name"]
        if digest(fixture_path) != digest(self.fixture / "request-frames.json"):
            raise RuntimeError("Packaged iOS request fixture differs from pinned source")
        command(["xcrun", "simctl", "install", simulator, app], timeout=180)
        installed = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        installed_hashes = tree_identity(installed)
        if installed_hashes != expected_app:
            raise RuntimeError("Installed iOS app differs from the selected build")
        data = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        response_source = data / "Documents/seal-app-e2e-signed-response.cbor"
        response_source.unlink(missing_ok=True)
        result = self.output / "ExpandedApp.xcresult"
        with (self.output / "test.log").open("w") as log:
            subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(test_run),
                            "-destination", f"platform=iOS Simulator,id={simulator}",
                            "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                            "-only-testing:RunnerAppUITests/" + TEST_ID.removesuffix("()"),
                            "-resultBundlePath", str(result)], cwd=ROOT,
                           stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
        summary = json.loads(command(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        tests = json.loads(command(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
        test_identifier_url = verify_ios_test_result(summary, tests, simulator)
        response = self.output / "response.cbor"
        response_capture = capture_current_ios_response(simulator, response)
        attachments = self.output / "attachments"
        prefix = self.definition["attachment_prefix"] + "-signed-response-frame-"
        command(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
                 "--test-id", test_identifier_url, "--filter", prefix + "*",
                 "--output-path", attachments], timeout=180)
        manifest = bounded_json(attachments / "manifest.json", 256 * 1024)
        records = [entry for group in manifest for entry in group.get("attachments", [])]
        selected = select_ios_screenshot_attachments(records, prefix)
        screenshots = []
        for index, entry in selected:
            source = attachments / entry["exportedFileName"]
            screenshot = self.output / f"response-frame-{index:03}.png"
            shutil.copyfile(source, screenshot)
            if not screenshot.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
                raise RuntimeError("Expanded iOS response attachment is not PNG")
            screenshots.append(screenshot)
        merged, verification = verify_response(self.profile, self.fixture, response, screenshots, self.output)
        extra = {}
        if self.profile == "linked_tex_v1":
            account_attachments = self.output / "account-attachments"
            account_prefix = "linked-tex-account-frame-"
            command(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
                     "--test-id", test_identifier_url, "--filter", account_prefix + "*",
                     "--output-path", account_attachments], timeout=180)
            manifest = bounded_json(account_attachments / "manifest.json", 256 * 1024)
            records = [entry for group in manifest for entry in group.get("attachments", [])]
            selected = select_ios_screenshot_attachments(records, account_prefix)
            if len(selected) != 1 or selected[0][0] != 1:
                raise RuntimeError("Expected one exact TEX account extension screenshot")
            entry_name = selected[0][1]["exportedFileName"]
            if not isinstance(entry_name, str) or Path(entry_name).name != entry_name:
                raise RuntimeError("Unexpected TEX account attachment path")
            source = account_attachments / entry_name
            info = source.lstat()
            if not stat.S_ISREG(info.st_mode) or not 1 <= info.st_size <= 8 * 1024 * 1024:
                raise RuntimeError("Invalid bounded TEX account screenshot")
            account_screenshot = self.output / "tex-account-frame-001.png"
            shutil.copyfile(source, account_screenshot)
            if not account_screenshot.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
                raise RuntimeError("TEX account attachment is not PNG")
            extra["texAccountConnection"] = verify_tex_account_capture(
                self.fixture, account_screenshot, self.output)
        installed_after = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        after_hashes = tree_identity(installed_after)
        if after_hashes != expected_app or tree_identity(runner) != expected_runner or digest(test_run) != test_run_hash:
            raise RuntimeError("iOS app or test artifact identity changed during execution")
        return {"device": {"simulator": simulator}, "artifacts": {"appHashes": expected_app,
                "testRunnerHashes": expected_runner, "testRunSha256": test_run_hash},
                "xcresult": str(result.relative_to(ROOT)), "responseSha256": digest(response),
                "responseCapture": response_capture,
                "responseScreenshots": [digest(path) for path in screenshots],
                "decodedFrames": str(merged.relative_to(ROOT)), "hostVerification": verification,
                "result": {"passedTests": 1, "failedTests": 0, "lockedHomeAfterAck": True}, **extra}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("android", "ios"), required=True)
    parser.add_argument("--profile", choices=tuple(PROFILES), required=True)
    parser.add_argument("--resources", type=Path,
                        default=ROOT / "artifacts/platform-test-resources.json")
    parser.add_argument("--resource-owner", default=OWNER)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    runner = None
    try:
        runner = ExpandedOneAppRun(args)
        runner.run()
        print(f"Expanded one-app profile passed: {runner.output / 'receipt.json'}")
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        if runner is not None:
            runner.report.update({"status": "failed", "error": str(error)})
            runner.write_report()
            print(f"Failed receipt preserved: {runner.output / 'receipt.json'}", file=sys.stderr)
        print(f"Expanded one-app profile failed: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
