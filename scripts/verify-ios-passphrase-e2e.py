#!/usr/bin/env python3
"""Run the isolated iOS passphrase-wallet UI flow on the owned Simulator."""

import argparse
import atexit
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.chainapsis.seal.e2e"
REQUIRED_TEST = "AppFlowUITests/testPassphraseWalletNativeFlow()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")
VISUAL_TEST = "AppFlowUITests/testPassphraseOverlayVisualOnly()"
VISUAL_SELECTOR = "RunnerAppUITests/" + VISUAL_TEST.removesuffix("()")
EXPECTED_CBOR = ROOT / "artifacts/standard-ufvk-20261018/hidden-account/account-pairing.cbor"
EXPECTED_CBOR_SHA256 = "0605aa2f828f138f64b44d8b33bc132df70b7ca0ce5e73da6f9d1c1970d803f3"
EXPECTED_RECEIPT = ROOT / "artifacts/standard-ufvk-20261018/hidden-account/SOURCE-RECEIPT.json"
EXPECTED_RECEIPT_SHA256 = "22d5e0a65d8298980787fe2b9934b25439ef4b92198bb4d68fbb661ad5943094"


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(command, timeout=60):
    result = subprocess.run(
        [str(item) for item in command], cwd=ROOT, capture_output=True, text=True, timeout=timeout
    )
    if result.returncode:
        raise RuntimeError(f"{Path(str(command[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def uninstall_isolated_app(simulator):
    result = subprocess.run(
        ["xcrun", "simctl", "uninstall", simulator, PACKAGE], cwd=ROOT,
        capture_output=True, text=True, timeout=60)
    if result.returncode not in (0, 3):
        raise RuntimeError("Could not reset the isolated Simulator app")


def testnet_define():
    return base64.b64encode(b"SEAL_SIGNER_NETWORK=testnet").decode("ascii")


def build_command(simulator, build):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}",
        "-derivedDataPath", str(build), "CODE_SIGNING_ALLOWED=NO",
        "SEAL_APP_TEST_CONDITIONS=SEAL_APP_E2E",
        "SEAL_APP_BUNDLE_IDENTIFIER=" + PACKAGE,
        "DART_DEFINES=" + testnet_define(), "-parallel-testing-enabled", "NO",
    ]


def source_paths():
    files = []
    for directory in (
        "app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests",
        "app/lib", "app/assets", "crates", "fixtures/native-vault",
    ):
        files.extend(path for path in (ROOT / directory).rglob("*") if path.is_file())
    files.extend(ROOT / name for name in (
        ".fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml",
        "app/pubspec.yaml", "app/pubspec.lock", "app/ios/Runner.xcodeproj/project.pbxproj",
        "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
        "scripts/verify-ios-passphrase-e2e.py", "scripts/test-verify-ios-passphrase-e2e.py",
        "scripts/prepare-ios-app-e2e.py", "scripts/verify-ios-native-vault.py",
        "scripts/decode-qr-raster.swift", "scripts/read-signer-network.py",
    ))
    return sorted(set(files))


def source_identity():
    return {str(path.relative_to(ROOT)): sha256(path) for path in source_paths()}


def bundle_identity(bundle):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != PACKAGE:
        raise RuntimeError("Refusing an app outside the isolated bundle identity")
    if any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("App evidence cannot follow a bundle symlink")
    files = sorted(path for path in bundle.rglob("*") if path.is_file())
    return {str(path.relative_to(bundle)): sha256(path) for path in files}


def verify_test_result(summary, tests, simulator, required_test=REQUIRED_TEST):
    expected = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    configurations = summary.get("devicesAndConfigurations", [])
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1 or len(configurations) != 1:
        raise RuntimeError("The passphrase UI test did not pass exactly once")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in expected.items()):
            raise RuntimeError("The passphrase UI result contains a failure, skip or missing test")
    devices = tests.get("devices", [])
    if len(devices) != 1:
        raise RuntimeError("Expected one app test device")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("App result does not match the owned Simulator")
    cases = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != required_test or cases[0].get("result") != "Passed":
        raise RuntimeError("The required passphrase test was not the passing case")


def verify_evidence(value):
    if set(value) != {"schema", "syntheticCustodyOnly", "systemAuthenticationExercised", "phases"}:
        raise RuntimeError("Invalid passphrase evidence keys")
    if value["schema"] != "seal.ios-passphrase-app-e2e.v1" or value["syntheticCustodyOnly"] is not True \
            or value["systemAuthenticationExercised"] is not False:
        raise RuntimeError("Invalid passphrase evidence boundary")
    expected = [
        ("restored", 0, 0, 0, [], 0, 1),
        ("mismatch", 0, 0, 0, [], 4, 1),
        ("denied", 1, 1, 1, ["deny"], 4, 1),
        ("opened", 2, 2, 2, ["deny", "allow"], 0, 2),
        ("account", 3, 3, 3, ["deny", "allow", "allow"], 0, 2),
        ("closed", 3, 3, 3, ["deny", "allow", "allow"], 0, 1),
    ]
    phases = value["phases"]
    if not isinstance(phases, list) or len(phases) != len(expected):
        raise RuntimeError("Missing exact passphrase phases")
    keys = {"phase", "protectedReads", "authenticationPresented", "authenticationResolved",
            "authenticationSources", "contextStatus", "contextKind"}
    for actual, (phase, reads, presented, resolved, sources, status, kind) in zip(phases, expected):
        if not isinstance(actual, dict) or set(actual) != keys or actual["phase"] != phase:
            raise RuntimeError("Passphrase phases are reordered or malformed")
        integers = {
            "protectedReads": reads, "authenticationPresented": presented,
            "authenticationResolved": resolved, "contextStatus": status, "contextKind": kind,
        }
        if any(type(actual[key]) is not int or actual[key] != expected_value
               for key, expected_value in integers.items()):
            raise RuntimeError(f"Passphrase ownership counter mismatch at {phase}")
        if actual["authenticationSources"] != sources:
            raise RuntimeError(f"Passphrase authentication source mismatch at {phase}")


def verify_file_hashes(expected):
    for path, expected_hash in expected.items():
        if not path.is_file() or sha256(path) != expected_hash:
            raise RuntimeError(f"Verification input changed: {path.name}")


def publish_checked_report(path, report, revalidate):
    """Atomically publish the one authoritative run receipt after final checks."""
    encoded = json.dumps(report, indent=2, sort_keys=True) + "\n"
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", dir=path.parent,
                                         prefix=".passphrase-report-", delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(encoded)
        revalidate()
        temporary.replace(path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def observed_qr_decoder_source(frame_count):
    """Return a bounded host-only decoder for the reported account QR cycle."""
    if type(frame_count) is not int or not 1 <= frame_count <= 6:
        raise ValueError("Invalid account QR frame count")
    return r'''import Foundation
import CoreGraphics
import Vision
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments[1])
var decoded: [String] = []
for index in 0..<__FRAME_COUNT__ {
  let url = root.appendingPathComponent(String(format: "frame-%03d.png", index))
  guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
        let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
        let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
        width > 0, height > 0, width <= 4096, height <= 4096,
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fatalError("Invalid bounded PNG raster")
  }
  let request = VNDetectBarcodesRequest()
  request.symbologies = [.qr]
  try VNImageRequestHandler(cgImage: image).perform([request])
  guard let results = request.results, results.count == 1,
        let payload = results[0].payloadStringValue else {
    fatalError("Expected exactly one QR payload")
  }
  decoded.append(payload)
}
let result: [String: Any] = [
  "synthetic": true,
  "decoder": "macOS Vision QR software raster",
  "frames": decoded,
]
try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
  .write(to: root.appendingPathComponent("decoded-frames.json"))
print("Decoded the complete captured QR cycle; camera behavior remains unverified.")
'''.replace("__FRAME_COUNT__", str(frame_count))


def verify_public_receipt(value):
    expected_public_keys = {
        "schema", "syntheticOnly", "systemAuthenticationExercised", "passphraseFixture",
        "passphraseInput", "accountQrFrames", "viewportPoints", "cases",
    }
    if set(value) != expected_public_keys or value["schema"] != "seal.ios-passphrase-ui.v1" \
            or value["syntheticOnly"] is not True \
            or value["systemAuthenticationExercised"] is not False:
        raise RuntimeError("Invalid public passphrase UI receipt")
    frame_count = value["accountQrFrames"]
    if type(frame_count) is not int or not 1 <= frame_count <= 6:
        raise RuntimeError("Invalid public passphrase account QR frame count")
    viewport = value["viewportPoints"]
    if not isinstance(viewport, dict) or set(viewport) != {"width", "height"} \
            or any(type(viewport[key]) not in (int, float) or viewport[key] <= 0 for key in viewport):
        raise RuntimeError("Invalid actual Simulator viewport")
    return frame_count, viewport


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    args = parser.parse_args()
    ownership = json.loads((ROOT / "artifacts/platform-test-resources.json").read_text())
    if args.simulator != ownership["ios_basic_simulator"]["id"]:
        raise RuntimeError("Simulator does not match the owned iOS resource")
    if sha256(EXPECTED_CBOR) != EXPECTED_CBOR_SHA256:
        raise RuntimeError("Expected selected-account CBOR changed")
    if sha256(EXPECTED_RECEIPT) != EXPECTED_RECEIPT_SHA256:
        raise RuntimeError("Expected selected-account source receipt changed")
    host = ROOT / "target/debug/seal-test-host"
    if not host.is_file():
        raise RuntimeError("Missing frozen seal-test-host verifier")

    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device["udid"] == args.simulator]
    if len(matches) != 1:
        raise RuntimeError("Owned Simulator is unavailable")
    if matches[0]["state"] == "Shutdown":
        run(["xcrun", "simctl", "boot", args.simulator])
    run(["xcrun", "simctl", "bootstatus", args.simulator, "-b"], timeout=180)
    original_appearance = run(["xcrun", "simctl", "ui", args.simulator, "appearance"])
    original_content_size = run(["xcrun", "simctl", "ui", args.simulator, "content_size"])
    def restore_ui_settings():
        if original_appearance in ("light", "dark"):
            subprocess.run(["xcrun", "simctl", "ui", args.simulator, "appearance", original_appearance],
                           cwd=ROOT, capture_output=True, text=True)
        if original_content_size not in ("unknown", "unsupported"):
            subprocess.run(["xcrun", "simctl", "ui", args.simulator, "content_size", original_content_size],
                           cwd=ROOT, capture_output=True, text=True)
    atexit.register(restore_ui_settings)
    run(["xcrun", "simctl", "ui", args.simulator, "appearance", "light"])
    run(["xcrun", "simctl", "ui", args.simulator, "content_size", "large"])

    output = ROOT / "artifacts/ios-passphrase-e2e"
    output.mkdir(parents=True, exist_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = run(["git", "rev-parse", "HEAD"])
    sources = source_identity()
    (current / "source-before.json").write_text(json.dumps(sources, indent=2, sort_keys=True) + "\n")
    command = build_command(args.simulator, build)
    (current / "build-command.json").write_text(json.dumps(command + ["build-for-testing"], indent=2) + "\n")
    with (current / "build.log").open("w") as log:
        subprocess.run(command + ["build-for-testing"], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=900)
    if source_identity() != sources or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source changed during the passphrase build")

    test_runs = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
    if len(test_runs) != 1:
        raise RuntimeError("Expected one test-run manifest")
    test_run = test_runs[0]
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    app_hashes = bundle_identity(bundle)
    runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    runner_hashes = {str(path.relative_to(runner)): sha256(path)
                     for path in sorted(runner.rglob("*")) if path.is_file()}
    if not runner_hashes:
        raise RuntimeError("Missing passphrase UI test runner")
    test_run_hash = sha256(test_run)
    native = ROOT / "app/ios/Native/iphonesimulator/libseal_mobile.a"
    native_hash = sha256(native)
    host_hash = sha256(host)

    uninstall_isolated_app(args.simulator)
    run(["xcrun", "simctl", "install", args.simulator, bundle])
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if bundle_identity(installed) != app_hashes:
        raise RuntimeError("Installed passphrase app differs from the build")
    data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_file = data / "Documents/seal-ios-passphrase-e2e.json"
    evidence_file.unlink(missing_ok=True)
    result = current / "PassphraseFlow.xcresult"
    test_command = [
        "xcodebuild", "test-without-building", "-xctestrun", str(test_run),
        "-destination", f"platform=iOS Simulator,id={args.simulator}",
        "-parallel-testing-enabled", "NO", "-only-testing:" + TEST_SELECTOR,
        "-collect-test-diagnostics", "never", "-resultBundlePath", str(result),
    ]
    (current / "test-command.json").write_text(json.dumps(test_command, indent=2) + "\n")
    with (current / "test.log").open("w") as log:
        subprocess.run(test_command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=900)
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    verify_test_result(summary, tests, args.simulator)
    data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_file = data / "Documents/seal-ios-passphrase-e2e.json"
    if not evidence_file.is_file() or not 1 <= evidence_file.stat().st_size <= 64 * 1024:
        raise RuntimeError("Missing bounded passphrase ownership evidence")
    evidence = json.loads(evidence_file.read_text())
    verify_evidence(evidence)
    shutil.copyfile(evidence_file, current / "native-evidence.json")

    visual_results = []
    try:
        for label, appearance, content_size in (
            ("dark", "dark", "large"),
            ("large-text", "light", "accessibility-extra-extra-extra-large"),
        ):
            run(["xcrun", "simctl", "ui", args.simulator, "appearance", appearance])
            run(["xcrun", "simctl", "ui", args.simulator, "content_size", content_size])
            uninstall_isolated_app(args.simulator)
            visual_result = current / f"PassphraseOverlay-{label}.xcresult"
            visual_command = [
                "xcodebuild", "test-without-building", "-xctestrun", str(test_run),
                "-destination", f"platform=iOS Simulator,id={args.simulator}",
                "-parallel-testing-enabled", "NO", "-only-testing:" + VISUAL_SELECTOR,
                "-collect-test-diagnostics", "never", "-resultBundlePath", str(visual_result),
            ]
            with (current / f"visual-{label}.log").open("w") as log:
                subprocess.run(visual_command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                               check=True, timeout=900)
            visual_summary = json.loads(run([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", visual_result]))
            visual_tests = json.loads(run([
                "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", visual_result]))
            verify_test_result(visual_summary, visual_tests, args.simulator, VISUAL_TEST)
            visual_results.append((label, appearance, content_size, visual_result, visual_command))
    finally:
        restore_ui_settings()
    if source_identity() != sources or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source changed during the passphrase app run")
    if bundle_identity(bundle) != app_hashes or sha256(test_run) != test_run_hash:
        raise RuntimeError("Built app or test manifest changed during execution")
    if {str(path.relative_to(runner)): sha256(path)
        for path in sorted(runner.rglob("*")) if path.is_file()} != runner_hashes:
        raise RuntimeError("Passphrase UI test runner changed during execution")
    if sha256(native) != native_hash or sha256(host) != host_hash:
        raise RuntimeError("Native library or host verifier changed during execution")

    attachment = runpy.run_path(str(ROOT / "scripts/verify-ios-native-vault.py"))["attachment"]
    public_receipt = attachment(result, REQUIRED_TEST, "*passphrase-ui*", 16 * 1024)
    public_value = json.loads(public_receipt)
    frame_count, viewport = verify_public_receipt(public_value)
    (current / "passphrase-ui.json").write_bytes(public_receipt)
    qr = current / "account-qr"
    qr.mkdir()
    for index in range(1, frame_count + 1):
        pixels = attachment(result, REQUIRED_TEST, f"*passphrase-account-{index}*", 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Selected-account QR capture is not PNG")
        (qr / f"frame-{index - 1:03}.png").write_bytes(pixels)
    observed_decoder = current / "decode-observed-account-qr.swift"
    observed_decoder.write_text(observed_qr_decoder_source(frame_count))
    observed_decoder_hash = sha256(observed_decoder)
    run(["swift", observed_decoder, qr], timeout=180)
    decoded = qr / "decoded-frames.json"
    decoded_hash = sha256(decoded)
    run([host, "verify-pairing-frames", decoded, EXPECTED_CBOR], timeout=180)
    for name in ("passphrase-overlay-light", "passphrase-overlay-retry"):
        pixels = attachment(result, REQUIRED_TEST, f"*{name}*", 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Native passphrase overlay capture is not PNG")
        (current / f"{name}.png").write_bytes(pixels)
    visual_captures = []
    for label, appearance, content_size, visual_result, visual_command in visual_results:
        pixels = attachment(visual_result, VISUAL_TEST, "*passphrase-overlay-visual*", 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Native visual variant is not PNG")
        path = current / f"passphrase-overlay-{label}.png"
        path.write_bytes(pixels)
        width = int.from_bytes(pixels[16:20], "big")
        height = int.from_bytes(pixels[20:24], "big")
        visual_captures.append({
            "name": label, "appearance": appearance, "contentSize": content_size,
            "pixelWidth": width, "pixelHeight": height,
            "sha256": hashlib.sha256(pixels).hexdigest(),
            "xcresult": str(visual_result.relative_to(ROOT)), "command": visual_command,
        })
    report = {
        "schema": "seal.ios-passphrase-app-e2e.v1", "status": "pass",
        "head": head, "simulator": args.simulator, "sourceHashes": sources,
        "buildCommand": command + ["build-for-testing"], "testCommand": test_command,
        "xcresult": str(result.relative_to(ROOT)), "testRunHash": test_run_hash,
        "testRunnerHashes": runner_hashes, "installedAppHashes": app_hashes,
        "nativeLibrarySha256": native_hash, "hostVerifierSha256": host_hash,
        "expectedCborSha256": EXPECTED_CBOR_SHA256,
        "expectedCborSourceReceiptSha256": EXPECTED_RECEIPT_SHA256,
        "observedQrDecoderSha256": observed_decoder_hash,
        "decodedFramesSha256": decoded_hash, "frameCount": frame_count,
        "viewportPoints": viewport, "visualCaptures": visual_captures,
        "evidence": str((current / "native-evidence.json").relative_to(ROOT)),
        "syntheticCustodyOnly": True, "systemAuthenticationExercised": False,
        "notEstablished": [
            "LocalAuthentication or system Keychain custody", "physical-device behavior",
            "runtime network isolation", "IME memory erasure", "camera sensor capture",
        ],
    }
    def revalidate_final_inputs():
        if source_identity() != sources or run(["git", "rev-parse", "HEAD"]) != head:
            raise RuntimeError("Source changed during final passphrase verification")
        if bundle_identity(bundle) != app_hashes:
            raise RuntimeError("Built app changed during final passphrase verification")
        final_runner = {str(path.relative_to(runner)): sha256(path)
                        for path in sorted(runner.rglob("*")) if path.is_file()}
        if final_runner != runner_hashes:
            raise RuntimeError("UI test runner changed during final passphrase verification")
        verify_file_hashes({
            test_run: test_run_hash, native: native_hash, host: host_hash,
            EXPECTED_CBOR: EXPECTED_CBOR_SHA256,
            EXPECTED_RECEIPT: EXPECTED_RECEIPT_SHA256,
            observed_decoder: observed_decoder_hash, decoded: decoded_hash,
        })

    publish_checked_report(
        current / "report.json", report, revalidate_final_inputs)
    print(f"iOS passphrase app flow passed: {current / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"iOS passphrase app flow failed: {error}", file=sys.stderr)
        sys.exit(1)
