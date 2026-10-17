#!/usr/bin/env python3
"""Build and verify the four frozen iOS shared-spend intake fault cases."""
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
REQUIRED_BASE = "0f0050b388ee3709aca62aad9d065f40283d68dd"
FROZEN_COMMIT = "af2a2bd67c3a3190e5e8fd2e286904316e3749a6"
MANIFEST_SHA256 = "b5aeb9c19dea810ce6625380d51f04fb9d6af62ff97608464473c8220eb80629"
TESTNET_DEFINE = base64.b64encode(b"SEAL_SIGNER_NETWORK=testnet").decode("ascii")

CASE_ORDER = ("wrong-account", "wrong-network", "malformed", "valid-review-cancel")
REVIEW_BINDING_FIELDS = {
    "handle", "requestId", "requestDigest", "accountCommitment",
    "reviewHash", "effectHash", "shieldedSighash",
}
TESTS = {
    "wrong-account": "AppFlowUITests/testIOSIntakeFaultWrongAccount()",
    "wrong-network": "AppFlowUITests/testIOSIntakeFaultWrongNetwork()",
    "malformed": "AppFlowUITests/testIOSIntakeFaultMalformed()",
    "valid-review-cancel": "AppFlowUITests/testIOSIntakeFaultValidReviewCancel()",
}
SELECTORS = {case: "RunnerAppUITests/" + test.removesuffix("()") for case, test in TESTS.items()}
CASE_SPECS = {
    "valid-review-cancel": {
        "directory": "signer/valid-current-request", "expectation": "accepted", "frameCount": 5,
        "frames": "frames.json", "framesJsonBytes": 8265, "lane": "signer", "maximumFrameBytes": 1623,
        "messageKind": 10, "name": "valid-current-request", "payload": "payload.cbor", "payloadBytes": 3930,
        "payloadSha256": "644f880578e405c6299207236939a4987a2c8642ab8ebe3869ce1572dcef20c3",
        "productAdmission": "accepted-current-testnet-platform-e2e", "wireType": "ContextSigningRequest",
        "appQrTransportEligible": True, "directNativeOnly": False,
        "details": {"profile": "v5-external-sapling", "validation": "seal_core::preflight_context_spend_v2(...).validate(account)"},
        "framesSha256": "0a5d8c85701879714ac77c122c5fff048827a8e896c50d8f800e853dbf4f0be8",
    },
    "wrong-account": {
        "directory": "signer/wrong-account-request", "expectation": "rejected", "frameCount": 5,
        "frames": "frames.json", "framesJsonBytes": 8265, "lane": "signer", "maximumFrameBytes": 1623,
        "messageKind": 10, "name": "wrong-account-request", "payload": "payload.cbor", "payloadBytes": 3930,
        "payloadSha256": "e272cb6812a403da09215e297df74aae49007597fbd400a9b8f3f5d801eb4eb8",
        "productAdmission": "rejected", "wireType": "ContextSigningRequest",
        "appQrTransportEligible": True, "directNativeOnly": False,
        "details": {"expectedStage": "seal_core context validation", "observedError": "account mismatch"},
        "framesSha256": "44f0b39387b46a9fc12428d408105c2d872d51430915458786c78c2bc57a1fb0",
    },
    "wrong-network": {
        "directory": "signer/wrong-network-request", "expectation": "rejected", "frameCount": 5,
        "frames": "frames.json", "framesJsonBytes": 8265, "lane": "signer", "maximumFrameBytes": 1623,
        "messageKind": 10, "name": "wrong-network-request", "payload": "payload.cbor", "payloadBytes": 3930,
        "payloadSha256": "5c82e6d1c862f14e93e51b44ce052cb7e420012f9cf506aef5bd7712521e97db",
        "productAdmission": "rejected", "wireType": "ContextSigningRequest",
        "appQrTransportEligible": True, "directNativeOnly": False,
        "details": {"expectedStage": "seal_core context preflight", "observedError": "network mismatch"},
        "framesSha256": "3debc0380e9781c31f0af275fd5efb2ae66597dddfac2c605fdb20a93d962a3c",
    },
    "malformed": {
        "directory": "signer/malformed-envelope", "expectation": "rejected", "frameCount": 1,
        "frames": "frames.json", "framesJsonBytes": 136, "lane": "signer", "maximumFrameBytes": 27,
        "messageKind": None, "name": "malformed-envelope", "payload": "payload.cbor", "payloadBytes": 4,
        "payloadSha256": "944fd4763c9f554ffbfee4593f193d5e7c150c82a0ed88d66e0134d59c6bddb4",
        "productAdmission": "rejected", "wireType": "raw-envelope",
        "appQrTransportEligible": True, "directNativeOnly": False,
        "details": {"expectedStage": "seal_protocol UR completion", "observedError": "UnsupportedMessageKind(254)"},
        "framesSha256": "ed9ec56564c0278c33d6b8b8ef947bea59d69ca1d2f737cbf15021598b6e57ff",
    },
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
        raise RuntimeError(f"Unsafe or invalid fixture file: {path}")
    data = path.read_bytes()
    after = path.lstat()
    identity = lambda value: (value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns)
    if len(data) != before.st_size or identity(before) != identity(after):
        raise RuntimeError(f"Fixture file changed while reading: {path}")
    return data


def require_safe_root(root):
    root = Path(root)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or root.is_symlink():
        raise RuntimeError("Intake fixture root must be a real directory")
    return root


def claim_output_directory(value):
    artifacts = Path(os.path.abspath(ROOT / "artifacts"))
    info = artifacts.lstat()
    if not stat.S_ISDIR(info.st_mode) or artifacts.is_symlink():
        raise RuntimeError("Artifact root must be a real directory")
    requested = Path(value)
    output = Path(os.path.abspath(requested if requested.is_absolute() else ROOT / requested))
    if output.parent != artifacts or not output.name:
        raise RuntimeError("Output must be a new direct child of ROOT/artifacts")
    if output.exists() or output.is_symlink():
        raise RuntimeError("Output directory must be fresh")
    output.mkdir(mode=0o700)
    return output


def selected_source(root, relative):
    root = require_safe_root(root)
    current = root
    for part in Path(relative).parts:
        current = current / part
        if current.is_symlink():
            raise RuntimeError(f"Intake fixture path must not contain a symlink: {relative}")
    return current


def validate_fixture_root(root):
    root = require_safe_root(root)
    manifest_data = regular_bytes(selected_source(root, "manifest.json"), 256 * 1024)
    if sha256(manifest_data) != MANIFEST_SHA256:
        raise RuntimeError("Frozen intake manifest digest changed")
    manifest = json.loads(manifest_data)
    if (not isinstance(manifest, dict) or manifest.get("schema") != "vizor.app-fault-fixtures.v2"
            or manifest.get("synthetic") is not True or manifest.get("publicTestMaterialOnly") is not True):
        raise RuntimeError("Invalid frozen intake manifest")
    signer = manifest.get("coverage", {}).get("signerBoundary")
    if not isinstance(signer, list):
        raise RuntimeError("Missing signer fixture records")
    records = {item.get("name"): item for item in signer if isinstance(item, dict)}
    index_cases, files = {}, {}
    for case in CASE_ORDER:
        spec = CASE_SPECS[case]
        record = records.get(spec["name"])
        expected_record = {key: value for key, value in spec.items() if key != "framesSha256"}
        if record != expected_record:
            raise RuntimeError(f"Frozen manifest record changed for {case}")
        directory = spec["directory"]
        frame_path = selected_source(root, f"{directory}/frames.json")
        payload_path = selected_source(root, f"{directory}/payload.cbor")
        frame_data = regular_bytes(frame_path, 96 * 1024)
        payload_data = regular_bytes(payload_path, 96 * 1024)
        if (len(frame_data) != spec["framesJsonBytes"] or sha256(frame_data) != spec["framesSha256"]
                or len(payload_data) != spec["payloadBytes"] or sha256(payload_data) != spec["payloadSha256"]):
            raise RuntimeError(f"Frozen fixture bytes changed for {case}")
        frames_object = json.loads(frame_data)
        expected_message = "raw-envelope" if spec["wireType"] == "raw-envelope" else "ContextSigningRequest"
        if (not isinstance(frames_object, dict)
                or set(frames_object) != {"frames", "maxFragmentDataBytes", "message", "synthetic"}
                or frames_object["maxFragmentDataBytes"] != 800 or frames_object["message"] != expected_message
                or frames_object["synthetic"] is not True or not isinstance(frames_object["frames"], list)
                or len(frames_object["frames"]) != spec["frameCount"]):
            raise RuntimeError(f"Invalid frozen frame envelope for {case}")
        for frame in frames_object["frames"]:
            if not isinstance(frame, str) or not 1 <= len(frame.encode("ascii")) <= 4096:
                raise RuntimeError(f"Invalid public QR fragment for {case}")
        output_directory = directory.removeprefix("signer/")
        index_cases[case] = {
            "directory": output_directory,
            "frameCount": spec["frameCount"],
            "framesJsonBytes": spec["framesJsonBytes"],
            "framesSha256": spec["framesSha256"],
            "payloadBytes": spec["payloadBytes"],
            "payloadSha256": spec["payloadSha256"],
            "messageKind": spec["messageKind"],
            "productAdmission": spec["productAdmission"],
            "wireType": spec["wireType"],
        }
        files[case] = (frame_path, frame_data)
    valid_first = json.loads(files["valid-review-cancel"][1])["frames"][0]
    index = {
        "schema": "seal.ios-intake-fault-fixtures.v1",
        "syntheticOnly": True,
        "sourceCommit": FROZEN_COMMIT,
        "manifestSha256": MANIFEST_SHA256,
        "validProbe": {
            "case": "valid-review-cancel", "directory": "valid-current-request", "frameIndex": 0,
            "frameSha256": sha256(valid_first.encode("ascii")),
            "framesSha256": CASE_SPECS["valid-review-cancel"]["framesSha256"],
        },
        "cases": index_cases,
    }
    return index, files


def package_intake_fault_fixtures(root, destination):
    index, files = validate_fixture_root(root)
    destination = Path(destination)
    if destination.exists() or destination.is_symlink():
        raise RuntimeError("Intake fixture destination must be fresh")
    destination.mkdir(parents=False)
    for case in CASE_ORDER:
        target = destination / index["cases"][case]["directory"]
        target.mkdir()
        shutil.copyfile(files[case][0], target / "frames.json")
        if regular_bytes(target / "frames.json", 96 * 1024) != files[case][1]:
            raise RuntimeError(f"Installed frame fixture differs for {case}")
    index_bytes = (json.dumps(index, sort_keys=True, separators=(",", ":")) + "\n").encode()
    (destination / "index.json").write_bytes(index_bytes)
    if regular_bytes(destination / "index.json", 64 * 1024) != index_bytes:
        raise RuntimeError("Installed intake fixture index differs")
    return index, index_bytes


def hashes(paths, relative_to, *, allow_empty=False):
    result = {}
    for path in sorted(set(Path(item) for item in paths)):
        if path.is_dir():
            continue
        data = regular_bytes(path, 64 * 1024 * 1024, allow_empty=allow_empty)
        result[str(path.relative_to(relative_to))] = sha256(data)
    return result


def source_identity():
    files = []
    for name in (
        "app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests", "app/lib", "app/assets",
        "crates", "fixtures/native-vault",
    ):
        files += [path for path in (ROOT / name).rglob("*") if path.is_file()]
    files += [ROOT / name for name in (
        ".fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "app/pubspec.yaml", "app/pubspec.lock",
        "app/ios/Runner.xcodeproj/project.pbxproj",
        "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
        "scripts/verify-ios-app.py", "scripts/prepare-ios-app-e2e.py", "scripts/verify-android-recovery.py",
        "scripts/verify-ios-native-vault.py", "scripts/decode-qr-raster.swift",
        "scripts/receive-address-qr.swift", "scripts/build-mobile-native.sh", "scripts/read-signer-network.py",
        "scripts/verify-ios-intake-fault-e2e.py", "scripts/test-ios-intake-fault-e2e.py",
    ) if (ROOT / name).is_file()]
    return hashes(files, ROOT)


def app_identity(bundle):
    bundle = Path(bundle)
    info = plistlib.loads(regular_bytes(bundle / "Info.plist", 4 * 1024 * 1024))
    if info.get("CFBundleIdentifier") != PACKAGE or any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("Refusing an unsafe or unrelated app bundle")
    required = ["seal-app-e2e/intake-faults/index.json"] + [
        f"seal-app-e2e/intake-faults/{CASE_SPECS[case]['directory'].removeprefix('signer/')}/frames.json"
        for case in CASE_ORDER
    ]
    if any(not (bundle / name).is_file() for name in required):
        raise RuntimeError("Built app is missing frozen intake fixtures")
    return hashes(bundle.rglob("*"), bundle, allow_empty=True)


def build_command(simulator, build, fixture_root):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}", "-derivedDataPath", str(build),
        "CODE_SIGNING_ALLOWED=NO", "SEAL_APP_TEST_CONDITIONS=SEAL_APP_E2E",
        f"SEAL_APP_BUNDLE_IDENTIFIER={PACKAGE}", f"DART_DEFINES={TESTNET_DEFINE}",
        f"SEAL_IOS_INTAKE_FAULT_FIXTURE_ROOT={Path(fixture_root).resolve()}",
        "-parallel-testing-enabled", "NO",
    ]


def verify_build_command(command):
    definitions = [part.removeprefix("DART_DEFINES=") for part in command if part.startswith("DART_DEFINES=")]
    if definitions != [TESTNET_DEFINE]:
        raise RuntimeError("Intake lane requires one exact Testnet Flutter build input")
    parser = runpy.run_path(str(ROOT / "scripts/read-signer-network.py"))["signer_network"]
    if parser(definitions[0], require_explicit=True) != "testnet":
        raise RuntimeError("Intake lane did not select explicit Testnet native features")
    return sha256(definitions[0].encode())


def verify_test_result(summary, tests, simulator, case):
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError(f"Focused UI test did not pass exactly once for {case}")
    configurations, devices = summary.get("devicesAndConfigurations", []), tests.get("devices", [])
    if len(configurations) != 1 or len(devices) != 1:
        raise RuntimeError("Expected one exact Simulator configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError(f"Focused UI result was missing, failed, or skipped for {case}")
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
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != TESTS[case] or cases[0].get("result") != "Passed":
        raise RuntimeError(f"Unexpected focused selector result for {case}")


def _progress(value, unique):
    return (isinstance(value, dict) and set(value) == {
        "ok", "handle", "status", "uniqueFragments", "expectedFragments", "remainingMs"
    } and value.get("ok") is True and is_hex64(value.get("handle")) and value.get("status") == "incomplete"
        and value.get("uniqueFragments") == unique and value.get("expectedFragments") == 5
        and type(value.get("remainingMs")) is int and 1 <= value["remainingMs"] <= 120_000)


def verify_case_evidence(evidence, case, expected_index):
    required = {
        "schema", "captureBoundary", "case", "fixture", "baseline", "totals", "deltas", "captures",
        "sharedSpendEvents", "sharedSpendCameraStops", "sharedSpendRenderEvents", "authenticationEvents",
        "staleAdmission", "replacementProbe", "cameraAuthorization",
    }
    if not isinstance(evidence, dict) or set(evidence) != required or evidence["schema"] != "seal.ios-intake-fault.v1":
        raise RuntimeError("Invalid iOS intake-fault evidence schema")
    if evidence["captureBoundary"] != "native-camera-completion":
        raise RuntimeError("Intake captures must observe native camera completion")
    if evidence["case"] != case or evidence["fixture"] != expected_index:
        raise RuntimeError("Runtime fixture identity differs from packaged input")
    if type(evidence["cameraAuthorization"]) is not int or evidence["cameraAuthorization"] != 3:
        raise RuntimeError("Focused intake run did not retain authorized camera access")
    baseline, totals, deltas = evidence["baseline"], evidence["totals"], evidence["deltas"]
    counter_keys = {"protectedReads", "corruptFixtureReads", "authenticationEvents", "sharedSpendEvents", "cameraStops", "renderEvents"}
    if (not all(isinstance(value, dict) for value in (baseline, totals, deltas))
            or set(baseline) != counter_keys or set(deltas) != counter_keys
            or set(totals) != counter_keys | {"nativeCreations"}):
        raise RuntimeError("Invalid intake counter schema")
    if any(type(value) is not int or value < 0 for value in [*baseline.values(), *totals.values(), *deltas.values()]):
        raise RuntimeError("Invalid intake counter value")
    if any(totals[key] - baseline[key] != deltas[key] for key in counter_keys):
        raise RuntimeError("Intake evidence did not preserve baseline-to-total deltas")
    expected_reads = 1 if case in {"wrong-account", "valid-review-cancel"} else 0
    expected_auth = 2 if expected_reads else 0
    expected_stops = 1 if expected_reads else 0
    if (totals["nativeCreations"] != 1 or totals["corruptFixtureReads"] != 0
            or deltas["corruptFixtureReads"] != 0 or deltas["protectedReads"] != expected_reads
            or deltas["authenticationEvents"] != expected_auth or deltas["cameraStops"] != expected_stops
            or deltas["renderEvents"] != 0 or evidence["sharedSpendRenderEvents"] != []):
        raise RuntimeError(f"Unexpected custody or presentation counts for {case}")

    auth = evidence["authenticationEvents"]
    if expected_auth:
        sequence = auth[0].get("sequence") if isinstance(auth, list) and len(auth) == 2 \
            and isinstance(auth[0], dict) else None
        if (type(sequence) is not int
                or auth != [
                    {"sequence": sequence, "event": "presented"},
                    {"sequence": sequence, "event": "resolved", "source": "allow"},
                ]):
            raise RuntimeError(f"Unexpected authentication sequence for {case}")
    elif auth != []:
        raise RuntimeError(f"Unexpected authentication for {case}")

    captures = evidence["captures"]
    if not isinstance(captures, list) or len(captures) != 2:
        raise RuntimeError("Expected exact primary and replacement scan captures")
    for capture in captures:
        if not isinstance(capture, dict) or set(capture) != {"handle", "responses"} or not is_hex64(capture["handle"]):
            raise RuntimeError("Invalid intake scan capture")
    primary, replacement = captures
    if primary["handle"] == replacement["handle"]:
        raise RuntimeError("Replacement scan reused the primary native owner")
    responses = primary["responses"]
    expected_count = CASE_SPECS[case]["frameCount"]
    if not isinstance(responses, list) or len(responses) != expected_count:
        raise RuntimeError(f"Primary carrier count changed for {case}")
    progress_count = 0 if case == "malformed" else 4
    if any(not _progress(value, index) or value["handle"] != primary["handle"]
           for index, value in enumerate(responses[:progress_count], 1)):
        raise RuntimeError(f"Primary scan progress changed for {case}")
    terminal = responses[-1]
    if case in {"wrong-account", "valid-review-cancel"}:
        if terminal != {"ok": True, "handle": primary["handle"], "status": "sharedSpendAccepted"}:
            raise RuntimeError(f"Primary request was not accepted at scan for {case}")
    elif terminal != {"ok": False, "error": "camera_native"}:
        raise RuntimeError(f"Primary request did not fail at scan intake for {case}")
    if len(replacement["responses"]) != 1 or not _progress(replacement["responses"][0], 1):
        raise RuntimeError("Replacement owner did not accept the indexed first valid frame")
    if replacement["responses"][0]["handle"] != replacement["handle"]:
        raise RuntimeError("Replacement progress belongs to another owner")

    stale = evidence["staleAdmission"]
    if stale != {
        "retiredHandle": primary["handle"], "replacementHandle": replacement["handle"],
        "response": {"ok": False, "error": "camera_inactive"},
    }:
        raise RuntimeError("Retired camera admission was not rejected exactly once")
    probe = evidence["replacementProbe"]
    if (not isinstance(probe, dict) or set(probe) != {"handle", "frameSha256", "response"}
            or probe["handle"] != replacement["handle"]
            or probe["frameSha256"] != expected_index["validProbe"]["frameSha256"]
            or probe["response"] != replacement["responses"][0]):
        raise RuntimeError("Replacement liveness probe differs from the indexed valid frame")

    stops = evidence["sharedSpendCameraStops"]
    if expected_stops:
        if stops != [{"handle": primary["handle"], "wasRunning": True, "confirmed": True}]:
            raise RuntimeError(f"Camera-stop receipt changed for {case}")
    elif stops != []:
        raise RuntimeError(f"Unexpected camera-stop receipt for {case}")

    events = evidence["sharedSpendEvents"]
    if not isinstance(events, list):
        raise RuntimeError("Missing intake shared-spend events")
    groups = {}
    for event in events:
        if (not isinstance(event, dict) or set(event) != {"id", "phase", "result"}
                or not is_hex64(event.get("id")) or not isinstance(event.get("result"), dict)):
            raise RuntimeError("Invalid intake shared-spend event")
        groups.setdefault(event["id"], []).append(event)
    if len(groups) != 2:
        raise RuntimeError("Expected exactly two shared-spend operation owners")
    expected_primary = {
        "wrong-account": ["scanProgress"] * 4 + ["scanReady", "error"],
        "wrong-network": ["scanProgress"] * 4 + ["error"],
        "malformed": ["error"],
        "valid-review-cancel": ["scanProgress"] * 4 + ["scanReady", "review", "revoked"],
    }[case]
    expected_replacement = ["scanProgress", "revoked"]
    grouped = list(groups.values())
    primary_groups = [group for group in grouped if [event["phase"] for event in group] == expected_primary]
    replacement_groups = [group for group in grouped if [event["phase"] for event in group] == expected_replacement]
    if len(primary_groups) != 1 or len(replacement_groups) != 1:
        raise RuntimeError(f"Per-owner event order changed for {case}")
    primary_events, replacement_events = primary_groups[0], replacement_groups[0]
    for unique, event in enumerate([event for event in primary_events if event["phase"] == "scanProgress"], 1):
        result = event["result"]
        if (set(result) != {"uniqueFragments", "expectedFragments", "remainingMs"}
                or result.get("uniqueFragments") != unique or result.get("expectedFragments") != 5
                or type(result.get("remainingMs")) is not int or not 1 <= result["remainingMs"] <= 120_000):
            raise RuntimeError(f"Primary event progress changed for {case}")
    replacement_progress = replacement_events[0]["result"]
    if (set(replacement_progress) != {"uniqueFragments", "expectedFragments", "remainingMs"}
            or replacement_progress["uniqueFragments"] != 1 or replacement_progress["expectedFragments"] != 5
            or type(replacement_progress.get("remainingMs")) is not int
            or not 1 <= replacement_progress["remainingMs"] <= 120_000):
        raise RuntimeError("Replacement event did not report first valid-frame progress")
    if replacement_events[-1]["result"] != {}:
        raise RuntimeError("Replacement owner did not revoke cleanly")
    scan_ready = [event for event in primary_events if event["phase"] == "scanReady"]
    if expected_stops:
        ready = scan_ready[0]["result"] if len(scan_ready) == 1 else {}
        if (set(ready) != {"handle", "remainingMs"} or ready.get("handle") != primary["handle"]
                or type(ready.get("remainingMs")) is not int or not 1 <= ready["remainingMs"] <= 300_000):
            raise RuntimeError(f"Scan-ready owner changed for {case}")
    elif scan_ready:
        raise RuntimeError(f"Unexpected scan-ready event for {case}")
    errors = [event for event in primary_events if event["phase"] == "error"]
    if case != "valid-review-cancel" and (len(errors) != 1 or errors[0]["result"] != {"code": "native"}):
        raise RuntimeError(f"Public native error changed for {case}")
    if case == "valid-review-cancel":
        review = [event for event in primary_events if event["phase"] == "review"]
        review_result = review[0]["result"] if len(review) == 1 else {}
        if (set(review_result) != {"review", "binding", "remainingMs"}
                or not isinstance(review_result.get("review"), dict)
                or not isinstance(review_result.get("binding"), dict)
                or set(review_result["binding"]) != REVIEW_BINDING_FIELDS
                or review_result["binding"].get("handle") != primary["handle"]
                or any(not is_hex64(review_result["binding"].get(field))
                       for field in REVIEW_BINDING_FIELDS)
                or type(review_result.get("remainingMs")) is not int
                or not 1 <= review_result["remainingMs"] <= 300_000):
            raise RuntimeError("Valid request did not reach the production review boundary")
        if primary_events[-1]["result"] != {}:
            raise RuntimeError("Review cancel did not revoke the primary owner")
    if deltas["sharedSpendEvents"] != len(events):
        raise RuntimeError("Shared-spend event delta differs from recorded events")


def preserve_case_failure(case_dir, case, simulator, expected_app, stage, exit_code, detail):
    record = {
        "schema": "seal.ios-intake-fault-failure.v1",
        "case": case,
        "stage": stage,
        "exitCode": exit_code,
        "detail": detail,
        "simulator": simulator,
        "testLog": str((case_dir / "test.log").relative_to(ROOT)),
        "xcresult": str((case_dir / "result.xcresult").relative_to(ROOT)),
        "installedAppHashes": None,
        "installedAppMatchesBuild": False,
        "nativeEvidence": None,
        "nativeEvidenceSha256": None,
        "captureErrors": [],
    }
    try:
        installed = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        installed_hashes = app_identity(installed)
        record["installedAppHashes"] = installed_hashes
        record["installedAppMatchesBuild"] = installed_hashes == expected_app
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        record["captureErrors"].append(f"installed-app: {type(error).__name__}: {error}")
    try:
        data = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        evidence_path = data / "Documents/seal-ios-intake-fault-evidence.json"
        if evidence_path.exists() or evidence_path.is_symlink():
            evidence_bytes = regular_bytes(evidence_path, 256 * 1024)
            copied = case_dir / "native-evidence.failed.json"
            with copied.open("xb") as destination:
                destination.write(evidence_bytes)
            record["nativeEvidence"] = str(copied.relative_to(ROOT))
            record["nativeEvidenceSha256"] = sha256(evidence_bytes)
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        record["captureErrors"].append(f"native-evidence: {type(error).__name__}: {error}")
    failure = case_dir / "failure.json"
    with failure.open("x") as destination:
        json.dump(record, destination, indent=2, sort_keys=True)
        destination.write("\n")
    return failure


def run(command, timeout=60, optional=False, env=None):
    result = subprocess.run([str(item) for item in command], cwd=ROOT, capture_output=True, text=True,
                            timeout=timeout, env=env)
    if result.returncode and not optional:
        raise RuntimeError(f"{Path(str(command[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip() if result.returncode == 0 else None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--fixture-root", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.simulator != OWNED_SIMULATOR:
        raise RuntimeError("This lane is restricted to its task-owned BASIC Simulator")
    output = claim_output_directory(args.output)
    resources = json.loads(regular_bytes(ROOT / "artifacts/platform-test-resources.json", 64 * 1024))
    if resources.get("ios_basic_simulator", {}).get("id") != OWNED_SIMULATOR:
        raise RuntimeError("Task-owned Simulator registry changed")
    expected_index, _ = validate_fixture_root(args.fixture_root)
    fixture_before = hashes([
        selected_source(args.fixture_root, "manifest.json"),
        *[selected_source(args.fixture_root, f"{CASE_SPECS[case]['directory']}/{name}")
          for case in CASE_ORDER for name in ("frames.json", "payload.cbor")],
    ], args.fixture_root)

    head = run(["git", "rev-parse", "HEAD"])
    if run(["git", "merge-base", "--is-ancestor", REQUIRED_BASE, head], optional=True) is None:
        raise RuntimeError("Root implementation is not based on the published source commit")
    source_before = source_identity()

    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device.get("udid") == OWNED_SIMULATOR]
    if len(matches) != 1:
        raise RuntimeError("Task-owned BASIC Simulator is unavailable")
    if matches[0].get("state") == "Shutdown":
        run(["xcrun", "simctl", "boot", OWNED_SIMULATOR])
    run(["xcrun", "simctl", "bootstatus", OWNED_SIMULATOR, "-b"], timeout=180)

    report_path = output / "report.json"
    current = output
    build = current / "build"
    command = build_command(args.simulator, build, args.fixture_root)
    define_sha256 = verify_build_command(command)
    build_environment = os.environ.copy()
    build_environment["DART_DEFINES"] = TESTNET_DEFINE
    with (current / "build.log").open("x") as log:
        subprocess.run(command + ["build-for-testing"], cwd=ROOT, env=build_environment,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    if source_identity() != source_before or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during build")
    manifests = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact AppE2E test-run manifest")
    test_run = manifests[0]
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    expected_app = app_identity(bundle)
    installed_index = json.loads(regular_bytes(bundle / "seal-app-e2e/intake-faults/index.json", 64 * 1024))
    if installed_index != expected_index:
        raise RuntimeError("Built app fixture index differs from frozen inputs")

    case_reports = []
    for case in CASE_ORDER:
        case_dir = current / case
        case_dir.mkdir()
        run(["xcrun", "simctl", "uninstall", args.simulator, PACKAGE], optional=True)
        run(["xcrun", "simctl", "privacy", args.simulator, "reset", "camera", PACKAGE])
        run(["xcrun", "simctl", "install", args.simulator, bundle], timeout=120)
        installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
        if app_identity(installed) != expected_app:
            raise RuntimeError(f"Installed app differs from the frozen build for {case}")
        result = case_dir / "result.xcresult"
        try:
            with (case_dir / "test.log").open("x") as log:
                test_process = subprocess.run([
                    "xcodebuild", "test-without-building", "-xctestrun", test_run,
                    "-destination", f"platform=iOS Simulator,id={args.simulator}",
                    "-parallel-testing-enabled", "NO", "-only-testing:" + SELECTORS[case],
                    "-collect-test-diagnostics", "never", "-resultBundlePath", result,
                ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=900)
        except (OSError, subprocess.SubprocessError) as error:
            exit_code = getattr(error, "returncode", None)
            failure = preserve_case_failure(
                case_dir, case, args.simulator, expected_app, "test-without-building", exit_code,
                f"{type(error).__name__}: {error}")
            raise RuntimeError(
                f"Focused UI test could not complete for {case}; failure evidence: {failure}") from error
        if test_process.returncode:
            failure = preserve_case_failure(
                case_dir, case, args.simulator, expected_app, "test-without-building",
                test_process.returncode,
                f"xcodebuild exited with {test_process.returncode}")
            raise RuntimeError(
                f"Focused UI test failed for {case} with exit {test_process.returncode}; "
                f"failure evidence: {failure}")
        try:
            summary = json.loads(run([
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
            tests = json.loads(run([
                "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
            verify_test_result(summary, tests, args.simulator, case)
            installed_after = Path(run([
                "xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
            if app_identity(installed_after) != expected_app:
                raise RuntimeError(f"Installed app changed during {case}")
            data = Path(run([
                "xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
            evidence_path = data / "Documents/seal-ios-intake-fault-evidence.json"
            evidence = json.loads(regular_bytes(evidence_path, 256 * 1024))
            verify_case_evidence(evidence, case, expected_index)
            copied = case_dir / "native-evidence.json"
            shutil.copyfile(evidence_path, copied)
        except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError,
                subprocess.SubprocessError) as error:
            failure = preserve_case_failure(
                case_dir, case, args.simulator, expected_app, "post-test-verification", 0,
                f"{type(error).__name__}: {error}")
            raise RuntimeError(
                f"Focused UI evidence verification failed for {case}; failure evidence: {failure}") from error
        case_reports.append({
            "case": case, "test": TESTS[case], "selector": SELECTORS[case],
            "xcresult": str(result.relative_to(ROOT)),
            "nativeEvidence": str(copied.relative_to(ROOT)),
            "nativeEvidenceSha256": sha256(copied.read_bytes()),
            "installedAppHashes": app_identity(installed_after),
        })

    fixture_after = hashes([
        selected_source(args.fixture_root, "manifest.json"),
        *[selected_source(args.fixture_root, f"{CASE_SPECS[case]['directory']}/{name}")
          for case in CASE_ORDER for name in ("frames.json", "payload.cbor")],
    ], args.fixture_root)
    source_after = source_identity()
    if fixture_after != fixture_before or source_after != source_before or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source or frozen fixture identity changed during execution")
    report = {
        "schema": "seal.ios-intake-fault-report.v1", "status": "pass",
        "head": head, "requiredBase": REQUIRED_BASE, "simulator": args.simulator,
        "network": "testnet", "dartDefinesSha256": define_sha256,
        "sourceHashesBefore": source_before, "sourceHashesAfter": source_after,
        "fixtureHashesBefore": fixture_before, "fixtureHashesAfter": fixture_after,
        "builtAppHashes": expected_app, "cases": case_reports,
        "syntheticOnly": ["Keychain custody", "authentication", "camera sensor stop"],
        "verified": [
            "wrong-account accepted at scan and rejected after one protected review read",
            "wrong-network and malformed rejected at scan intake without a protected read",
            "valid review cancelled through the public Cancel request control",
            "each retired camera admission rejected before one valid replacement-owner progress event",
        ],
    }
    descriptor, temporary_name = tempfile.mkstemp(prefix="report-", suffix=".json", dir=output)
    os.close(descriptor)
    temporary = Path(temporary_name)
    try:
        temporary.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
        os.replace(temporary, report_path)
    finally:
        temporary.unlink(missing_ok=True)
    print("Four iOS intake-fault cases passed against the frozen public carriers.")
    print(f"Evidence: {report_path}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError,
            subprocess.SubprocessError) as error:
        print(f"iOS intake-fault verification failed: {error}", file=sys.stderr)
        sys.exit(1)
