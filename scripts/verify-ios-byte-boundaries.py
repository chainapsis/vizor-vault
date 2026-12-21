#!/usr/bin/env python3
"""Generate, inject, and verify the excluded iOS byte-boundary recovery lane."""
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
COMMON = runpy.run_path(str(ROOT / "scripts/verify-ios-intake-budgets.py"))
PACKAGE = "com.keplr.vizor.vault.e2e"
OWNED_SIMULATOR = "53B16394-4442-496F-9589-E6FF31BACCA8"
TEST = "AppFlowUITests/testIOSByteBoundaryRecovery()"
SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSByteBoundaryRecovery"
TESTNET_FIXTURE_NETWORK = "testnet"
MANIFEST_SHA256 = '4289c9f18640e1d138a9ed6638be2a8985afe457a398bde768d305fd1fbb4060'
BOUNDARY_REVIEW_SHA256 = 'ec226db698319c75d2cbd36c5aa8999d7325cae0061d3e39259615c4b6e64448'
RECOVERY_REVIEW_SHA256 = '4dc5af47074c40de2382a38bcd794d1505b7d5bbb219a114dd1d9494084e91fa'
REVIEW_BINDING_FIELDS = COMMON["REVIEW_BINDING_FIELDS"]
RECORD_KEYS = {
    "acceptedAttempts", "acceptedCumulativeBytes", "canonicalProtocolMessage",
    "canonicalQrFrames", "cumulativeFrameBytes", "deliveredAttempts",
    "expectedPacketCategory", "expectedReview", "expectedReviewSha256", "expectedTerminal",
    "fragmentDataBytes", "frames", "framesJsonBytes", "framesSha256", "id", "maxFrameBytes",
    "payload", "payloadBytes", "payloadSha256", "pcztBytes", "protocolTerminal",
    "sourceParts", "sourceRelation", "protobufBytes", "protobufSha256",
}
CASES = ({'id': 'pczt-at-limit',
  'sourceParts': 65,
  'acceptedAttempts': 65,
  'deliveredAttempts': 65,
  'acceptedCumulativeBytes': 135005,
  'cumulativeFrameBytes': 135005,
  'maxFrameBytes': 2077,
  'framesJsonBytes': 135690,
  'framesSha256': '8c8f642012ba476740b649a8bec5dee4815fcfca0be4d0b0609789a9b21ba1fc',
  'payloadBytes': 65690,
  'payloadSha256': 'a7dcc324c4299ff3915a560f6349e33ed0e2842557ebc53698df54bd36534038',
  'protobufBytes': 65682,
  'protobufSha256': 'fba24d61839fd54a007de3424b9bc51dc97d642a17f9bcd22b2ab5cd8da25845',
  'pcztBytes': 65536,
  'category': 'review',
  'terminal': 'preflightComplete',
  'protocolTerminal': None,
  'reviewSha256': 'ec226db698319c75d2cbd36c5aa8999d7325cae0061d3e39259615c4b6e64448',
  'sourceRelation': 'metadata-only mutation of test-immediate-17'},
 {'id': 'pczt-over-limit',
  'sourceParts': 65,
  'acceptedAttempts': 64,
  'deliveredAttempts': 65,
  'acceptedCumulativeBytes': 132928,
  'cumulativeFrameBytes': 135005,
  'maxFrameBytes': 2077,
  'framesJsonBytes': 135692,
  'framesSha256': 'a231f544319e5da9d4357a4f40a807470f1901055fa5bd52d078cb928ce68d2e',
  'payloadBytes': 65691,
  'payloadSha256': 'b7fb0f56e2f9b2a595f1d286c75837e72018a8e12ececcf55f799d1378eb13ec',
  'protobufBytes': 65683,
  'protobufSha256': 'ceffef24aa23074502bfcd7aae560833f64a9aad85e6de45130b84914f66bce9',
  'pcztBytes': 65537,
  'category': 'resource_limit',
  'terminal': 'resource_limit',
  'protocolTerminal': 'PcztTooLarge(65537)',
  'reviewSha256': None,
  'sourceRelation': 'synthetic one-byte extension of the metadata boundary PCZT'},
 {'id': 'envelope-at-limit',
  'sourceParts': 128,
  'acceptedAttempts': 127,
  'deliveredAttempts': 128,
  'acceptedCumulativeBytes': 267081,
  'cumulativeFrameBytes': 269184,
  'maxFrameBytes': 2103,
  'framesJsonBytes': 270378,
  'framesSha256': 'd97ebb8bb101ad725080c03d4cd6206688b603d3c50b5764a60558f3455d6d12',
  'payloadBytes': 131072,
  'payloadSha256': '9d0abe8a7518d670f8f4c9544a166cce235aff5d9893e34c34d4b366b6fe9bd1',
  'protobufBytes': 131072,
  'protobufSha256': 'dc8f6cd097aaf4f532c981768eda9eab7168f8f3c12fdff49656bf9a803020f1',
  'pcztBytes': None,
  'category': 'invalid_input',
  'terminal': 'invalid_input',
  'protocolTerminal': 'structural_error',
  'reviewSha256': None,
  'sourceRelation': 'synthetic incomplete sign-request map with trailing bytes'},
 {'id': 'envelope-over-limit',
  'sourceParts': 129,
  'acceptedAttempts': 0,
  'deliveredAttempts': 1,
  'acceptedCumulativeBytes': 0,
  'cumulativeFrameBytes': 269741,
  'maxFrameBytes': 2093,
  'framesJsonBytes': 270945,
  'framesSha256': 'fdcff992641ca85ce272ae1cf29920919ceb11bedefb95482419b5bd30428f9f',
  'payloadBytes': 131073,
  'payloadSha256': '6e11e40d9f76c6ee9886c37813701f04f9a83ceabda62b03fb87a7c4fff47339',
  'protobufBytes': 131073,
  'protobufSha256': 'a4b2af89eb570e7c5037a708b62ceee58fa8767d93975e0564b57c287873be12',
  'pcztBytes': None,
  'category': 'resource_limit',
  'terminal': 'resource_limit',
  'protocolTerminal': 'ClaimedMessageLength(131073)',
  'reviewSha256': None,
  'sourceRelation': 'synthetic incomplete sign-request map one byte above the cap'})
RECOVERY = {'id': 'recovery-request',
 'sourceParts': 105,
 'acceptedAttempts': 105,
 'deliveredAttempts': 105,
 'acceptedCumulativeBytes': 47565,
 'cumulativeFrameBytes': 47565,
 'maxFrameBytes': 453,
 'framesJsonBytes': 48573,
 'framesSha256': '8cbd2af77e9901bc3e78566fdf0e49cc3e2dcf7998151b481efecf4235d7b5ec',
 'payloadBytes': 20826,
 'payloadSha256': '5a341a0ef36812d2a0d330bf28b2560de067fbfed34fdc2aee956d82d903f0ee',
 'protobufBytes': 20820,
 'protobufSha256': 'dcdf2ffa8c1aac624a15734ef09097dc793da0ff9f938ba5d42fe022dd588716',
 'pcztBytes': 20674,
 'category': 'review',
 'terminal': 'preflightComplete',
 'protocolTerminal': None,
 'reviewSha256': '4dc5af47074c40de2382a38bcd794d1505b7d5bbb219a114dd1d9494084e91fa',
 'sourceRelation': 'exact unchanged test-immediate-17 producer request'}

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


def _expected_record(spec):
    name = spec["id"]
    review_sha = spec["reviewSha256"]
    return {
        "id": name, "frames": f"{name}/frames.json", "framesSha256": spec["framesSha256"],
        "framesJsonBytes": spec["framesJsonBytes"], "payload": f"{name}/payload.cbor",
        "payloadBytes": spec["payloadBytes"], "payloadSha256": spec["payloadSha256"],
        "pcztBytes": spec["pcztBytes"], "protobufBytes": spec["protobufBytes"],
        "protobufSha256": spec["protobufSha256"], "sourceParts": spec["sourceParts"],
        "fragmentDataBytes": 200 if name == "recovery-request" else 1024,
        "deliveredAttempts": spec["deliveredAttempts"], "acceptedAttempts": spec["acceptedAttempts"],
        "acceptedCumulativeBytes": spec["acceptedCumulativeBytes"], "maxFrameBytes": spec["maxFrameBytes"],
        "cumulativeFrameBytes": spec["cumulativeFrameBytes"], "expectedTerminal": spec["terminal"],
        "expectedPacketCategory": spec["category"], "protocolTerminal": spec["protocolTerminal"],
        "expectedReview": f"{name}/expected-review.json" if review_sha else None,
        "expectedReviewSha256": review_sha, "canonicalQrFrames": True,
        "canonicalProtocolMessage": spec["protocolTerminal"] is None,
        "sourceRelation": spec["sourceRelation"],
    }


def _validate_record(root, record, spec):
    if not isinstance(record, dict) or set(record) != RECORD_KEYS or record != _expected_record(spec):
        raise RuntimeError(f"Byte-boundary manifest record changed for {spec['id']}")
    frames_data = regular_bytes(root / record["frames"], 288 * 1024)
    if len(frames_data) != spec["framesJsonBytes"] or sha256(frames_data) != spec["framesSha256"]:
        raise RuntimeError(f"Byte-boundary carrier changed for {spec['id']}")
    carrier = json.loads(frames_data)
    if (not isinstance(carrier, dict)
            or set(carrier) != {"schema", "syntheticOnly", "id", "sourceParts", "fragmentDataBytes", "frames"}
            or carrier.get("schema") != "seal.byte-boundary-carrier.v1"
            or carrier.get("syntheticOnly") is not True or carrier.get("id") != spec["id"]
            or carrier.get("sourceParts") != spec["sourceParts"]
            or carrier.get("fragmentDataBytes") != record["fragmentDataBytes"]
            or not isinstance(carrier.get("frames"), list)
            or len(carrier["frames"]) != spec["sourceParts"]):
        raise RuntimeError(f"Invalid byte-boundary carrier for {spec['id']}")
    encoded_lengths = []
    for frame in carrier["frames"]:
        try:
            encoded = frame.encode("ascii")
        except (AttributeError, UnicodeEncodeError) as error:
            raise RuntimeError(f"Non-ASCII byte-boundary frame for {spec['id']}") from error
        if not 1 <= len(encoded) <= 4096:
            raise RuntimeError(f"Out-of-range byte-boundary frame for {spec['id']}")
        encoded_lengths.append(len(encoded))
    if max(encoded_lengths) != spec["maxFrameBytes"] or sum(encoded_lengths) != spec["cumulativeFrameBytes"]:
        raise RuntimeError(f"Byte-boundary frame accounting changed for {spec['id']}")
    if sum(encoded_lengths[:spec["acceptedAttempts"]]) != spec["acceptedCumulativeBytes"]:
        raise RuntimeError(f"Byte-boundary accepted byte accounting changed for {spec['id']}")
    payload = regular_bytes(root / record["payload"], 128 * 1024 + 1)
    if len(payload) != spec["payloadBytes"] or sha256(payload) != spec["payloadSha256"]:
        raise RuntimeError(f"Byte-boundary payload changed for {spec['id']}")
    review = None
    if spec["reviewSha256"]:
        review_data = regular_bytes(root / record["expectedReview"], 16 * 1024)
        if len(review_data) != 8393 or sha256(review_data) != spec["reviewSha256"]:
            raise RuntimeError(f"Byte-boundary review changed for {spec['id']}")
        review = json.loads(review_data)
        if (not isinstance(review, dict) or review.get("network") != "testnet"
                or review.get("schema_version") != 1 or len(review.get("required_signatures", [])) != 17):
            raise RuntimeError(f"Invalid byte-boundary review for {spec['id']}")
    return review


def validate_fixture_root(root):
    root = require_real_directory(root, "Byte-boundary fixture root")
    inventory = sorted(str(path.relative_to(root)) for path in root.rglob("*") if path.is_file())
    expected = ["manifest.json"]
    for spec in (*CASES, RECOVERY):
        name = spec["id"]
        expected += [f"{name}/frames.json", f"{name}/payload.cbor"]
        if spec["reviewSha256"]:
            expected.append(f"{name}/expected-review.json")
    if inventory != sorted(expected) or any(path.is_symlink() for path in root.rglob("*")):
        raise RuntimeError("Byte-boundary fixture inventory changed")
    manifest_data = regular_bytes(root / "manifest.json", 16 * 1024)
    if len(manifest_data) != 6886 or sha256(manifest_data) != MANIFEST_SHA256:
        raise RuntimeError("Byte-boundary manifest digest changed")
    manifest = json.loads(manifest_data)
    expected_keys = {"cases", "limits", "metadataMutation", "notEstablished", "recovery", "schema",
                     "sourceCase", "sourceIndexSha256", "sourcePcztBytes", "sourcePcztSha256",
                     "sourceRequestBytes", "sourceRequestSha256", "syntheticOnly"}
    if (not isinstance(manifest, dict) or set(manifest) != expected_keys
            or manifest.get("schema") != "seal.byte-boundary-fixtures.v1"
            or manifest.get("syntheticOnly") is not True
            or manifest.get("sourceCase") != "test-immediate-17"
            or manifest.get("sourceIndexSha256") != "cb6890fb5b94ca468583a31304a1ae645657401d2b0b6ebf437f812c7c09d166"
            or manifest.get("sourceRequestBytes") != 20826
            or manifest.get("sourceRequestSha256") != "5a341a0ef36812d2a0d330bf28b2560de067fbfed34fdc2aee956d82d903f0ee"
            or manifest.get("sourcePcztBytes") != 20_674
            or manifest.get("sourcePcztSha256") != "382ec66b1e97706dbff095ae100fc6baf21275ea1b0d57b8990c98b7c5266bf3"
            or manifest.get("limits") != {"pcztBytes": 65_536, "envelopeBytes": 131_072,
                                           "fragmentDataBytes": 1_024, "sourceParts": 256,
                                           "fragmentTextBytes": 4_096, "cumulativeBridgeBytes": 1_572_864}
            or manifest.get("metadataMutation") != {"scope": "global proprietary", "maxKeyBytes": 1_024,
                "maxValueBytes": 1_024, "exactPcztBytes": 65_536, "economicInvariant": True,
                "unchangedProducerRequest": False, "requestDigestChanges": True, "reviewHashChanges": True}):
        raise RuntimeError("Invalid byte-boundary manifest")
    records = manifest.get("cases")
    if not isinstance(records, list) or len(records) != len(CASES):
        raise RuntimeError("Invalid byte-boundary case list")
    reviews = [_validate_record(root, record, spec) for record, spec in zip(records, CASES)]
    recovery_review = _validate_record(root, manifest.get("recovery"), RECOVERY)
    boundary_review = reviews[0]
    if (boundary_review.get("review_hash") != "161330e7037ff3f75f29b9b7220a6cfaf2795a42c7f8799a5e6f0cb6c792e284"
            or boundary_review.get("request_digest") != "d542867f75f564473a71e58e6ecd20ef45c83c9eebbcc6df92f497f616974d07"
            or boundary_review.get("resource_usage", {}).get("signer_pczt_bytes") != 65_536
            or recovery_review.get("review_hash") != "1f3ef94e5f9830a70040232dc2b323eff97b4824fcf269d34aa722ed0c9efda8"
            or recovery_review.get("request_digest") != "73e33bf0c0a8fea445f996e546c92663b4d9e1f1299c96d6dce530fc4409288e"
            or recovery_review.get("resource_usage", {}).get("signer_pczt_bytes") != 20_674):
        raise RuntimeError("Byte-boundary review identities changed")
    invariant_keys = {"network", "account_commitment", "transaction_version", "consensus_branch_id",
                      "expiry_height", "scope", "effect_hash", "shielded_sighash", "inputs", "outputs",
                      "pool_balances", "fee_zat", "conventional_fee_zat", "fee_overpay_zat", "fee_above_standard",
                      "external_payment_zat", "external_debit_zat", "required_signatures", "action_counts"}
    if any(boundary_review.get(key) != recovery_review.get(key) for key in invariant_keys):
        raise RuntimeError("Metadata boundary changed an economic review field")
    if boundary_review["review_hash"] == recovery_review["review_hash"]:
        raise RuntimeError("Metadata boundary did not change the request-bound review")
    return manifest, boundary_review, recovery_review


def source_identity():
    value = COMMON["source_identity"]()
    additions = [ROOT / "scripts/verify-ios-byte-boundaries.py",
                 ROOT / "scripts/test-verify-ios-byte-boundaries.py"]
    value.update(hashes(additions, ROOT))
    return dict(sorted(value.items()))


def app_identity(bundle):
    bundle = Path(bundle)
    info = plistlib.loads(regular_bytes(bundle / "Info.plist", 4 * 1024 * 1024))
    fixture = bundle / "vault-app-e2e/byte-boundaries"
    if info.get("CFBundleIdentifier") != PACKAGE or any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("Refusing an unsafe or unrelated app bundle")
    validate_fixture_root(fixture)
    return hashes(bundle.rglob("*"), bundle, allow_empty=True)


def _progress(value, unique, expected):
    return (isinstance(value, dict) and set(value) == {"uniqueFragments", "expectedFragments"}
            and value.get("uniqueFragments") == unique and value.get("expectedFragments") == expected)


def _verify_review_owner(owner, spec, expected_review):
    expected = spec["sourceParts"]
    if (owner["eventCount"] != expected + 2
            or owner["phaseCounts"] != {"scanProgress": expected - 1, "scanReady": 1, "review": 1, "revoked": 1}
            or owner["nativeCompletions"] != expected or owner["cameraEmissions"] != expected
            or owner["error"] is not None or not COMMON["is_ios_revoked"](owner["revoked"])
            or not _progress(owner["firstProgress"], 1, expected)
            or not _progress(owner["lastProgress"], expected - 1, expected)
            or owner["firstResponse"].get("status") != "incomplete"
            or owner["lastResponse"] != {"ok": True, "handle": owner["handle"], "status": "sharedSpendAccepted"}
            or owner["terminalResponse"] is not None):
        raise RuntimeError(f"Review owner changed for {owner['case']}/{owner['phase']}")
    ready, review = owner["scanReady"], owner["review"]
    if (not isinstance(ready, dict) or set(ready) != {"handle"}
            or ready.get("handle") != owner["handle"]
            or not isinstance(review, dict) or set(review) != {"review", "binding"}
            or not isinstance(review.get("review"), dict)
            or type(review["review"].get("fee_above_standard")) is not bool
            or type(expected_review.get("fee_above_standard")) is not bool
            or review.get("review") != expected_review
            or not isinstance(review.get("binding"), dict)
            or set(review["binding"]) != REVIEW_BINDING_FIELDS
            or review["binding"].get("handle") != owner["handle"]
            or any(not is_hex64(review["binding"].get(field))
                   for field in REVIEW_BINDING_FIELDS)):
        raise RuntimeError(f"Exact review evidence changed for {owner['case']}/{owner['phase']}")


def expected_runtime_events():
    """The aggregate the app reports is the sum of its owners' event counts.

    Derive it from the same per-owner expectations `verify_evidence` enforces, so the
    two cannot drift apart when a case's source-part count changes.
    """
    total = (CASES[0]["sourceParts"] + 2) + (RECOVERY["sourceParts"] + 2) * (len(CASES) - 1)
    return total + sum(case["deliveredAttempts"] for case in CASES[1:])


def verify_evidence(evidence, manifest, boundary_review, recovery_review):
    required = {"schema", "captureBoundary", "fixture", "boundaryReviewSha256", "recoveryReviewSha256",
                "baseline", "totals", "deltas", "owners", "cameraStopProtectedReads",
                "sharedSpendCameraStops", "sharedSpendRenderEvents", "authenticationEvents", "cameraAuthorization"}
    if (not isinstance(evidence, dict) or set(evidence) != required
            or evidence.get("schema") != "vault.ios-byte-boundaries.v1"
            or evidence.get("captureBoundary") != "bounded-native-completion-aggregates"
            or evidence.get("fixture") != manifest
            or evidence.get("boundaryReviewSha256") != BOUNDARY_REVIEW_SHA256
            or evidence.get("recoveryReviewSha256") != RECOVERY_REVIEW_SHA256
            or evidence.get("cameraAuthorization") != 3):
        raise RuntimeError("Invalid iOS byte-boundary evidence schema or fixture identity")
    keys = {"protectedReads", "authenticationEvents", "cameraStops", "renderEvents", "runtimeEvents"}
    baseline, totals, deltas = evidence["baseline"], evidence["totals"], evidence["deltas"]
    if (not all(isinstance(item, dict) for item in (baseline, totals, deltas))
            or set(baseline) != keys or set(deltas) != keys or set(totals) != keys | {"nativeCreations"}
            or any(type(value) is not int or value < 0 for value in [*baseline.values(), *totals.values(), *deltas.values()])
            or any(totals[key] - baseline[key] != deltas[key] for key in keys)):
        raise RuntimeError("Invalid byte-boundary counters")
    if totals["nativeCreations"] != 1 or deltas != {
        "protectedReads": 4, "authenticationEvents": 8, "cameraStops": 4,
        "renderEvents": 0, "runtimeEvents": expected_runtime_events(),
    } or evidence["sharedSpendRenderEvents"] != []:
        raise RuntimeError("Unexpected byte-boundary custody or event counts")

    owners = evidence["owners"]
    if not isinstance(owners, list) or len(owners) != 7:
        raise RuntimeError("Expected one accepted boundary and three failure/recovery owner pairs")
    owner_keys = {"case", "phase", "category", "handle", "id", "eventCount", "phaseCounts",
                  "firstProgress", "lastProgress", "scanReady", "review", "error", "revoked",
                  "nativeCompletions", "cameraEmissions", "firstResponse", "lastResponse",
                  "terminalResponse", "terminal"}
    plan = [(CASES[0], "boundary", boundary_review),
            (CASES[1], "boundary", None), (CASES[1], "recovery", recovery_review),
            (CASES[2], "boundary", None), (CASES[2], "recovery", recovery_review),
            (CASES[3], "boundary", None), (CASES[3], "recovery", recovery_review)]
    handles = []
    for owner, (case, phase, review) in zip(owners, plan):
        category = "review" if phase == "recovery" else case["category"]
        if (not isinstance(owner, dict) or set(owner) != owner_keys
                or owner.get("case") != case["id"] or owner.get("phase") != phase
                or owner.get("category") != category or not is_hex64(owner.get("handle"))
                or not is_hex64(owner.get("id")) or owner.get("terminal") is not True):
            raise RuntimeError(f"Invalid byte-boundary owner for {case['id']}/{phase}")
        handles.append(owner["handle"])
        if category == "review":
            _verify_review_owner(owner, RECOVERY if phase == "recovery" else case, review)
            continue
        expected = case["deliveredAttempts"]
        expected_code = "native" if category == "invalid_input" else "resource_limit"
        if (owner["eventCount"] != expected
                or owner["phaseCounts"] != ({"scanProgress": expected - 1, "error": 1} if expected > 1 else {"error": 1})
                or owner["nativeCompletions"] != expected
                or owner["cameraEmissions"] != expected - 1
                or owner["scanReady"] is not None or owner["review"] is not None
                or owner["revoked"] is not None or owner["error"] != {"code": expected_code}
                or (expected == 1 and (owner["firstProgress"] is not None or owner["lastProgress"] is not None
                                       or owner["firstResponse"] != owner["lastResponse"]))
                or (expected > 1 and (not _progress(owner["firstProgress"], 1, expected)
                                      or not _progress(owner["lastProgress"], expected - 1, expected)
                                      or owner["firstResponse"].get("status") != "incomplete"))
                or owner["lastResponse"] != {"ok": False, "error": "camera_native"}
                or owner["terminalResponse"] != owner["lastResponse"]):
            raise RuntimeError(f"Rejected byte boundary changed for {case['id']}")
    if len(set(handles)) != 7:
        raise RuntimeError("Byte-boundary lane reused a native owner")

    review_handles = [handles[index] for index in (0, 2, 4, 6)]
    if evidence["sharedSpendCameraStops"] != [
        {"handle": handle, "wasRunning": True, "confirmed": True} for handle in review_handles
    ]:
        raise RuntimeError("Accepted byte-boundary owners did not acknowledge camera stop")
    if evidence["cameraStopProtectedReads"] != [
        {"handle": handle, "protectedReads": baseline["protectedReads"] + offset}
        for offset, handle in enumerate(review_handles)
    ]:
        raise RuntimeError("Protected reads did not follow byte-boundary camera stops")
    auth = evidence["authenticationEvents"]
    if not isinstance(auth, list) or len(auth) != 8:
        raise RuntimeError("Expected four exact byte-boundary authentication sequences")
    sequences = []
    for offset in range(0, 8, 2):
        sequence = auth[offset].get("sequence") if isinstance(auth[offset], dict) else None
        if type(sequence) is not int or auth[offset:offset + 2] != [
            {"sequence": sequence, "event": "presented"},
            {"sequence": sequence, "event": "resolved", "source": "allow"},
        ]:
            raise RuntimeError("Unexpected byte-boundary authentication sequence")
        sequences.append(sequence)
    if len(set(sequences)) != 4:
        raise RuntimeError("Byte-boundary recovery reused an authentication sequence")


def verify_test_result(summary, tests, simulator):
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("Focused byte-boundary UI test did not pass exactly once")
    configurations, devices = summary.get("devicesAndConfigurations", []), tests.get("devices", [])
    if len(configurations) != 1 or len(devices) != 1:
        raise RuntimeError("Expected one exact Simulator configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("Focused byte-boundary UI result was missing, failed, or skipped")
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
        raise RuntimeError("Unexpected focused byte-boundary selector result")


def preserve_failure(output, simulator, expected_app, stage, detail):
    record = {"schema": "vault.ios-byte-boundary-failure.v1", "stage": stage, "detail": detail,
              "installedAppMatchesBuild": False, "nativeEvidence": None, "captureErrors": []}
    try:
        installed = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        record["installedAppMatchesBuild"] = app_identity(installed) == expected_app
    except Exception as error:
        record["captureErrors"].append(f"installed-app: {type(error).__name__}: {error}")
    try:
        data = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        source = data / "Documents/vault-ios-byte-boundaries-evidence.json"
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
    fixture = output / "generated-byte-boundaries"
    with (output / "generate.log").open("x") as log:
        subprocess.run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                        "byte-boundary-fixtures", fixture], cwd=ROOT,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=300)
    manifest, boundary_review, recovery_review = validate_fixture_root(fixture)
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
    target = bundle / "vault-app-e2e/byte-boundaries"
    if target.exists() or target.is_symlink():
        raise RuntimeError("Byte-boundary bundle destination must be fresh")
    shutil.copytree(fixture, target)
    expected_app = app_identity(bundle)
    run(["xcrun", "simctl", "uninstall", args.simulator, PACKAGE], optional=True)
    run(["xcrun", "simctl", "privacy", args.simulator, "reset", "camera", PACKAGE])
    run(["xcrun", "simctl", "install", args.simulator, bundle], timeout=120)
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if app_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from the byte-boundary build")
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
        raise RuntimeError(f"Focused byte-boundary UI test failed; failure evidence: {failure}")
    try:
        summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
        verify_test_result(summary, tests, args.simulator)
        installed_after = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
        if (app_identity(installed_after) != expected_app or app_identity(bundle) != expected_app
                or tree_identity(test_runner) != test_runner_hashes
                or sha256(regular_bytes(test_run, 4 * 1024 * 1024)) != test_run_hash):
            raise RuntimeError("App, UI runner, or test-run identity changed during the byte-boundary test")
        data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
        evidence_path = data / "Documents/vault-ios-byte-boundaries-evidence.json"
        evidence = json.loads(regular_bytes(evidence_path, 512 * 1024))
        verify_evidence(evidence, manifest, boundary_review, recovery_review)
        copied = output / "native-evidence.json"
        shutil.copyfile(evidence_path, copied)
    except Exception as error:
        failure = preserve_failure(output, args.simulator, expected_app, "post-test-verification",
                                   f"{type(error).__name__}: {error}")
        raise RuntimeError(f"Byte-boundary evidence verification failed; failure evidence: {failure}") from error
    if (source_identity() != source_before or fixture_before != hashes(fixture.rglob("*"), fixture)
            or run(["git", "rev-parse", "HEAD"]) != head):
        raise RuntimeError("Source or generated fixture identity changed during execution")
    report = {
        "schema": "vault.ios-byte-boundary-report.v1", "status": "pass", "head": head,
        "simulator": args.simulator, "network": "testnet", "dartDefinesSha256": define_sha256,
        "sourceHashesBefore": source_before, "sourceHashesAfter": source_identity(),
        "fixtureHashesBefore": fixture_before, "fixtureHashesAfter": hashes(fixture.rglob("*"), fixture),
        "builtAppHashes": expected_app, "testRunnerHashes": test_runner_hashes,
        "testRunSha256": test_run_hash, "test": TEST, "selector": SELECTOR,
        "xcresult": str(result.relative_to(ROOT)), "nativeEvidence": str(copied.relative_to(ROOT)),
        "nativeEvidenceSha256": sha256(copied.read_bytes()),
        "syntheticOnly": ["metadata-padded PCZT", "raw envelope vectors", "Keychain custody",
                          "authentication", "camera sensor stop"],
        "verified": [
            "The explicit metadata-only 65536-byte PCZT reached its exact native review",
            "The 65537-byte PCZT and 131073-byte envelope retired as resource_limit",
            "The 131072-byte unknown-kind envelope retired as invalid_input rather than a size failure",
            "Each rejected boundary recovered through a distinct unchanged producer owner and exact review",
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
    print("iOS byte-boundary acceptance and recovery lane passed.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError,
            subprocess.SubprocessError) as error:
        print(f"iOS byte-boundary verification failed: {error}", file=sys.stderr)
        sys.exit(1)
