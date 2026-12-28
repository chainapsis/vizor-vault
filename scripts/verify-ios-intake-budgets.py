#!/usr/bin/env python3
"""Generate, inject, and verify the excluded iOS intake-budget recovery lane."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
COMMON = runpy.run_path(str(ROOT / "scripts/verify-ios-source-parts.py"))
PACKAGE = "com.keplr.vizor.vault.e2e"
OWNED_SIMULATOR = "53B16394-4442-496F-9589-E6FF31BACCA8"
TEST = "AppFlowUITests/testIOSIntakeBudgetRecovery()"
SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSIntakeBudgetRecovery"
TESTNET_FIXTURE_NETWORK = "testnet"
MANIFEST_SHA256 = 'd5fd737c2a0653bf7e990448439064010cabe8cd433a7cf9640eb477964d01ca'
EXPECTED_REVIEW_SHA256 = '2aed0feb1c9fa4b932757f999feb4ffb238359be4b99400e7d50b4ba2b4dc5fe'
REVIEW_BINDING_FIELDS = {
    "handle", "requestId", "requestDigest", "accountCommitment",
    "reviewHash", "effectHash", "shieldedSighash",
}
CASES = (('ingest-attempt-limit',
  'IngestAttemptLimit',
  1024,
  1025,
  463872,
  225,
  2,
  105,
  200,
  True,
  True,
  4035,
  '696ba1586c9746e0f951bcedc2ba01a6715a61be2be69c965e3064370e01e7c3'),
 ('cumulative-byte-limit',
  'CumulativeByteLimit',
  772,
  773,
  1572564,
  1017,
  2,
  21,
  1024,
  True,
  True,
  9146,
  '838ec1a06e5bfa6ebdb690871532f680ef3a85f758fed1b5c0caf4bee5e010a7'),
 ('conflicting-shard',
  'MixedSession',
  512,
  513,
  231936,
  225,
  2,
  105,
  200,
  True,
  True,
  3788,
  '9f9aa648f97183f2232f9d5757e35536d3768d259ec10eaa5702b0398cb0769f'),
 ('decoded-frame-limit',
  'QrFrameTooLarge(1569)',
  0,
  1,
  0,
  1569,
  0,
  None,
  None,
  False,
  False,
  6692,
  '5a6b417da96a75d547a66b3b88b76d2417abf135dd08fbed7e824ea92e53ecb1'))

sha256 = COMMON["sha256"]
is_hex64 = COMMON["is_hex64"]
regular_bytes = COMMON["regular_bytes"]
require_real_directory = COMMON["require_real_directory"]
claim_output_directory = COMMON["claim_output_directory"]
hashes = COMMON["hashes"]
tree_identity = COMMON["tree_identity"]
build_command = COMMON["build_command"]
verify_build_command = COMMON["verify_build_command"]
run = COMMON["run"]


def validate_fixture_root(root):
    root = require_real_directory(root, "Intake-budget fixture root")
    inventory = sorted(str(path.relative_to(root)) for path in root.rglob("*") if path.is_file())
    expected = sorted(["manifest.json", "request.pb", "expected-review.json", "recovery-request/frames.json"]
                      + [f"{case[0]}/frames.json" for case in CASES])
    if inventory != expected or any(path.is_symlink() for path in root.rglob("*")):
        raise RuntimeError("Intake-budget fixture inventory changed")
    manifest_data = regular_bytes(root / "manifest.json", 8 * 1024)
    if len(manifest_data) != 3574 or sha256(manifest_data) != MANIFEST_SHA256:
        raise RuntimeError("Intake-budget manifest digest changed")
    manifest = json.loads(manifest_data)
    expected_keys = {
        "canonicalRequestRoundTrip", "expectedReviewSha256", "failureCases", "limits",
        "notEstablished", "recovery", "requestBytes", "requestSha256", "requiredSignatures",
        "sameCanonicalRequestForEveryCarrier", "schema", "scope", "sourceCase",
        "sourceIndexSha256", "syntheticOnly",
        "decodedPayloadMatchesProducerRequest", "canonicalPayloadSha256",
    }
    if (not isinstance(manifest, dict) or set(manifest) != expected_keys
            or manifest.get("schema") != "seal.intake-budget-fixtures.v1"
            or manifest.get("syntheticOnly") is not True
            or manifest.get("sourceCase") != "test-immediate-17"
            or manifest.get("sourceIndexSha256") != "645183c222b9d58c644f6219eff2b79bac1e66cf906e10aa685488d7c690ada4"
            or manifest.get("requestBytes") != 20820
            or manifest.get("requestSha256") != "fe622714b79c926dd2b80f7e694dd02b5e4b54d6de01bf7a6db61a112249001a"
            or manifest.get("expectedReviewSha256") != EXPECTED_REVIEW_SHA256
            or manifest.get("requiredSignatures") != 17
            or manifest.get("canonicalPayloadSha256") != "fe622714b79c926dd2b80f7e694dd02b5e4b54d6de01bf7a6db61a112249001a"
            or manifest.get("limits") != {"decodedFrameBytes": 1568, "uniqueFragments": 512,
                                           "ingestAttempts": 1024, "cumulativeFrameCost": 1_572_864}
            or any(manifest.get(key) is not True for key in (
                "canonicalRequestRoundTrip", "decodedPayloadMatchesProducerRequest",
                "sameCanonicalRequestForEveryCarrier"))):
        raise RuntimeError("Invalid intake-budget manifest")
    records = manifest.get("failureCases")
    if not isinstance(records, list) or len(records) != len(CASES):
        raise RuntimeError("Invalid intake-budget case list")
    carrier_keys = {"schema", "syntheticOnly", "id", "producerDerived", "qrMRenderable",
                    "fragmentDataBytes", "sourceParts", "fragments", "schedule"}
    for record, case in zip(records, CASES):
        (name, error, accepted, delivered, accepted_bytes, rejected_bytes, unique, source_parts,
         fragment_bytes, producer, renderable, file_bytes, digest) = case
        expected_record = {
            "id": name, "frames": f"{name}/frames.json", "framesSha256": digest,
            "expectedError": error, "acceptedAttempts": accepted, "deliveredAttempts": delivered,
            "acceptedCumulativeCost": accepted_bytes, "rejectedFrameBytes": rejected_bytes,
            "uniqueBeforeRejection": unique, "sourceParts": source_parts,
            "fragmentDataBytes": fragment_bytes, "producerDerived": producer,
            "qrMRenderable": renderable,
        }
        if record != expected_record:
            raise RuntimeError(f"Intake-budget manifest record changed for {name}")
        data = regular_bytes(root / name / "frames.json", 512 * 1024)
        if len(data) != file_bytes or sha256(data) != digest:
            raise RuntimeError(f"Intake-budget carrier changed for {name}")
        carrier = json.loads(data)
        if (not isinstance(carrier, dict) or not carrier_keys.issubset(carrier)
                or carrier.get("schema") != "seal.intake-budget-carrier.v1"
                or carrier.get("syntheticOnly") is not True or carrier.get("id") != name
                or carrier.get("producerDerived") is not producer
                or carrier.get("qrMRenderable") is not renderable
                or carrier.get("sourceParts") != source_parts
                or carrier.get("fragmentDataBytes") != fragment_bytes
                or not isinstance(carrier.get("fragments"), list)
                or not isinstance(carrier.get("schedule"), list)
                or len(carrier["schedule"]) != delivered
                or any(type(index) is not int or not 0 <= index < len(carrier["fragments"])
                       for index in carrier["schedule"])):
            raise RuntimeError(f"Invalid intake-budget carrier for {name}")
        if name == "decoded-frame-limit":
            if carrier["fragments"] != [[8, 1, 16, 4] + [255] * (1569 - 4)] or carrier["schedule"] != [0]:
                raise RuntimeError("Decoded-frame carrier changed")
        elif any(not isinstance(frame, list) or not 1 <= len(frame) <= 1568
                 or any(type(b) is not int or not 0 <= b <= 255 for b in frame)
                 for frame in carrier["fragments"]):
            raise RuntimeError(f"Invalid binary QR carrier for {name}")
    recovery = manifest.get("recovery")
    expected_recovery = {
        "id": "recovery-request", "frames": "recovery-request/frames.json",
        "framesSha256": "3c1836daaa32e3a4ff82be6b2bf426d7310d5ed87a92a33494b0cb2dc00772fd",
        "freshReassembler": True, "sourceParts": 105, "fragmentDataBytes": 200,
        "producerDerived": True, "qrMRenderable": True, "exactProducerRequest": True,
    }
    if recovery != expected_recovery:
        raise RuntimeError("Recovery manifest record changed")
    recovery_data = regular_bytes(root / "recovery-request/frames.json", 96 * 1024)
    if len(recovery_data) != 82801 or sha256(recovery_data) != recovery["framesSha256"]:
        raise RuntimeError("Recovery carrier changed")
    recovery_carrier = json.loads(recovery_data)
    if (not isinstance(recovery_carrier, dict) or set(recovery_carrier) != carrier_keys
            or recovery_carrier.get("id") != "recovery-request"
            or recovery_carrier.get("schema") != "seal.intake-budget-carrier.v1"
            or recovery_carrier.get("syntheticOnly") is not True
            or recovery_carrier.get("sourceParts") != 105
            or recovery_carrier.get("fragmentDataBytes") != 200
            or len(recovery_carrier.get("fragments", [])) != 105
            or recovery_carrier.get("schedule") != list(range(105))):
        raise RuntimeError("Invalid recovery carrier")
    request = regular_bytes(root / "request.pb", 32 * 1024)
    if len(request) != 20820 or sha256(request) != manifest["requestSha256"]:
        raise RuntimeError("Generated request identity changed")
    review_data = regular_bytes(root / "expected-review.json", 16 * 1024)
    if len(review_data) != 8397 or sha256(review_data) != EXPECTED_REVIEW_SHA256:
        raise RuntimeError("Expected review identity changed")
    review = json.loads(review_data)
    if (not isinstance(review, dict) or review.get("network") != "testnet"
            or review.get("schema_version") != 1
            or review.get("review_hash") != "37c0ff10efd3fe6c24c5bf8b9f22d7bbc4fd741f364cfab9aec3a9aa171fd9e7"
            or len(review.get("required_signatures", [])) != 17):
        raise RuntimeError("Invalid expected intake-budget review")
    return manifest, review


def source_identity():
    value = COMMON["source_identity"]()
    additions = [ROOT / "scripts/verify-ios-intake-budgets.py",
                 ROOT / "scripts/test-verify-ios-intake-budgets.py"]
    value.update(hashes(additions, ROOT))
    return dict(sorted(value.items()))


def app_identity(bundle):
    bundle = Path(bundle)
    info = plistlib.loads(regular_bytes(bundle / "Info.plist", 4 * 1024 * 1024))
    fixture = bundle / "vault-app-e2e/intake-budgets"
    if info.get("CFBundleIdentifier") != PACKAGE or any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("Refusing an unsafe or unrelated app bundle")
    validate_fixture_root(fixture)
    return hashes(bundle.rglob("*"), bundle, allow_empty=True)


def _valid_progress(value, unique, expected):
    return (isinstance(value, dict) and set(value) == {"uniqueFragments", "expectedFragments"}
            and value.get("uniqueFragments") == unique and value.get("expectedFragments") == expected)


RECOVERY_EVENT_COUNT = 107


def ios_revocation_causes():
    """The cause values iOS puts in every `revoked` result, read from the app source.

    The coordinator emits `result: ["cause": cause.rawValue]` for each revocation, so the
    only valid owner `revoked` record is exactly `{"cause": <raw value>}`. Derive the raw
    values from the enum so a new or renamed cause cannot leave the verifiers stale.
    """
    source = (ROOT / "app/ios/Runner/SharedSpendCoordinator.swift").read_text()
    enum = re.search(r"enum RevocationCause: String \{([^}]*)\}", source)
    if (enum is None
            or 'phase: "revoked", result: ["cause": cause.rawValue]' not in source):
        raise RuntimeError("iOS revocation event shape changed; update the intake verifiers")
    body = enum.group(1)
    if "=" in body:  # an explicit raw value would differ from the case name
        raise RuntimeError("iOS revocation causes use explicit raw values; update the verifiers")
    causes = frozenset(name for clause in re.findall(r"\bcase\s+([^;\n]+)", body)
                       for name in re.findall(r"[A-Za-z_]\w*", clause))
    if not causes:
        raise RuntimeError("iOS revocation causes not found")
    return causes


def is_ios_revoked(value):
    """True only for the exact one-key cause map the iOS coordinator emits."""
    return (isinstance(value, dict) and set(value) == {"cause"}
            and isinstance(value["cause"], str) and value["cause"] in ios_revocation_causes())


def expected_runtime_events():
    """The aggregate the app reports is the sum of its owners' event counts.

    Derive it from the same per-owner expectations `verify_evidence` enforces, so the
    two cannot drift apart when a case's accepted-frame count changes.
    """
    return sum((accepted + 1 if accepted else 1) + RECOVERY_EVENT_COUNT
               for _, _, accepted, *_ in CASES)


def verify_evidence(evidence, manifest, expected_review):
    required = {"schema", "captureBoundary", "fixture", "expectedReviewSha256", "baseline", "totals",
                "deltas", "owners", "cameraStopProtectedReads", "sharedSpendCameraStops",
                "sharedSpendRenderEvents", "authenticationEvents", "cameraAuthorization"}
    if (not isinstance(evidence, dict) or set(evidence) != required
            or evidence.get("schema") != "vault.ios-intake-budgets.v1"
            or evidence.get("captureBoundary") != "bounded-native-completion-aggregates"
            or evidence.get("fixture") != manifest
            or evidence.get("expectedReviewSha256") != EXPECTED_REVIEW_SHA256
            or evidence.get("cameraAuthorization") != 3):
        raise RuntimeError("Invalid iOS intake-budget evidence schema or fixture identity")
    counter_keys = {"protectedReads", "authenticationEvents", "cameraStops", "renderEvents", "runtimeEvents"}
    baseline, totals, deltas = evidence["baseline"], evidence["totals"], evidence["deltas"]
    if (not all(isinstance(item, dict) for item in (baseline, totals, deltas))
            or set(baseline) != counter_keys or set(deltas) != counter_keys
            or set(totals) != counter_keys | {"nativeCreations"}
            or any(type(v) is not int or v < 0 for v in [*baseline.values(), *totals.values(), *deltas.values()])
            or any(totals[key] - baseline[key] != deltas[key] for key in counter_keys)):
        raise RuntimeError("Invalid intake-budget counters")
    if totals["nativeCreations"] != 1 or deltas != {
        "protectedReads": 4, "authenticationEvents": 8, "cameraStops": 4,
        "renderEvents": 0, "runtimeEvents": expected_runtime_events(),
    } or evidence["sharedSpendRenderEvents"] != []:
        raise RuntimeError("Unexpected intake-budget custody or terminal counts")

    owners = evidence["owners"]
    if not isinstance(owners, list) or len(owners) != 8:
        raise RuntimeError("Expected four failure/recovery owner pairs")
    owner_keys = {"case", "phase", "handle", "id", "eventCount", "phaseCounts", "firstProgress",
                  "lastProgress", "scanReady", "review", "error", "revoked", "nativeCompletions",
                  "cameraEmissions", "firstResponse", "lastResponse", "terminalResponse", "terminal"}
    handles = []
    for pair, case in enumerate(CASES):
        name, _, accepted, delivered, _, _, unique, source_parts, *_ = case
        failure, recovery = owners[pair * 2:pair * 2 + 2]
        for owner, phase in ((failure, "failure"), (recovery, "recovery")):
            if (not isinstance(owner, dict) or set(owner) != owner_keys or owner.get("case") != name
                    or owner.get("phase") != phase or not is_hex64(owner.get("handle"))
                    or not is_hex64(owner.get("id")) or owner.get("terminal") is not True):
                raise RuntimeError(f"Invalid owner aggregate for {name}/{phase}")
            handles.append(owner["handle"])
        expected_failure_events = accepted + 1 if accepted else 1
        expected_failure_phases = {"error": 1}
        if accepted:
            expected_failure_phases["scanProgress"] = accepted
        if (failure["eventCount"] != expected_failure_events
                or failure["phaseCounts"] != expected_failure_phases
                or failure["scanReady"] is not None or failure["review"] is not None
                or failure["revoked"] is not None or failure["error"] != {"code": "native" if name == "conflicting-shard" else "resource_limit"}
                or failure["nativeCompletions"] != (0 if name == "decoded-frame-limit" else delivered)
                or failure["cameraEmissions"] != (delivered if name == "decoded-frame-limit" else accepted)
                or failure["lastResponse"] != {"ok": False, "error": "camera_resource_limit" if name == "decoded-frame-limit" else "camera_native"}
                or failure["terminalResponse"] != failure["lastResponse"]):
            raise RuntimeError(f"Failure boundary changed for {name}")
        if accepted:
            if (not _valid_progress(failure["firstProgress"], 1, source_parts)
                    or not _valid_progress(failure["lastProgress"], unique, source_parts)
                    or failure["firstResponse"].get("ok") is not True
                    or failure["firstResponse"].get("status") != "incomplete"):
                raise RuntimeError(f"Failure progress aggregate changed for {name}")
        elif (failure["firstProgress"] is not None or failure["lastProgress"] is not None
              or failure["firstResponse"] != {"ok": False, "error": "camera_resource_limit"}):
            raise RuntimeError("Decoded-frame camera rejection crossed into native intake")

        if (recovery["eventCount"] != RECOVERY_EVENT_COUNT
                or recovery["phaseCounts"] != {"scanProgress": 104, "scanReady": 1, "review": 1, "revoked": 1}
                or recovery["nativeCompletions"] != 105 or recovery["cameraEmissions"] != 105
                or recovery["error"] is not None or not is_ios_revoked(recovery["revoked"])
                or not _valid_progress(recovery["firstProgress"], 1, 105)
                or not _valid_progress(recovery["lastProgress"], 104, 105)
                or recovery["firstResponse"].get("status") != "incomplete"
                or recovery["lastResponse"] != {"ok": True, "handle": recovery["handle"], "status": "sharedSpendAccepted"}
                or recovery["terminalResponse"] is not None):
            raise RuntimeError(f"Fresh recovery response changed for {name}")
        ready, review = recovery["scanReady"], recovery["review"]
        if (not isinstance(ready, dict) or set(ready) != {"handle"}
                or ready.get("handle") != recovery["handle"]
                or not isinstance(review, dict) or set(review) != {"review", "binding"}
                or review.get("review") != expected_review
                or not isinstance(review.get("binding"), dict)
                or set(review["binding"]) != REVIEW_BINDING_FIELDS
                or review["binding"].get("handle") != recovery["handle"]
                or any(not is_hex64(review["binding"].get(field))
                       for field in REVIEW_BINDING_FIELDS)):
            raise RuntimeError(f"Fresh recovery did not reach the exact review for {name}")
    if len(set(handles)) != 8:
        raise RuntimeError("Intake-budget lane reused a native owner")

    recovery_handles = handles[1::2]
    if evidence["sharedSpendCameraStops"] != [
        {"handle": handle, "wasRunning": True, "confirmed": True} for handle in recovery_handles
    ]:
        raise RuntimeError("Recovery owners did not acknowledge camera stop")
    if evidence["cameraStopProtectedReads"] != [
        {"handle": handle, "protectedReads": baseline["protectedReads"] + offset}
        for offset, handle in enumerate(recovery_handles)
    ]:
        raise RuntimeError("Protected review reads did not follow recovery camera stops")
    auth = evidence["authenticationEvents"]
    if not isinstance(auth, list) or len(auth) != 8:
        raise RuntimeError("Expected four exact recovery authentication sequences")
    sequences = []
    for offset in range(0, 8, 2):
        sequence = auth[offset].get("sequence") if isinstance(auth[offset], dict) else None
        if type(sequence) is not int or auth[offset:offset + 2] != [
            {"sequence": sequence, "event": "presented"},
            {"sequence": sequence, "event": "resolved", "source": "allow"},
        ]:
            raise RuntimeError("Unexpected intake-budget authentication sequence")
        sequences.append(sequence)
    if len(set(sequences)) != 4:
        raise RuntimeError("Recovery reused an authentication sequence")


def verify_test_result(summary, tests, simulator):
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("Focused intake-budget UI test did not pass exactly once")
    configurations, devices = summary.get("devicesAndConfigurations", []), tests.get("devices", [])
    if len(configurations) != 1 or len(devices) != 1:
        raise RuntimeError("Expected one exact Simulator configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("Focused intake-budget UI result was missing, failed, or skipped")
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
        raise RuntimeError("Unexpected focused intake-budget selector result")


def preserve_failure(output, simulator, expected_app, stage, detail):
    record = {"schema": "vault.ios-intake-budget-failure.v1", "stage": stage, "detail": detail,
              "installedAppMatchesBuild": False, "nativeEvidence": None, "captureErrors": []}
    try:
        installed = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        record["installedAppMatchesBuild"] = app_identity(installed) == expected_app
    except Exception as error:
        record["captureErrors"].append(f"installed-app: {type(error).__name__}: {error}")
    try:
        data = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        source = data / "Documents/vault-ios-intake-budgets-evidence.json"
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
    fixture = output / "generated-intake-budgets"
    with (output / "generate.log").open("x") as log:
        subprocess.run(["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
                        "intake-budget-fixtures", fixture], cwd=ROOT,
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
    target = bundle / "vault-app-e2e/intake-budgets"
    if target.exists() or target.is_symlink():
        raise RuntimeError("Intake-budget bundle destination must be fresh")
    shutil.copytree(fixture, target)
    expected_app = app_identity(bundle)
    run(["xcrun", "simctl", "uninstall", args.simulator, PACKAGE], optional=True)
    run(["xcrun", "simctl", "privacy", args.simulator, "reset", "camera", PACKAGE])
    run(["xcrun", "simctl", "install", args.simulator, bundle], timeout=120)
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if app_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from the intake-budget build")
    result = output / "result.xcresult"
    with (output / "test.log").open("x") as log:
        process = subprocess.run([
            "xcodebuild", "test-without-building", "-xctestrun", test_run,
            "-destination", f"platform=iOS Simulator,id={args.simulator}",
            "-parallel-testing-enabled", "NO", "-only-testing:" + SELECTOR,
            "-collect-test-diagnostics", "never", "-resultBundlePath", result,
        ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=900)
    if process.returncode:
        failure = preserve_failure(output, args.simulator, expected_app, "test-without-building",
                                   f"xcodebuild exited with {process.returncode}")
        raise RuntimeError(f"Focused intake-budget UI test failed; failure evidence: {failure}")
    try:
        summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
        verify_test_result(summary, tests, args.simulator)
        installed_after = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
        if (app_identity(installed_after) != expected_app or app_identity(bundle) != expected_app
                or tree_identity(test_runner) != test_runner_hashes
                or sha256(regular_bytes(test_run, 4 * 1024 * 1024)) != test_run_hash):
            raise RuntimeError("App, UI runner, or test-run identity changed during the intake-budget test")
        data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
        evidence_path = data / "Documents/vault-ios-intake-budgets-evidence.json"
        evidence = json.loads(regular_bytes(evidence_path, 512 * 1024))
        verify_evidence(evidence, manifest, expected_review)
        copied = output / "native-evidence.json"
        shutil.copyfile(evidence_path, copied)
    except Exception as error:
        failure = preserve_failure(output, args.simulator, expected_app, "post-test-verification",
                                   f"{type(error).__name__}: {error}")
        raise RuntimeError(f"Intake-budget evidence verification failed; failure evidence: {failure}") from error
    if (source_identity() != source_before or fixture_before != hashes(fixture.rglob("*"), fixture)
            or run(["git", "rev-parse", "HEAD"]) != head):
        raise RuntimeError("Source or generated fixture identity changed during execution")
    report = {
        "schema": "vault.ios-intake-budget-report.v1", "status": "pass", "head": head,
        "simulator": args.simulator, "network": "testnet", "dartDefinesSha256": define_sha256,
        "sourceHashesBefore": source_before, "sourceHashesAfter": source_identity(),
        "fixtureHashesBefore": fixture_before, "fixtureHashesAfter": hashes(fixture.rglob("*"), fixture),
        "builtAppHashes": expected_app, "testRunnerHashes": test_runner_hashes,
        "testRunSha256": test_run_hash, "test": TEST, "selector": SELECTOR,
        "xcresult": str(result.relative_to(ROOT)), "nativeEvidence": str(copied.relative_to(ROOT)),
        "nativeEvidenceSha256": sha256(copied.read_bytes()),
        "syntheticOnly": ["Keychain custody", "authentication", "camera sensor stop", "decoded 1569-byte frame"],
        "verified": [
            "Each exact production intake budget rejected causally with a typed resource terminal",
            "Every failure used a distinct fresh owner that recovered through the same 105-part producer request",
            "Each recovery reached the exact verified review and cancelled without signing",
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
    print("iOS intake-budget failure/recovery lane passed.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError,
            subprocess.SubprocessError) as error:
        print(f"iOS intake-budget verification failed: {error}", file=sys.stderr)
        sys.exit(1)
