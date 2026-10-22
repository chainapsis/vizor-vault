#!/usr/bin/env python3
"""Generate, inject, and verify the iOS source-part boundary recovery lane."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.chainapsis.seal.e2e"
OWNED_SIMULATOR = "53B16394-4442-496F-9589-E6FF31BACCA8"
TEST = "AppFlowUITests/testIOSSourcePartBoundaryRecovery()"
SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSourcePartBoundaryRecovery"
TESTNET_FIXTURE_NETWORK = "testnet"
MANIFEST_SHA256 = "c8ce39881b40c5c313bd3c794af2a2a0eba0939d39eb4c0fad8cdaa1943be919"
EXPECTED_REVIEW_SHA256 = "b98d08ce8b22623cd9ad618b80af28541699fd1f59c19e886773232e121cd773"
CASES = (
    ("at-source-limit", 128, 163, 49_783,
     "86e1c5129e033750739dc3e151e5afa69a63f75ba070a2a1c1e72cebee9c2dc7", "review", False),
    ("over-source-limit", 129, 162, 49_914,
     "6ed1f94b9d2b99427cdff540e93673695d5b01adc48ab2b6135cbf80bdfd830e", "transport_limit", True),
    ("recovery-request", 104, 200, 48_143,
     "fa25fb21044b0f7ca65dcfea9e3fb4d55b74decdec61cd9f889e8bf651334673", "review", False),
)
BINDING_FIELDS = {
    "handle", "requestId", "requestDigest", "accountCommitment",
    "reviewHash", "effectHash", "shieldedSighash",
}


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def is_hex64(value):
    return isinstance(value, str) and len(value) == 64 and all(c in "0123456789abcdef" for c in value)


def regular_bytes(path, maximum, *, allow_empty=False):
    path = Path(path)
    before = path.lstat()
    minimum = 0 if allow_empty else 1
    if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or not minimum <= before.st_size <= maximum:
        raise RuntimeError(f"Unsafe or invalid file: {path}")
    data = path.read_bytes()
    after = path.lstat()
    identity = lambda value: (value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns)
    if len(data) != before.st_size or identity(before) != identity(after):
        raise RuntimeError(f"File changed while reading: {path}")
    return data


def require_real_directory(path, label):
    path = Path(path)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or path.is_symlink():
        raise RuntimeError(f"{label} must be a real directory")
    return path


def validate_fixture_root(root):
    root = require_real_directory(root, "Source-part fixture root")
    inventory = sorted(str(path.relative_to(root)) for path in root.rglob("*") if path.is_file())
    expected_inventory = [
        "at-source-limit/frames.json", "expected-review.json", "manifest.json",
        "over-source-limit/frames.json", "recovery-request/frames.json", "request.cbor",
    ]
    if inventory != expected_inventory or any(path.is_symlink() for path in root.rglob("*")):
        raise RuntimeError("Source-part fixture inventory changed")
    manifest_data = regular_bytes(root / "manifest.json", 4 * 1024)
    if len(manifest_data) != 1_769 or sha256(manifest_data) != MANIFEST_SHA256:
        raise RuntimeError("Source-part manifest digest changed")
    manifest = json.loads(manifest_data)
    expected_keys = {
        "cases", "expectedReviewSha256", "notEstablished", "requestBytes", "requestSha256",
        "requiredSignatures", "sameCanonicalRequestForEveryCarrier", "schema", "scope",
        "sourceCase", "sourceIndexSha256", "sourcePartLimit", "sourceProducerCommit", "syntheticOnly",
    }
    if (not isinstance(manifest, dict) or set(manifest) != expected_keys
            or manifest.get("schema") != "seal.source-part-boundary-fixtures.v1"
            or manifest.get("syntheticOnly") is not True or manifest.get("sourcePartLimit") != 128
            or manifest.get("requestBytes") != 20_783
            or manifest.get("requestSha256") != "56f1db9a11d326c9322209b42bb0ead937a5383ee29841571fabc1710b22fd3f"
            or manifest.get("requiredSignatures") != 17
            or manifest.get("sameCanonicalRequestForEveryCarrier") is not True
            or manifest.get("sourceCase") != "test-immediate-17"
            or manifest.get("sourceIndexSha256") != "4138c8c78fcf503587eb33f86f3a621c71c5451b6f202d4338543cd675a48dd3"
            or manifest.get("sourceProducerCommit") != "cee14604d3e6ef7855f44a277ce63f9303a1183e"
            or manifest.get("expectedReviewSha256") != EXPECTED_REVIEW_SHA256):
        raise RuntimeError("Invalid source-part manifest")
    records = manifest.get("cases")
    if not isinstance(records, list) or len(records) != len(CASES):
        raise RuntimeError("Invalid source-part case list")
    for record, (name, count, fragment_bytes, frames_bytes, digest, admission, first_rejects) in zip(records, CASES):
        expected = {
            "appAdmission": admission, "case": name, "firstFrameRejects": first_rejects,
            "fragmentDataBytes": fragment_bytes, "frames": f"{name}/frames.json",
            "framesSha256": digest, "primarySourceParts": count,
        }
        if record != expected:
            raise RuntimeError(f"Source-part manifest record changed for {name}")
        frame_data = regular_bytes(root / name / "frames.json", 64 * 1024)
        if len(frame_data) != frames_bytes or sha256(frame_data) != digest:
            raise RuntimeError(f"Source-part carrier changed for {name}")
        carrier = json.loads(frame_data)
        if (not isinstance(carrier, dict)
                or set(carrier) != {"fragmentDataBytes", "frames", "primarySourceParts", "schema", "syntheticOnly"}
                or carrier.get("schema") != "seal.source-part-carrier.v1"
                or carrier.get("syntheticOnly") is not True
                or carrier.get("fragmentDataBytes") != fragment_bytes
                or carrier.get("primarySourceParts") != count
                or not isinstance(carrier.get("frames"), list) or len(carrier["frames"]) != count):
            raise RuntimeError(f"Invalid source-part carrier for {name}")
        for frame in carrier["frames"]:
            if not isinstance(frame, str) or not 1 <= len(frame.encode("ascii")) <= 4096:
                raise RuntimeError(f"Invalid public QR fragment for {name}")
    request = regular_bytes(root / "request.cbor", 32 * 1024)
    if len(request) != manifest["requestBytes"] or sha256(request) != manifest["requestSha256"]:
        raise RuntimeError("Generated request identity changed")
    review_data = regular_bytes(root / "expected-review.json", 16 * 1024)
    if len(review_data) != 7_730 or sha256(review_data) != EXPECTED_REVIEW_SHA256:
        raise RuntimeError("Expected review identity changed")
    review = json.loads(review_data)
    if (not isinstance(review, dict) or review.get("network") != "testnet"
            or review.get("schema_version") != 2 or review.get("review_hash") !=
            "9719642f1baf8e6ee6f713ec582925066a380ea26d87893241d2fe3a61787b83"
            or not isinstance(review.get("required_signatures"), list)
            or len(review["required_signatures"]) != 17):
        raise RuntimeError("Invalid expected source-part review")
    return manifest, review


def claim_output_directory(value):
    artifacts = require_real_directory(ROOT / "artifacts", "Artifact root")
    output = Path(os.path.abspath(value if Path(value).is_absolute() else ROOT / value))
    if output.parent != artifacts or not output.name:
        raise RuntimeError("Output must be a new direct child of ROOT/artifacts")
    if output.exists() or output.is_symlink():
        raise RuntimeError("Output directory must be fresh")
    output.mkdir(mode=0o700)
    return output


def hashes(paths, base, *, allow_empty=False):
    result = {}
    for path in sorted((Path(item) for item in paths), key=str):
        if path.is_file():
            result[str(path.relative_to(base))] = sha256(regular_bytes(path, 64 * 1024 * 1024, allow_empty=allow_empty))
    return result


def source_identity():
    basic = runpy.run_path(str(ROOT / "scripts/verify-ios-app.py"))["source_identity"]()
    extra = [
        ROOT / "scripts/verify-ios-source-parts.py",
        ROOT / "scripts/test-verify-ios-source-parts.py",
    ]
    extra += [
        path for path in (ROOT / "fixtures/native-immediate-producer").rglob("*") if path.is_file()
    ]
    basic.update(hashes(extra, ROOT))
    return dict(sorted(basic.items()))


def tree_identity(directory):
    directory = require_real_directory(directory, "UI test runner")
    if any(path.is_symlink() for path in directory.rglob("*")):
        raise RuntimeError("UI test runner must not contain symlinks")
    identity = hashes(directory.rglob("*"), directory, allow_empty=True)
    if not identity:
        raise RuntimeError("Missing UI test runner files")
    return identity


def app_identity(bundle):
    bundle = Path(bundle)
    info = plistlib.loads(regular_bytes(bundle / "Info.plist", 4 * 1024 * 1024))
    fixture = bundle / "seal-app-e2e/source-parts"
    if info.get("CFBundleIdentifier") != PACKAGE or any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("Refusing an unsafe or unrelated app bundle")
    validate_fixture_root(fixture)
    return hashes(bundle.rglob("*"), bundle, allow_empty=True)


def build_command(simulator, build):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}", "-derivedDataPath", str(build),
        "CODE_SIGNING_ALLOWED=NO", "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E",
        f"VAULT_APP_BUNDLE_IDENTIFIER={PACKAGE}", f"VAULT_E2E_FIXTURE_NETWORK={TESTNET_FIXTURE_NETWORK}",
        "-parallel-testing-enabled", "NO",
    ]


def verify_build_command(command):
    definitions = [part.removeprefix("VAULT_E2E_FIXTURE_NETWORK=") for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")]
    if definitions != [TESTNET_FIXTURE_NETWORK]:
        raise RuntimeError("Source-part lane requires one exact Testnet public-fixture input")
    return sha256(definitions[0].encode())


def _remaining(value, maximum):
    return type(value) is int and 1 <= value <= maximum


def _progress(value, handle, unique, expected):
    return (isinstance(value, dict)
            and set(value) == {"ok", "handle", "status", "uniqueFragments", "expectedFragments", "remainingMs"}
            and value.get("ok") is True and value.get("handle") == handle
            and value.get("status") == "incomplete" and value.get("uniqueFragments") == unique
            and value.get("expectedFragments") == expected and _remaining(value.get("remainingMs"), 120_000))


def verify_evidence(evidence, manifest, expected_review):
    required = {
        "schema", "captureBoundary", "fixture", "expectedReviewSha256", "baseline", "totals", "deltas",
        "captures", "owners", "cameraStopProtectedReads", "sharedSpendCameraStops",
        "sharedSpendRenderEvents", "authenticationEvents", "cameraAuthorization",
    }
    if not isinstance(evidence, dict) or set(evidence) != required \
            or evidence.get("schema") != "seal.ios-source-part-boundary.v1" \
            or evidence.get("captureBoundary") != "native-camera-completion" \
            or evidence.get("fixture") != manifest \
            or evidence.get("expectedReviewSha256") != EXPECTED_REVIEW_SHA256:
        raise RuntimeError("Invalid iOS source-part evidence schema or fixture identity")
    if evidence.get("cameraAuthorization") != 3:
        raise RuntimeError("Source-part run did not retain authorized camera access")
    keys = {"protectedReads", "authenticationEvents", "cameraStops", "renderEvents", "runtimeEvents"}
    baseline, totals, deltas = evidence["baseline"], evidence["totals"], evidence["deltas"]
    if not all(isinstance(item, dict) for item in (baseline, totals, deltas)) \
            or set(baseline) != keys or set(deltas) != keys or set(totals) != keys | {"nativeCreations"}:
        raise RuntimeError("Invalid source-part counter schema")
    if any(type(value) is not int or value < 0 for value in [*baseline.values(), *totals.values(), *deltas.values()]):
        raise RuntimeError("Invalid source-part counter value")
    if any(totals[key] - baseline[key] != deltas[key] for key in keys):
        raise RuntimeError("Source-part counters do not preserve baseline deltas")
    if totals["nativeCreations"] != 1 or deltas != {
        "protectedReads": 2, "authenticationEvents": 4, "cameraStops": 2,
        "renderEvents": 0, "runtimeEvents": 237,
    } or evidence["sharedSpendRenderEvents"] != []:
        raise RuntimeError("Unexpected source-part custody or terminal counts")

    captures = evidence["captures"]
    if not isinstance(captures, list) or len(captures) != 3:
        raise RuntimeError("Expected exact 128, 129-rejection, and 104 scan owners")
    handles = []
    for capture in captures:
        if not isinstance(capture, dict) or set(capture) != {"handle", "responses"} or not is_hex64(capture["handle"]):
            raise RuntimeError("Invalid source-part capture")
        handles.append(capture["handle"])
    if len(set(handles)) != 3:
        raise RuntimeError("Source-part recovery reused a native owner")
    for capture, count in ((captures[0], 128), (captures[2], 104)):
        responses = capture["responses"]
        if not isinstance(responses, list) or len(responses) != count:
            raise RuntimeError("Accepted source-part response count changed")
        if any(not _progress(value, capture["handle"], unique, count)
               for unique, value in enumerate(responses[:-1], 1)):
            raise RuntimeError("Accepted source-part progress sequence changed")
        if responses[-1] != {"ok": True, "handle": capture["handle"], "status": "sharedSpendAccepted"}:
            raise RuntimeError("Accepted source-part terminal response changed")
    if captures[1]["responses"] != [{"ok": False, "error": "camera_native"}]:
        raise RuntimeError("129-source-part carrier did not reject on its first frame")

    owners = evidence["owners"]
    if not isinstance(owners, list) or len(owners) != 3:
        raise RuntimeError("Missing bounded per-owner runtime aggregates")
    expected_counts = [
        ("at-source-limit", 128, 130, {"scanProgress": 127, "scanReady": 1, "review": 1, "revoked": 1}),
        ("over-source-limit", 129, 1, {"error": 1}),
        ("recovery-request", 104, 106, {"scanProgress": 103, "scanReady": 1, "review": 1, "revoked": 1}),
    ]
    for index, (case, expected_parts, event_count, phase_counts) in enumerate(expected_counts):
        owner = owners[index]
        expected_owner_keys = {
            "case", "handle", "id", "eventCount", "phaseCounts", "firstProgress", "lastProgress",
            "scanReady", "review", "error", "revoked", "terminal",
        }
        if not isinstance(owner, dict) or set(owner) != expected_owner_keys \
                or owner.get("case") != case or owner.get("handle") != handles[index] \
                or not is_hex64(owner.get("id")) or owner.get("eventCount") != event_count \
                or owner.get("phaseCounts") != phase_counts or owner.get("terminal") is not True:
            raise RuntimeError(f"Invalid runtime aggregate for {case}")
        if index == 1:
            if (owner["firstProgress"] is not None or owner["lastProgress"] is not None
                    or owner["scanReady"] is not None or owner["review"] is not None
                    or owner["revoked"] is not None or owner["error"] != {"code": "resource_limit"}):
                raise RuntimeError("Over-limit request crossed the transport rejection boundary")
            continue
        first, last = owner["firstProgress"], owner["lastProgress"]
        if (not isinstance(first, dict) or not isinstance(last, dict)
                or first.get("uniqueFragments") != 1 or last.get("uniqueFragments") != expected_parts - 1
                or first.get("expectedFragments") != expected_parts
                or last.get("expectedFragments") != expected_parts
                or not _remaining(first.get("remainingMs"), 120_000)
                or not _remaining(last.get("remainingMs"), 120_000)):
            raise RuntimeError(f"Invalid bounded progress receipts for {case}")
        ready, review = owner["scanReady"], owner["review"]
        if (not isinstance(ready, dict) or set(ready) != {"handle", "remainingMs"}
                or ready.get("handle") != handles[index] or not _remaining(ready.get("remainingMs"), 300_000)
                or not isinstance(review, dict) or set(review) != {"review", "binding", "remainingMs"}
                or review.get("review") != expected_review or not _remaining(review.get("remainingMs"), 300_000)
                or not isinstance(review.get("binding"), dict) or set(review["binding"]) != BINDING_FIELDS
                or review["binding"].get("handle") != handles[index]
                or any(not is_hex64(review["binding"].get(field)) for field in BINDING_FIELDS)
                or owner["error"] is not None or owner["revoked"] != {}):
            raise RuntimeError(f"Accepted request did not reach and cancel the verified review for {case}")

    stops = evidence["sharedSpendCameraStops"]
    if stops != [
        {"handle": handles[0], "wasRunning": True, "confirmed": True},
        {"handle": handles[2], "wasRunning": True, "confirmed": True},
    ]:
        raise RuntimeError("Accepted owners did not each acknowledge camera stop")
    if evidence["cameraStopProtectedReads"] != [
        {"handle": handles[0], "protectedReads": baseline["protectedReads"]},
        {"handle": handles[2], "protectedReads": baseline["protectedReads"] + 1},
    ]:
        raise RuntimeError("Protected review reads did not begin after each camera-stop acknowledgement")
    auth = evidence["authenticationEvents"]
    if not isinstance(auth, list) or len(auth) != 4:
        raise RuntimeError("Expected two exact review authentication sequences")
    sequences = []
    for offset in (0, 2):
        sequence = auth[offset].get("sequence") if isinstance(auth[offset], dict) else None
        if type(sequence) is not int or auth[offset:offset + 2] != [
            {"sequence": sequence, "event": "presented"},
            {"sequence": sequence, "event": "resolved", "source": "allow"},
        ]:
            raise RuntimeError("Unexpected source-part authentication sequence")
        sequences.append(sequence)
    if sequences[0] == sequences[1]:
        raise RuntimeError("Recovery review reused an authentication sequence")


def verify_test_result(summary, tests, simulator):
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("Focused source-part UI test did not pass exactly once")
    configurations, devices = summary.get("devicesAndConfigurations", []), tests.get("devices", [])
    if len(configurations) != 1 or len(devices) != 1:
        raise RuntimeError("Expected one exact Simulator configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("Focused source-part UI result was missing, failed, or skipped")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("Test result does not match the task-owned Simulator")
    cases = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != TEST or cases[0].get("result") != "Passed":
        raise RuntimeError("Unexpected focused source-part selector result")


def run(command, timeout=60, optional=False, env=None):
    result = subprocess.run([str(item) for item in command], cwd=ROOT, capture_output=True, text=True,
                            timeout=timeout, env=env)
    if result.returncode and not optional:
        raise RuntimeError(f"{Path(str(command[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip() if result.returncode == 0 else None


def preserve_failure(output, simulator, expected_app, stage, detail):
    record = {"schema": "seal.ios-source-part-failure.v1", "stage": stage, "detail": detail,
              "installedAppMatchesBuild": False, "nativeEvidence": None, "captureErrors": []}
    try:
        installed = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        record["installedAppMatchesBuild"] = app_identity(installed) == expected_app
    except Exception as error:
        record["captureErrors"].append(f"installed-app: {type(error).__name__}: {error}")
    try:
        data = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        source = data / "Documents/seal-ios-source-parts-evidence.json"
        if source.exists() or source.is_symlink():
            payload = regular_bytes(source, 512 * 1024)
            target = output / "native-evidence.failed.json"
            target.write_bytes(payload)
            record["nativeEvidence"] = str(target.relative_to(ROOT))
    except Exception as error:
        record["captureErrors"].append(f"native-evidence: {type(error).__name__}: {error}")
    path = output / "failure.json"
    path.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.simulator != OWNED_SIMULATOR:
        raise RuntimeError("This lane is restricted to its task-owned BASIC Simulator")
    output = claim_output_directory(args.output)
    resources = json.loads(regular_bytes(ROOT / "artifacts/platform-test-resources.json", 64 * 1024))
    if resources.get("ios_basic_simulator", {}).get("id") != OWNED_SIMULATOR:
        raise RuntimeError("Task-owned Simulator registry changed")
    head = run(["git", "rev-parse", "HEAD"])
    source_before = source_identity()

    fixture = output / "generated-source-parts"
    with (output / "generate.log").open("x") as log:
        subprocess.run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                        "source-part-boundary-fixtures", fixture], cwd=ROOT,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=300)
    manifest, expected_review = validate_fixture_root(fixture)
    fixture_before = hashes(fixture.rglob("*"), fixture)

    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device.get("udid") == args.simulator]
    if len(matches) != 1:
        raise RuntimeError("Task-owned BASIC Simulator is unavailable")
    if matches[0].get("state") == "Shutdown":
        run(["xcrun", "simctl", "boot", args.simulator])
    run(["xcrun", "simctl", "bootstatus", args.simulator, "-b"], timeout=180)

    build = output / "build"
    command = build_command(args.simulator, build)
    define_sha256 = verify_build_command(command)
    environment = os.environ.copy()
    environment["VAULT_E2E_FIXTURE_NETWORK"] = TESTNET_FIXTURE_NETWORK
    with (output / "build.log").open("x") as log:
        subprocess.run(command + ["build-for-testing"], cwd=ROOT, env=environment,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    if source_identity() != source_before or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during build")
    manifests = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact AppE2E test-run manifest")
    test_run = manifests[0]
    test_run_hash = sha256(regular_bytes(test_run, 4 * 1024 * 1024))
    test_runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    test_runner_hashes = tree_identity(test_runner)
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    target = bundle / "seal-app-e2e/source-parts"
    if target.exists() or target.is_symlink():
        raise RuntimeError("Source-part bundle destination must be fresh")
    shutil.copytree(fixture, target)
    expected_app = app_identity(bundle)

    run(["xcrun", "simctl", "uninstall", args.simulator, PACKAGE], optional=True)
    run(["xcrun", "simctl", "privacy", args.simulator, "reset", "camera", PACKAGE])
    run(["xcrun", "simctl", "install", args.simulator, bundle], timeout=120)
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if app_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from the source-part build")
    result = output / "result.xcresult"
    with (output / "test.log").open("x") as log:
        process = subprocess.run([
            "xcodebuild", "test-without-building", "-xctestrun", manifests[0],
            "-destination", f"platform=iOS Simulator,id={args.simulator}",
            "-parallel-testing-enabled", "NO", "-only-testing:" + SELECTOR,
            "-collect-test-diagnostics", "never", "-resultBundlePath", result,
        ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=900)
    if process.returncode:
        failure = preserve_failure(output, args.simulator, expected_app, "test-without-building",
                                   f"xcodebuild exited with {process.returncode}")
        raise RuntimeError(f"Focused source-part UI test failed; failure evidence: {failure}")
    try:
        summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
        verify_test_result(summary, tests, args.simulator)
        installed_after = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
        if (app_identity(installed_after) != expected_app or app_identity(bundle) != expected_app
                or tree_identity(test_runner) != test_runner_hashes
                or sha256(regular_bytes(test_run, 4 * 1024 * 1024)) != test_run_hash):
            raise RuntimeError("App, UI runner, or test-run identity changed during the source-part test")
        data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
        evidence_path = data / "Documents/seal-ios-source-parts-evidence.json"
        evidence = json.loads(regular_bytes(evidence_path, 512 * 1024))
        verify_evidence(evidence, manifest, expected_review)
        copied = output / "native-evidence.json"
        shutil.copyfile(evidence_path, copied)
    except Exception as error:
        failure = preserve_failure(output, args.simulator, expected_app, "post-test-verification",
                                   f"{type(error).__name__}: {error}")
        raise RuntimeError(f"Source-part evidence verification failed; failure evidence: {failure}") from error

    if (source_identity() != source_before or fixture_before != hashes(fixture.rglob("*"), fixture)
            or run(["git", "rev-parse", "HEAD"]) != head):
        raise RuntimeError("Source or generated fixture identity changed during execution")
    report = {
        "schema": "seal.ios-source-part-report.v1", "status": "pass", "head": head,
        "simulator": args.simulator, "network": "testnet", "dartDefinesSha256": define_sha256,
        "sourceHashesBefore": source_before, "sourceHashesAfter": source_identity(),
        "fixtureHashesBefore": fixture_before, "fixtureHashesAfter": hashes(fixture.rglob("*"), fixture),
        "builtAppHashes": expected_app, "testRunnerHashes": test_runner_hashes,
        "testRunSha256": test_run_hash, "test": TEST, "selector": SELECTOR,
        "xcresult": str(result.relative_to(ROOT)), "nativeEvidence": str(copied.relative_to(ROOT)),
        "nativeEvidenceSha256": sha256(copied.read_bytes()),
        "syntheticOnly": ["Keychain custody", "authentication", "camera sensor stop"],
        "verified": [
            "128-source-part carrier reached the exact production review and cancelled without signing",
            "129-source-part carrier rejected on its first frame before another protected review read",
            "fresh 104-source-part owner reached the same verified review and cancelled without signing",
        ],
    }
    descriptor, temporary_name = tempfile.mkstemp(prefix="report-", suffix=".json", dir=output)
    os.close(descriptor)
    temporary = Path(temporary_name)
    try:
        temporary.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
        os.replace(temporary, output / "report.json")
    finally:
        temporary.unlink(missing_ok=True)
    print("iOS 128/129/104 source-part boundary recovery passed.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError,
            subprocess.SubprocessError) as error:
        print(f"iOS source-part verification failed: {error}", file=sys.stderr)
        sys.exit(1)
