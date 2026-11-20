#!/usr/bin/env python3
"""Run the isolated iOS passphrase-wallet UI flow on the owned Simulator."""

import argparse
import atexit
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
REQUIRED_TEST = "AppFlowUITests/testPassphraseWalletNativeFlow()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")
VISUAL_TEST = "AppFlowUITests/testPassphraseOverlayVisualOnly()"
VISUAL_SELECTOR = "RunnerAppUITests/" + VISUAL_TEST.removesuffix("()")
EXPECTED_CBOR = ROOT / "artifacts/standard-ufvk-20261018/final-hidden-account/account-pairing.cbor"
EXPECTED_CBOR_SHA256 = "4002086ae0f78fb75f2dd078e0223bd0d2abec67010522f9ffa3bc3b2f7d9897"
EXPECTED_RECEIPT = ROOT / "artifacts/standard-ufvk-20261018/final-hidden-account/SOURCE-RECEIPT.json"
EXPECTED_RECEIPT_SHA256 = "307e1b53e3a828b67053043a12b691bdd3dd2ee5683069ae119d5260457a1756"
EXPECTED_NATIVE_DISPLAY = ROOT / "artifacts/standard-ufvk-20261018/final-hidden-account/native-display.json"
EXPECTED_NATIVE_DISPLAY_SHA256 = "02054087e4779631d153be644533ff2fa1ce5c04aca10b7a6d122f1744f61ed3"
EXPECTED_ACCOUNT_FRAME_COUNT = 2
HIDDEN_PRODUCER = ROOT / "artifacts/standard-ufvk-20261018/final2-hidden-producer"
HIDDEN_ROUNDTRIP = ROOT / "artifacts/standard-ufvk-20261018/final2-hidden-native-roundtrip"
HIDDEN_INPUTS = {
    HIDDEN_PRODUCER / "manifest.json": "a552a9bd476f36081ca6ac2a5ad3cbc0e0760e246df48865492d8669994d0d26",
    HIDDEN_PRODUCER / "request-frames.json": "46ddb190f98e6a398a600c94378187fce6cf56d583e0ec677b3cb04c00eb6df2",
    HIDDEN_PRODUCER / "request.cbor": "83fe42285e74b6f6032fbf8e2951edac7a6a0191d88176f58f0f709e77910c60",
    HIDDEN_PRODUCER / "original.pczt": "32fed37405c83e9db6d5b966500ce6283f9a349720ccc411dfcbd70c7bde505e",
    HIDDEN_PRODUCER / "proven-original.pczt": "be2531f301d2e72adb9ae4d559f7d7fcceb85fb24e15c5a78a2fbd7e4260bd4e",
    HIDDEN_ROUNDTRIP / "native-review.json": "f59085e4c8455e90001b9cc938e5cd7dc7eda139f831adc096865729030b07cd",
    HIDDEN_ROUNDTRIP / "response.cbor": "08687a6be3867f26ad181356010c317a73ba0a9dc4a8b3c6eae33afb977d26a9",
    HIDDEN_ROUNDTRIP / "receipt.json": "4fab58b7cd08dc2e4d1e8c4a2251448a4c2da8d24a78b1ec0391dd158dafa3c2",
}
EXPECTED_HIDDEN_RESPONSE_SHA256 = HIDDEN_INPUTS[HIDDEN_ROUNDTRIP / "response.cbor"]
EXPECTED_VENDOR_CORE_REVISION = "8b9af354adf04b5c7059ef918dc70a65d6b71e5b"
EXPECTED_VENDOR_CORE_TREE = "b7dce0e87502cdf9b43ec0ade72564012ef8072d"
COMPANION_VERIFIER_INPUTS = (
    ROOT / "artifacts/standard-ufvk-20261018/final2-companion-verifier/execution-inputs.json"
)
COMPANION_VERIFIER_INPUTS_SHA256 = "905781b91ffca44f1e1b218486b65e539fc6e92690cc8d881166ef239f52d270"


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
    return "testnet"


def build_command(simulator, build):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}",
        "-derivedDataPath", str(build), "CODE_SIGNING_ALLOWED=NO",
        "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E",
        "VAULT_APP_BUNDLE_IDENTIFIER=" + PACKAGE,
        "VAULT_E2E_FIXTURE_NETWORK=" + testnet_define(), "-parallel-testing-enabled", "NO",
    ]


def prepare_hidden_test_run(source, destination):
    review = HIDDEN_ROUNDTRIP / "native-review.json"
    verify_file_hashes({review: HIDDEN_INPUTS[review]})
    manifest = plistlib.loads(source.read_bytes())
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected passphrase UI test target")

    def resolve(value):
        if isinstance(value, dict):
            return {key: resolve(item) for key, item in value.items()}
        if isinstance(value, list):
            return [resolve(item) for item in value]
        if isinstance(value, str):
            return value.replace("__TESTROOT__", str(source.parent.resolve()))
        return value

    manifest = resolve(manifest)
    target = manifest["RunnerAppUITests"]
    target.setdefault("EnvironmentVariables", {})["VAULT_PASSPHRASE_REVIEW_JSON"] = review.read_text()
    destination.write_bytes(plistlib.dumps(manifest))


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
        "scripts/decode-qr-raster.swift", "scripts/read-fixture-network.py",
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


def verify_packaged_hidden_fixture(bundle):
    root = bundle / "vault-app-e2e/passphrase-hidden"
    expected = {
        root / "manifest.json": HIDDEN_INPUTS[HIDDEN_PRODUCER / "manifest.json"],
        root / "request-frames.json": HIDDEN_INPUTS[HIDDEN_PRODUCER / "request-frames.json"],
        root / "native-review.json": HIDDEN_INPUTS[HIDDEN_ROUNDTRIP / "native-review.json"],
    }
    verify_file_hashes(expected)
    return {path.name: expected_hash for path, expected_hash in expected.items()}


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
    if value["schema"] != "vault.ios-passphrase-app-e2e.v1" or value["syntheticCustodyOnly"] is not True \
            or value["systemAuthenticationExercised"] is not False:
        raise RuntimeError("Invalid passphrase evidence boundary")
    expected = [
        ("restored", 0, 0, 0, [], 0, 1),
        ("mismatch", 0, 0, 0, [], 4, 1),
        ("denied", 1, 1, 1, ["deny"], 4, 1),
        ("opened", 2, 2, 2, ["deny", "allow"], 0, 2),
        ("account", 2, 2, 2, ["deny", "allow"], 0, 2),
        ("firstReview", 2, 2, 2, ["deny", "allow"], 0, 2),
        ("signingDenied", 3, 3, 3, ["deny", "allow", "deny"], 0, 2),
        ("secondReview", 3, 3, 3, ["deny", "allow", "deny"], 0, 2),
        ("signed", 4, 4, 4, ["deny", "allow", "deny", "allow"], 0, 2),
        ("closed", 4, 4, 4, ["deny", "allow", "deny", "allow"], 0, 1),
    ]
    expected = [(phase, reads + 1, presented + 1, resolved + 1, ["allow", *sources], status, kind)
                for phase, reads, presented, resolved, sources, status, kind in expected]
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
        "passphraseInput", "accountQrFrames", "responseQrFrames", "viewportPoints", "cases",
    }
    if set(value) != expected_public_keys or value["schema"] != "vault.ios-passphrase-ui.v1" \
            or value["syntheticOnly"] is not True \
            or value["systemAuthenticationExercised"] is not False:
        raise RuntimeError("Invalid public passphrase UI receipt")
    frame_count = value["accountQrFrames"]
    if type(frame_count) is not int or not 1 <= frame_count <= 6:
        raise RuntimeError("Invalid public passphrase account QR frame count")
    response_count = value["responseQrFrames"]
    if type(response_count) is not int or not 1 <= response_count <= 6:
        raise RuntimeError("Invalid public passphrase response QR frame count")
    viewport = value["viewportPoints"]
    if not isinstance(viewport, dict) or set(viewport) != {"width", "height"} \
            or any(type(viewport[key]) not in (int, float) or viewport[key] <= 0 for key in viewport):
        raise RuntimeError("Invalid actual Simulator viewport")
    return frame_count, response_count, viewport


def verify_hidden_signing_evidence(value):
    if value.get("schema") != "vault.ios-passphrase-signing-app-e2e.v1":
        raise RuntimeError("Invalid hidden signing evidence schema")
    reviews = value.get("passphraseReviewCheckpoints")
    expected_reviews = [
        (3, 3, 1),
        (4, 4, 2),
    ]
    if not isinstance(reviews, list) or len(reviews) != 2:
        raise RuntimeError("Missing exact hidden review checkpoints")
    for actual, (reads, auth, calls) in zip(reviews, expected_reviews):
        expected = {
            "authenticationPresented": auth, "authenticationResolved": auth,
            "protectedReads": reads, "reviewNativeCalls": calls,
            "reviewProtectedReads": 0, "reviewPacketPresent": True,
        }
        if actual != expected:
            raise RuntimeError("Hidden review accessed keys or changed binding")
    after = value.get("passphraseAfterSign")
    if after != {
            "authenticationPresented": 5, "authenticationResolved": 5,
            "protectedReads": 5, "priorAttemptProtectedReads": 4,
            "reviewProtectedReads": 0, "signProtectedReads": 1,
            "reviewNativeCalls": 2, "finishCalls": 1, "responsePresent": True}:
        raise RuntimeError("Hidden signing did not use one fresh protected read")
    if value.get("protectedReads") != 5:
        raise RuntimeError("Hidden signing protected-read total changed")
    native = value.get("passphraseNativeReviews")
    if not isinstance(native, list) or len(native) != 2:
        raise RuntimeError("Missing exact hidden native review results")
    for result in native:
        if not isinstance(result, dict) or set(result) != {
                "status", "reviewJsonBytes", "bindingPresent"} \
                or type(result["status"]) is not int or result["status"] != 0 \
                or type(result["reviewJsonBytes"]) is not int \
                or not 1 <= result["reviewJsonBytes"] <= 128 * 1024 \
                or result["bindingPresent"] is not True:
            raise RuntimeError("Hidden native review failed or returned an empty binding")


def verify_hidden_roundtrip_receipt(value):
    if value.get("schema") != "vault.hidden-ordinary-native-roundtrip.v1" \
            or value.get("syntheticOnly") is not True or value.get("signed") is not True \
            or value.get("oneUseLeaseEnforced") is not True \
            or value.get("postSelectionProtectedReads") != 0 \
            or value.get("postApprovalProtectedReads") != 1 \
            or value.get("cleanupConfirmed") is not True \
            or value.get("responseSha256") != EXPECTED_HIDDEN_RESPONSE_SHA256:
        raise RuntimeError("Hidden native roundtrip receipt changed")
    expected_artifacts = {
        "account-pairing.cbor": EXPECTED_CBOR_SHA256,
        "original.pczt": HIDDEN_INPUTS[HIDDEN_PRODUCER / "original.pczt"],
        "proven-original.pczt": HIDDEN_INPUTS[HIDDEN_PRODUCER / "proven-original.pczt"],
        "request-frames.json": HIDDEN_INPUTS[HIDDEN_PRODUCER / "request-frames.json"],
    }
    artifacts = value.get("producerArtifacts")
    if not isinstance(artifacts, dict) or any(
            artifacts.get(name) != digest for name, digest in expected_artifacts.items()):
        raise RuntimeError("Hidden roundtrip is not bound to the expected original PCZT")


def rooted_input(path_value):
    path = (ROOT / path_value).resolve()
    try:
        path.relative_to(ROOT.resolve())
    except ValueError as error:
        raise RuntimeError("Companion verifier input leaves the frozen workspace") from error
    return path


def load_companion_verifier_inputs(path=COMPANION_VERIFIER_INPUTS,
                                   expected_sha256=COMPANION_VERIFIER_INPUTS_SHA256):
    if expected_sha256.startswith("PENDING_"):
        raise RuntimeError("Final Companion verifier input manifest is not pinned")
    verify_file_hashes({path: expected_sha256})
    value = json.loads(path.read_text())
    if value.get("schema") != "vizor.hidden-passphrase-response-verifier-inputs.v1":
        raise RuntimeError("Invalid Companion response verifier manifest schema")
    expected_keys = {
        "schema", "sourceRevision", "sourceTree", "binary", "sourceManifest", "cargo",
        "vendoredCore", "testFilter", "fixturePins", "build", "buildReceipt",
    }
    if set(value) != expected_keys:
        raise RuntimeError("Invalid Companion response verifier manifest fields")
    if not isinstance(value["sourceRevision"], str) or len(value["sourceRevision"]) != 40 \
            or not isinstance(value["sourceTree"], str) or len(value["sourceTree"]) != 40 \
            or any(character not in "0123456789abcdef"
                   for character in value["sourceRevision"] + value["sourceTree"]):
        raise RuntimeError("Invalid Companion response verifier source identity")
    if not isinstance(value["testFilter"], str) \
            or not value["testFilter"].endswith("verify_hidden_passphrase_ordinary_response"):
        raise RuntimeError("Invalid Companion response verifier test filter")
    pinned_files = {}
    for field in ("binary", "sourceManifest", "buildReceipt"):
        item = value[field]
        if not isinstance(item, dict) or set(item) != {"path", "sha256"}:
            raise RuntimeError(f"Invalid Companion verifier {field}")
        pinned_files[rooted_input(item["path"])] = item["sha256"]
    source_manifest_path = rooted_input(value["sourceManifest"]["path"])
    verify_file_hashes({source_manifest_path: value["sourceManifest"]["sha256"]})
    source_manifest = json.loads(source_manifest_path.read_text())
    if not isinstance(source_manifest, dict) or set(source_manifest) != {
            "schema", "sourceRevision", "sourceTree", "files"} \
            or source_manifest["schema"] != "vizor.companion-test-source-manifest.v1" \
            or source_manifest["sourceRevision"] != value["sourceRevision"] \
            or source_manifest["sourceTree"] != value["sourceTree"] \
            or not isinstance(source_manifest["files"], dict) \
            or not source_manifest["files"]:
        raise RuntimeError("Companion verifier source identity changed")
    required_source_paths = {
        "rust/Cargo.toml", "rust/Cargo.lock", "rust/vendor/seal/PROVENANCE.json",
        "rust/src/wallet/sync/send/producer_vectors/native_roundtrip.rs",
    }
    if not required_source_paths.issubset(source_manifest["files"]):
        raise RuntimeError("Companion verifier source manifest is incomplete")
    for source_path, source_hash in source_manifest["files"].items():
        if not isinstance(source_path, str) or not isinstance(source_hash, str) \
                or len(source_hash) != 64 \
                or any(character not in "0123456789abcdef" for character in source_hash):
            raise RuntimeError("Invalid Companion verifier source manifest entry")
    cargo = value["cargo"]
    if not isinstance(cargo, dict) or set(cargo) != {
            "manifestPath", "manifestSha256", "lockPath", "lockSha256", "features"} \
            or cargo["features"] != []:
        raise RuntimeError("Invalid Companion verifier Cargo inputs")
    pinned_files[rooted_input(cargo["manifestPath"])] = cargo["manifestSha256"]
    pinned_files[rooted_input(cargo["lockPath"])] = cargo["lockSha256"]
    vendor = value["vendoredCore"]
    if not isinstance(vendor, dict) or set(vendor) != {
            "revision", "sourceManifestPath", "sourceManifestSha256"}:
        raise RuntimeError("Invalid Companion verifier vendored-core inputs")
    if vendor["revision"] != EXPECTED_VENDOR_CORE_REVISION:
        raise RuntimeError("Companion verifier vendored-core revision changed")
    vendor_manifest_path = rooted_input(vendor["sourceManifestPath"])
    pinned_files[vendor_manifest_path] = vendor["sourceManifestSha256"]
    verify_file_hashes({vendor_manifest_path: vendor["sourceManifestSha256"]})
    vendor_manifest = json.loads(vendor_manifest_path.read_text())
    if not isinstance(vendor_manifest, dict) \
            or vendor_manifest.get("schema") != "vizor.offline-validation-snapshot.v1" \
            or vendor_manifest.get("source_repository") != "chainapsis/vizor-offline-wallet-poc" \
            or vendor_manifest.get("source_revision") != EXPECTED_VENDOR_CORE_REVISION \
            or vendor_manifest.get("source_tree") != EXPECTED_VENDOR_CORE_TREE \
            or not isinstance(vendor_manifest.get("files"), dict) \
            or not vendor_manifest["files"]:
        raise RuntimeError("Companion verifier vendored-core provenance changed")
    build = value["build"]
    if not isinstance(build, dict) or set(build) != {
            "rustcVersion", "command", "sourceManifestBeforeSha256",
            "sourceManifestAfterSha256", "headBefore", "headAfter"} \
            or not isinstance(build["rustcVersion"], str) or not build["rustcVersion"].strip() \
            or not isinstance(build["command"], list) \
            or any(not isinstance(argument, str) for argument in build["command"]) \
            or "--no-run" not in build["command"] \
            or "--message-format=json" not in build["command"] \
            or build["sourceManifestBeforeSha256"] != value["sourceManifest"]["sha256"] \
            or build["sourceManifestAfterSha256"] != value["sourceManifest"]["sha256"] \
            or build["headBefore"] != value["sourceRevision"] \
            or build["headAfter"] != value["sourceRevision"]:
        raise RuntimeError("Invalid Companion verifier build provenance")
    build_receipt_path = rooted_input(value["buildReceipt"]["path"])
    verify_file_hashes({build_receipt_path: value["buildReceipt"]["sha256"]})
    build_receipt = json.loads(build_receipt_path.read_text())
    expected_receipt_keys = {
        "schema", "sourceRevision", "sourceTree", "binary", "sourceManifest",
        "cargoArtifact", "build", "toolchain", "cargo", "vendoredCore",
        "compilerEnvironment", "testFilter", "features", "seconds", "exitCode",
        "buildJsonSha256", "buildStderrSha256", "harnessSha256",
    }
    if not isinstance(build_receipt, dict) or set(build_receipt) != expected_receipt_keys \
            or build_receipt["schema"] != "vizor.companion-frozen-test-build.v1" \
            or build_receipt["sourceRevision"] != value["sourceRevision"] \
            or build_receipt["sourceTree"] != value["sourceTree"] \
            or build_receipt["binary"] != value["binary"] \
            or build_receipt["sourceManifest"] != value["sourceManifest"] \
            or build_receipt["cargo"] != cargo \
            or build_receipt["vendoredCore"] != vendor \
            or build_receipt["build"] != build \
            or build_receipt["testFilter"] != value["testFilter"] \
            or build_receipt["features"] != cargo["features"] \
            or build_receipt["exitCode"] != 0:
        raise RuntimeError("Companion verifier build receipt changed")
    toolchain = build_receipt["toolchain"]
    expected_toolchain_keys = {
        "cargoVersion", "cargoPath", "cargoSha256", "activeToolchain",
        "rustcPath", "rustcSha256", "rustdocPath", "rustdocSha256",
        "cargoConfigFiles",
    }
    if not isinstance(toolchain, dict) or set(toolchain) != expected_toolchain_keys \
            or any(not isinstance(toolchain[field], str) or not toolchain[field].strip()
                   for field in ("cargoVersion", "cargoPath", "cargoSha256", "activeToolchain",
                                 "rustcPath", "rustcSha256", "rustdocPath", "rustdocSha256")) \
            or toolchain["cargoConfigFiles"] != []:
        raise RuntimeError("Invalid Companion verifier toolchain receipt")
    for path_field, hash_field in (
            ("cargoPath", "cargoSha256"), ("rustcPath", "rustcSha256"),
            ("rustdocPath", "rustdocSha256")):
        tool_path = Path(toolchain[path_field]).resolve()
        if not tool_path.is_absolute() or not tool_path.is_file() or not os.access(tool_path, os.X_OK):
            raise RuntimeError("Companion verifier toolchain executable is unavailable")
        pinned_files[tool_path] = toolchain[hash_field]
    compiler_environment = build_receipt["compilerEnvironment"]
    expected_environment_keys = {
        "CARGO_TARGET_DIR", "RUSTC", "RUSTDOC", "RUSTFLAGS",
        "CARGO_ENCODED_RUSTFLAGS", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
    }
    if not isinstance(compiler_environment, dict) \
            or set(compiler_environment) != expected_environment_keys \
            or compiler_environment["RUSTC"] != toolchain["rustcPath"] \
            or compiler_environment["RUSTDOC"] != toolchain["rustdocPath"] \
            or not isinstance(compiler_environment["CARGO_TARGET_DIR"], str) \
            or not Path(compiler_environment["CARGO_TARGET_DIR"]).is_absolute() \
            or any(compiler_environment[field] is not None for field in (
                "RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "RUSTC_WRAPPER",
                "RUSTC_WORKSPACE_WRAPPER")):
        raise RuntimeError("Invalid Companion verifier compiler environment")
    cargo_artifact = build_receipt["cargoArtifact"]
    if not isinstance(cargo_artifact, dict) or cargo_artifact.get("reason") != "compiler-artifact" \
            or cargo_artifact.get("features") != [] \
            or not isinstance(cargo_artifact.get("executable"), str) \
            or build["command"][0] != toolchain["cargoPath"]:
        raise RuntimeError("Invalid Companion verifier Cargo artifact")
    fixture = value["fixturePins"]
    expected_fixture_keys = {
        "producerRevision", "pairingSha256", "manifestSha256", "requestSha256",
        "originalSha256", "provenOriginalSha256", "signatureCount", "network",
    }
    if not isinstance(fixture, dict) or set(fixture) != expected_fixture_keys:
        raise RuntimeError("Invalid Companion verifier fixture pins")
    if fixture["producerRevision"] != value["sourceRevision"]:
        raise RuntimeError("Companion verifier and fixture revisions differ")
    expected_fixture = {
        "pairingSha256": EXPECTED_CBOR_SHA256,
        "manifestSha256": HIDDEN_INPUTS[HIDDEN_PRODUCER / "manifest.json"],
        "requestSha256": HIDDEN_INPUTS[HIDDEN_PRODUCER / "request.cbor"],
        "originalSha256": HIDDEN_INPUTS[HIDDEN_PRODUCER / "original.pczt"],
        "provenOriginalSha256": HIDDEN_INPUTS[HIDDEN_PRODUCER / "proven-original.pczt"],
    }
    if any(fixture[key] != expected for key, expected in expected_fixture.items()):
        raise RuntimeError("Companion verifier fixture pins changed")
    if fixture["network"] != "testnet" or type(fixture["signatureCount"]) is not int \
            or fixture["signatureCount"] <= 0:
        raise RuntimeError("Companion verifier fixture metadata changed")
    verify_file_hashes(pinned_files)
    if not os.access(rooted_input(value["binary"]["path"]), os.X_OK):
        raise RuntimeError("Companion response verifier binary is not executable")
    return value, pinned_files


def verify_fresh_hidden_response(response, output, verifier_inputs):
    response_hash = sha256(response)
    fixture = verifier_inputs["fixturePins"]
    binary = rooted_input(verifier_inputs["binary"]["path"])
    if output.exists():
        raise RuntimeError("Companion verification output directory must be fresh")
    environment = {
        key: os.environ[key] for key in ("HOME", "PATH", "TMPDIR", "DYLD_LIBRARY_PATH")
        if key in os.environ
    }
    environment.update({
        "VIZOR_HIDDEN_ORDINARY_FIXTURE_DIR": str(HIDDEN_PRODUCER),
        "VIZOR_HIDDEN_ORDINARY_RESPONSE": str(response.resolve()),
        "VIZOR_HIDDEN_ORDINARY_VERIFY_DIR": str(output.resolve()),
        "VIZOR_HIDDEN_ACCOUNT_PAIRING": str(EXPECTED_CBOR.resolve()),
        "VIZOR_HIDDEN_ACCOUNT_PAIRING_SHA256": EXPECTED_CBOR_SHA256,
        "VIZOR_HIDDEN_PRODUCER_SOURCE_REVISION": fixture["producerRevision"],
    })
    result = subprocess.run(
        [str(binary), "--exact", verifier_inputs["testFilter"], "--nocapture"],
        cwd=ROOT, env=environment, capture_output=True, text=True, timeout=300)
    execution_log = output.parent / f"{output.name}-execution.log"
    log_bytes = (result.stdout + result.stderr).encode()
    if execution_log.exists() or len(log_bytes) > 256 * 1024:
        raise RuntimeError("Companion response verifier log is not bounded and fresh")
    execution_log.write_bytes(log_bytes)
    if result.returncode:
        raise RuntimeError("Companion rejected the fresh hidden response")
    if "test result: ok. 1 passed; 0 failed;" not in result.stdout:
        raise RuntimeError("Companion response verifier did not run exactly one test")
    receipt_path = output / "verification.json"
    if not receipt_path.is_file() or receipt_path.stat().st_size > 64 * 1024:
        raise RuntimeError("Companion did not produce bounded response verification")
    receipt = json.loads(receipt_path.read_text())
    expected_keys = {
        "schema", "status", "producer_commit", "fixture_manifest_sha256", "request_sha256",
        "original_sha256", "proven_original_sha256", "response_sha256", "effect_hash", "txid",
        "transaction_bytes", "signature_count", "source", "claim",
    }
    if set(receipt) != expected_keys \
            or receipt["schema"] != "vizor.hidden-passphrase-ordinary.actual-producer-verification.v1" \
            or receipt["status"] != "pass" \
            or receipt["producer_commit"] != fixture["producerRevision"] \
            or receipt["fixture_manifest_sha256"] != fixture["manifestSha256"] \
            or receipt["request_sha256"] != fixture["requestSha256"] \
            or receipt["original_sha256"] != fixture["originalSha256"] \
            or receipt["proven_original_sha256"] != fixture["provenOriginalSha256"] \
            or receipt["response_sha256"] != response_hash \
            or receipt["signature_count"] != fixture["signatureCount"] \
            or receipt["effect_hash"] != receipt["txid"]:
        raise RuntimeError("Companion response verification receipt changed")
    source = receipt["source"]
    if not isinstance(source, dict) or set(source) != {
            "repository", "commit", "source_kind", "files"} \
            or source["repository"] != "chainapsis/vizor-wallet-offline-companion" \
            or source["commit"] != verifier_inputs["sourceRevision"] \
            or source["source_kind"] != "committed private Companion source" \
            or not isinstance(source["files"], list) or len(source["files"]) != 12:
        raise RuntimeError("Companion response verification source changed")
    frozen_source = json.loads(rooted_input(
        verifier_inputs["sourceManifest"]["path"]).read_text())["files"]
    observed_source = {}
    for artifact in source["files"]:
        if not isinstance(artifact, dict) or set(artifact) != {"path", "bytes", "sha256"} \
                or not isinstance(artifact["path"], str) \
                or type(artifact["bytes"]) is not int or artifact["bytes"] <= 0 \
                or not isinstance(artifact["sha256"], str) or len(artifact["sha256"]) != 64 \
                or any(character not in "0123456789abcdef" for character in artifact["sha256"]) \
                or artifact["path"] in observed_source:
            raise RuntimeError("Companion response verification source artifact changed")
        observed_source[artifact["path"]] = artifact["sha256"]
    if any(frozen_source.get(path) != digest for path, digest in observed_source.items()) \
            or type(receipt["transaction_bytes"]) is not int \
            or receipt["transaction_bytes"] <= 0 \
            or any(not isinstance(receipt[field], str) or len(receipt[field]) != 64
                   for field in ("effect_hash", "txid")):
        raise RuntimeError("Companion response verification values changed")
    return response_hash, receipt_path, sha256(receipt_path), execution_log, sha256(execution_log)


def verify_native_display(value):
    if not isinstance(value, dict) or set(value) != {
            "ok", "kind", "protocolVersion", "network", "accountIndex", "frames", "walletStartHeight"}:
        raise RuntimeError("Invalid selected-account native display manifest")
    if value["ok"] is not True or value["kind"] != "account" \
            or value["protocolVersion"] != 2 or value["network"] != "testnet" \
            or value["accountIndex"] != 0 or value["walletStartHeight"] is not None:
        raise RuntimeError("Selected-account native display metadata changed")
    frames = value["frames"]
    if not isinstance(frames, list) or len(frames) != EXPECTED_ACCOUNT_FRAME_COUNT:
        raise RuntimeError("Selected-account native display frame count changed")
    for frame in frames:
        if not isinstance(frame, dict) or set(frame) != {"size", "modules"} \
                or type(frame["size"]) is not int or not 1 <= frame["size"] <= 177 \
                or not isinstance(frame["modules"], str) \
                or len(frame["modules"]) != frame["size"] * frame["size"] \
                or set(frame["modules"]) - {"0", "1"}:
            raise RuntimeError("Invalid selected-account native display frame")
    return len(frames)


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
    if sha256(EXPECTED_NATIVE_DISPLAY) != EXPECTED_NATIVE_DISPLAY_SHA256:
        raise RuntimeError("Expected selected-account native display changed")
    expected_frame_count = verify_native_display(json.loads(EXPECTED_NATIVE_DISPLAY.read_text()))
    verify_file_hashes(HIDDEN_INPUTS)
    verify_hidden_roundtrip_receipt(json.loads((HIDDEN_ROUNDTRIP / "receipt.json").read_text()))
    companion_inputs, companion_input_files = load_companion_verifier_inputs()
    companion_inputs_hash = sha256(COMPANION_VERIFIER_INPUTS)
    host = ROOT / "target/debug/vault-test-host"
    if not host.is_file():
        raise RuntimeError("Missing frozen vault-test-host verifier")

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
    test_run = current / "PassphraseFlow.xctestrun"
    prepare_hidden_test_run(test_runs[0], test_run)
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    app_hashes = bundle_identity(bundle)
    packaged_hidden_fixture = verify_packaged_hidden_fixture(bundle)
    runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    runner_hashes = {str(path.relative_to(runner)): sha256(path)
                     for path in sorted(runner.rglob("*")) if path.is_file()}
    if not runner_hashes:
        raise RuntimeError("Missing passphrase UI test runner")
    test_run_hash = sha256(test_run)
    native = ROOT / "app/ios/Native/iphonesimulator/libvault_mobile.a"
    native_hash = sha256(native)
    host_hash = sha256(host)

    uninstall_isolated_app(args.simulator)
    run(["xcrun", "simctl", "install", args.simulator, bundle])
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if bundle_identity(installed) != app_hashes:
        raise RuntimeError("Installed passphrase app differs from the build")
    data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_file = data / "Documents/vault-ios-passphrase-e2e.json"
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
    evidence_file = data / "Documents/vault-ios-passphrase-e2e.json"
    if not evidence_file.is_file() or not 1 <= evidence_file.stat().st_size <= 64 * 1024:
        raise RuntimeError("Missing bounded passphrase ownership evidence")
    evidence = json.loads(evidence_file.read_text())
    verify_evidence(evidence)
    shutil.copyfile(evidence_file, current / "native-evidence.json")
    signing_evidence_source = data / "Documents/vault-app-e2e-evidence.json"
    signed_response_source = data / "Documents/vault-app-e2e-signed-response.cbor"
    if not signing_evidence_source.is_file() or signing_evidence_source.stat().st_size > 256 * 1024:
        raise RuntimeError("Missing bounded hidden signing evidence")
    signing_evidence = json.loads(signing_evidence_source.read_text())
    verify_hidden_signing_evidence(signing_evidence)
    signing_evidence_path = current / "hidden-signing-evidence.json"
    shutil.copyfile(signing_evidence_source, signing_evidence_path)
    signing_evidence_hash = sha256(signing_evidence_path)
    if not signed_response_source.is_file() \
            or not 1 <= signed_response_source.stat().st_size <= 192 * 1024:
        raise RuntimeError("Missing bounded fresh hidden signed response")
    signed_response = current / "hidden-response.cbor"
    shutil.copyfile(signed_response_source, signed_response)
    companion_verification_dir = current / "companion-response-verification"
    (hidden_response_hash, companion_verification_receipt,
     companion_verification_receipt_hash, companion_verification_log,
     companion_verification_log_hash) = verify_fresh_hidden_response(
         signed_response, companion_verification_dir, companion_inputs)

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
    frame_count, response_frame_count, viewport = verify_public_receipt(public_value)
    if frame_count != expected_frame_count:
        raise RuntimeError("Captured selected-account QR cycle differs from the native display")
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
    response_qr = current / "response-qr"
    response_qr.mkdir()
    for index in range(1, response_frame_count + 1):
        pixels = attachment(
            result, REQUIRED_TEST,
            f"*passphrase-hidden-signed-response-frame-{index:03d}*", 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Hidden response QR capture is not PNG")
        (response_qr / f"frame-{index - 1:03}.png").write_bytes(pixels)
    response_decoder = current / "decode-observed-response-qr.swift"
    response_decoder.write_text(observed_qr_decoder_source(response_frame_count))
    response_decoder_hash = sha256(response_decoder)
    run(["swift", response_decoder, response_qr], timeout=180)
    response_decoded = response_qr / "decoded-frames.json"
    response_decoded_hash = sha256(response_decoded)
    run([host, "verify-response-transport", response_decoded, signed_response], timeout=180)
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
        "schema": "vault.ios-passphrase-app-e2e.v1", "status": "pass",
        "head": head, "simulator": args.simulator, "sourceHashes": sources,
        "buildCommand": command + ["build-for-testing"], "testCommand": test_command,
        "xcresult": str(result.relative_to(ROOT)), "testRunHash": test_run_hash,
        "testRunnerHashes": runner_hashes, "installedAppHashes": app_hashes,
        "nativeLibrarySha256": native_hash, "hostVerifierSha256": host_hash,
        "expectedCborSha256": EXPECTED_CBOR_SHA256,
        "expectedCborSourceReceiptSha256": EXPECTED_RECEIPT_SHA256,
        "expectedNativeDisplaySha256": EXPECTED_NATIVE_DISPLAY_SHA256,
        "observedQrDecoderSha256": observed_decoder_hash,
        "decodedFramesSha256": decoded_hash, "frameCount": frame_count,
        "hiddenRequestSha256": HIDDEN_INPUTS[HIDDEN_PRODUCER / "request-frames.json"],
        "hiddenNativeReviewSha256": HIDDEN_INPUTS[HIDDEN_ROUNDTRIP / "native-review.json"],
        "hiddenRoundtripReceiptSha256": HIDDEN_INPUTS[HIDDEN_ROUNDTRIP / "receipt.json"],
        "hiddenReferenceResponseSha256": EXPECTED_HIDDEN_RESPONSE_SHA256,
        "hiddenResponseSha256": hidden_response_hash,
        "companionVerifierInputsSha256": companion_inputs_hash,
        "companionResponseVerification": str(companion_verification_receipt.relative_to(ROOT)),
        "companionResponseVerificationSha256": companion_verification_receipt_hash,
        "companionResponseVerificationLog": str(companion_verification_log.relative_to(ROOT)),
        "companionResponseVerificationLogSha256": companion_verification_log_hash,
        "hiddenResponseQrFrames": response_frame_count,
        "hiddenResponseDecoderSha256": response_decoder_hash,
        "hiddenResponseDecodedFramesSha256": response_decoded_hash,
        "packagedHiddenFixture": packaged_hidden_fixture,
        "viewportPoints": viewport, "visualCaptures": visual_captures,
        "evidence": str((current / "native-evidence.json").relative_to(ROOT)),
        "hiddenSigningEvidence": str(signing_evidence_path.relative_to(ROOT)),
        "hiddenSigningEvidenceSha256": signing_evidence_hash,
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
        if verify_packaged_hidden_fixture(bundle) != packaged_hidden_fixture:
            raise RuntimeError("Packaged hidden fixture changed during final verification")
        final_runner = {str(path.relative_to(runner)): sha256(path)
                        for path in sorted(runner.rglob("*")) if path.is_file()}
        if final_runner != runner_hashes:
            raise RuntimeError("UI test runner changed during final passphrase verification")
        verify_file_hashes({
            test_run: test_run_hash, native: native_hash, host: host_hash,
            EXPECTED_CBOR: EXPECTED_CBOR_SHA256,
            EXPECTED_RECEIPT: EXPECTED_RECEIPT_SHA256,
            EXPECTED_NATIVE_DISPLAY: EXPECTED_NATIVE_DISPLAY_SHA256,
            COMPANION_VERIFIER_INPUTS: companion_inputs_hash,
            observed_decoder: observed_decoder_hash, decoded: decoded_hash,
            signing_evidence_path: signing_evidence_hash,
            signed_response: hidden_response_hash,
            companion_verification_receipt: companion_verification_receipt_hash,
            companion_verification_log: companion_verification_log_hash,
            response_decoder: response_decoder_hash,
            response_decoded: response_decoded_hash,
            **companion_input_files,
            **HIDDEN_INPUTS,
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
