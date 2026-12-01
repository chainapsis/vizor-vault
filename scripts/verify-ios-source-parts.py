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
PACKAGE = "com.keplr.vizor.vault.e2e"
TEST = "AppFlowUITests/testIOSSourcePartBoundaryRecovery()"
SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSourcePartBoundaryRecovery"
TESTNET_FIXTURE_NETWORK = "testnet"
MANIFEST_SHA256 = '2c931ae14616a3dd306c88e084fc992cfc63499838de41384c5e7bd92d8c6895'
REVIEW_ORACLE_SHA256 = 'c9acc830c96ccef1f0c33d54e984edf77e83778a4a04bf8f73804556252a681f'
CASES = (('at-source-limit',
  180,
  385,
  152303,
  '45d49086ccee02e42bd9e789d20644404d9e8b00120add7aec02dea0b8a3de2f',
  'review',
  False),
 ('over-source-limit',
  181,
  382,
  152425,
  'b46ba6086cfc918d1e90e5f1e3c3416f56e7b32cd777f87422f4e07ee60851b6',
  'transport_limit',
  True),
 ('recovery-request',
  87,
  800,
  144889,
  'acdae26d84dcaa094f5450c3d38335894de23b81a3fbee028b8d8d0c45fe494c',
  'review',
  False))

RESOURCE_CLAIMS = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
parse_destination = RESOURCE_CLAIMS["parse_destination"]
verify_resource_manifest_unchanged = RESOURCE_CLAIMS["verify_resource_manifest_unchanged"]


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
        "at-source-limit/frames.json", "expected-review-oracle.json", "manifest.json",
        "over-source-limit/frames.json", "recovery-request/frames.json", "request.cbor",
    ]
    if inventory != expected_inventory or any(path.is_symlink() for path in root.rglob("*")):
        raise RuntimeError("Source-part fixture inventory changed")
    manifest_data = regular_bytes(root / "manifest.json", 4 * 1024)
    if len(manifest_data) != 2086 or sha256(manifest_data) != MANIFEST_SHA256:
        raise RuntimeError("Source-part manifest digest changed")
    manifest = json.loads(manifest_data)
    expected_keys = {
        "accountCommitment", "cases", "memberCount", "notEstablished", "referenceWallet",
        "requestBytes", "requestSha256", "requiredSignatures", "reviewOracleSha256",
        "sameCanonicalRequestForEveryCarrier", "schema", "scope", "sourceBuilder",
        "sourceAccountExportSha256", "sourcePartLimit", "syntheticOnly", "urTypes",
    }
    ur_types = manifest.get("urTypes") if isinstance(manifest, dict) else None
    if (not isinstance(manifest, dict) or set(manifest) != expected_keys
            or manifest.get("schema") != "seal.source-part-boundary-fixtures.v2"
            or manifest.get("syntheticOnly") is not True or manifest.get("sourcePartLimit") != 180
            or manifest.get("requestBytes") != 68925
            or manifest.get("requestSha256") != "c0c5a7838da25bf1ab53e0678d430b41b2a5ed1b463a33350b7b8c796600339d"
            or manifest.get("memberCount") != 39 or manifest.get("requiredSignatures") != 94
            or manifest.get("sameCanonicalRequestForEveryCarrier") is not True
            or manifest.get("sourceBuilder") != "public-testnet-account-export-orchard-transparent-signing-round-v1"
            or manifest.get("referenceWallet") != "testnet-bip39-zero256-empty-passphrase-account-0"
            or manifest.get("sourceAccountExportSha256")
            != "1f3a3f71eb50048c0ed641027d9b9a6d5d2924c3882122bf072605b16db43c4c"
            or manifest.get("accountCommitment") != "e0fa0aee95862008cae120da03cdfdc660ebea5e3423e16a54d910dfa5865ed4"
            or manifest.get("reviewOracleSha256") != REVIEW_ORACLE_SHA256):
        raise RuntimeError("Invalid source-part manifest")
    if (not isinstance(ur_types, dict)
            or set(ur_types) != {"account", "roundRequest", "roundResponse"}
            or not isinstance(ur_types["account"], str)):
        raise RuntimeError("Invalid source-part UR family manifest")
    namespace = ur_types["account"].removesuffix("-account")
    if (not 2 <= len(namespace) <= 8
            or any(character not in "abcdefghijklmnopqrstuvwxyz0123456789-"
                   for character in namespace)
            or ur_types["account"] != f"{namespace}-account"
            or ur_types["roundRequest"] != f"{namespace}-round-request"
            or ur_types["roundResponse"] != f"{namespace}-round-response"):
        raise RuntimeError("Invalid source-part request/response UR family pair")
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
        frame_data = regular_bytes(root / name / "frames.json", 256 * 1024)
        if len(frame_data) != frames_bytes or sha256(frame_data) != digest:
            raise RuntimeError(f"Source-part carrier changed for {name}")
        carrier = json.loads(frame_data)
        if (not isinstance(carrier, dict)
                or set(carrier) != {"fragmentDataBytes", "frames", "primarySourceParts", "schema", "syntheticOnly", "urType"}
                or carrier.get("schema") != "seal.source-part-carrier.v1"
                or carrier.get("syntheticOnly") is not True
                or carrier.get("urType") != ur_types["roundRequest"]
                or carrier.get("fragmentDataBytes") != fragment_bytes
                or carrier.get("primarySourceParts") != count
                or not isinstance(carrier.get("frames"), list) or len(carrier["frames"]) != count):
            raise RuntimeError(f"Invalid source-part carrier for {name}")
        for frame in carrier["frames"]:
            if (not isinstance(frame, str)
                    or not frame.startswith(f"ur:{ur_types['roundRequest']}/")
                    or not 1 <= len(frame.encode("ascii")) <= 4096):
                raise RuntimeError(f"Invalid public QR fragment for {name}")
    request = regular_bytes(root / "request.cbor", 128 * 1024)
    if len(request) != manifest["requestBytes"] or sha256(request) != manifest["requestSha256"]:
        raise RuntimeError("Generated request identity changed")
    review_data = regular_bytes(root / "expected-review-oracle.json", 64 * 1024)
    if len(review_data) != 33791 or sha256(review_data) != REVIEW_ORACLE_SHA256:
        raise RuntimeError("Expected review identity changed")
    review = json.loads(review_data)
    if (not isinstance(review, dict)
            or review.get("schema") != "seal.signing-round-review-oracle.v1"
            or review.get("profile") != "signing_round_v1" or review.get("purpose") != "payment"
            or review.get("reviewBinding") != "b1678140a8120c5825c94f3b295a77f7dbc43c0b4c02026ff2117de38216d945"
            or not isinstance(review.get("members"), list) or len(review["members"]) != 39
            or sum(len(member.get("requiredSignatures", [])) for member in review["members"]) != 94):
        raise RuntimeError("Invalid expected source-part review oracle")
    return manifest, review


def staged_fixture_root(value):
    root = require_real_directory(Path(value).absolute(), "Protocol-v1 staged root")
    document = json.loads(regular_bytes(root / "protocol-v1-manifest.json", 512 * 1024))
    runtime = document.get("families", {}).get("runtimeInputs") \
        if isinstance(document, dict) else None
    if (not isinstance(document, dict)
            or document.get("schema") != "vizor.vault-protocol-fixtures.v1"
            or not isinstance(runtime, dict)
            or runtime.get("sourcePartBoundary")
            != "runtime-inputs/source-part-boundary"):
        raise RuntimeError("Protocol-v1 staged source-part identity changed")
    return require_real_directory(
        root / "runtime-inputs/source-part-boundary", "Protocol-v1 source-part input")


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
        ROOT / "scripts/signing-ui-ios.py",
    ]
    extra.append(ROOT / "fixtures/signing-round-v1/testnet/base-owned-transparent-two-round/account-export.cbor")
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
    fixture = bundle / "vault-app-e2e/source-parts"
    if info.get("CFBundleIdentifier") != PACKAGE or any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("Refusing an unsafe or unrelated app bundle")
    validate_fixture_root(fixture)
    return hashes(bundle.rglob("*"), bundle, allow_empty=True)


def build_command(simulator, build):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}", "-derivedDataPath", str(build),
        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E",
        f"VAULT_APP_BUNDLE_IDENTIFIER={PACKAGE}", f"VAULT_E2E_FIXTURE_NETWORK={TESTNET_FIXTURE_NETWORK}",
        "VAULT_NATIVE_PRODUCER_CORPUS=source-parts",
        "-parallel-testing-enabled", "NO",
    ]


def verify_build_command(command):
    definitions = [part.removeprefix("VAULT_E2E_FIXTURE_NETWORK=") for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")]
    if definitions != [TESTNET_FIXTURE_NETWORK]:
        raise RuntimeError("Source-part lane requires one exact Testnet public-fixture input")
    corpus_modes = [part.removeprefix("VAULT_NATIVE_PRODUCER_CORPUS=")
                    for part in command if part.startswith("VAULT_NATIVE_PRODUCER_CORPUS=")]
    if corpus_modes != ["source-parts"]:
        raise RuntimeError("Source-part lane requires its exact fixture corpus")
    return sha256(definitions[0].encode())


def _lifetime(value):
    # This fresh-install lane exercises the captured default-OFF policy only.
    return isinstance(value, dict) and set(value) == {"kind"} and value["kind"] == "untimed"


def _progress(value, handle, unique, expected):
    return (isinstance(value, dict)
            and set(value) == {"ok", "handle", "status", "uniqueFragments", "expectedFragments", "lifetime"}
            and value.get("ok") is True and value.get("handle") == handle
            and value.get("status") == "incomplete" and value.get("uniqueFragments") == unique
            and value.get("expectedFragments") == expected and _lifetime(value.get("lifetime")))


def verify_evidence(evidence, manifest, expected_review):
    required = {
        "schema", "captureBoundary", "fixture", "reviewOracleSha256", "baseline", "totals", "deltas",
        "captures", "owners", "intakes", "unifiedHandoffs", "homeExits", "cameraStopProtectedReads",
        "sharedSpendCameraStops", "sharedSpendRenderEvents", "authenticationEvents", "cameraAuthorization",
    }
    if not isinstance(evidence, dict) or set(evidence) != required \
            or evidence.get("schema") != "vault.ios-source-part-boundary.v3" \
            or evidence.get("captureBoundary") != "native-unified-adoption-and-completion" \
            or evidence.get("fixture") != manifest \
            or evidence.get("reviewOracleSha256") != REVIEW_ORACLE_SHA256:
        raise RuntimeError("Invalid iOS source-part evidence schema or fixture identity")
    if evidence.get("cameraAuthorization") != 3:
        raise RuntimeError("Source-part run did not retain authorized camera access")
    actions = {"approveCalls": 0, "finishCalls": 0, "generatedResponses": 0}
    keys = {"protectedReads", "authenticationEvents", "cameraStops", "renderEvents", "runtimeEvents", *actions}
    baseline, totals, deltas = evidence["baseline"], evidence["totals"], evidence["deltas"]
    if not all(isinstance(item, dict) for item in (baseline, totals, deltas)) \
            or set(baseline) != keys or set(deltas) != keys or set(totals) != keys | {"nativeCreations"}:
        raise RuntimeError("Invalid source-part counter schema")
    if any(type(value) is not int or value < 0 for value in [*baseline.values(), *totals.values(), *deltas.values()]):
        raise RuntimeError("Invalid source-part counter value")
    if any(totals[key] - baseline[key] != deltas[key] for key in keys):
        raise RuntimeError("Source-part counters do not preserve baseline deltas")
    if totals["nativeCreations"] != 1 or deltas != {
        "protectedReads": 0, "authenticationEvents": 0, "cameraStops": 2,
        "renderEvents": 0, "runtimeEvents": 271, **actions,
    } or evidence["sharedSpendRenderEvents"] != []:
        raise RuntimeError("Unexpected source-part custody or terminal counts")
    if any(baseline[key] != 0 or totals[key] != 0 for key in actions):
        raise RuntimeError("Native approval, finish and generated-response counters must all remain zero")

    owners, intakes, handoffs, exits = (evidence[key] for key in
                                       ("owners", "intakes", "unifiedHandoffs", "homeExits"))
    if not all(isinstance(value, list) and len(value) == 3 for value in (owners, intakes, handoffs, exits)) \
            or not all(isinstance(value, dict) for values in (owners, intakes, handoffs, exits) for value in values):
        raise RuntimeError("Missing three unified source-part case records")
    handles = [value.get("handle") for value in owners]
    neutral = [value.get("neutralHandle") for value in intakes]
    if handles[1] is not None or not all(is_hex64(v) for v in [handles[0], handles[2], *neutral]) \
            or len(set([handles[0], handles[2], *neutral])) != 5:
        raise RuntimeError("Source-part recovery reused a native owner or selected an over-limit owner")
    if len({value.get("id") for value in owners}) != 3:
        raise RuntimeError("Unified recovery reused its operation identity")
    captures = evidence["captures"]
    if not isinstance(captures, list) or len(captures) != 2:
        raise RuntimeError("Expected only two selected source-part captures")
    for capture, index, count in ((captures[0], 0, 180), (captures[1], 2, 87)):
        if not isinstance(capture, dict) or set(capture) != {"handle", "responses"} \
                or capture.get("handle") != handles[index]:
            raise RuntimeError("Source-part recovery reused a native owner")
        responses = capture["responses"]
        if not isinstance(responses, list) or len(responses) != count - 1:
            raise RuntimeError("Selected tail must exclude the frozen first fragment")
        if any(not _progress(value, handles[index], unique, count)
               for unique, value in enumerate(responses[:-1], 2)):
            raise RuntimeError("Selected source-part progress sequence changed")
        if responses[-1] != {"ok": True, "handle": handles[index], "status": "sharedSpendAccepted"}:
            raise RuntimeError("Accepted source-part terminal response changed")

    owner_keys = {"case", "handle", "id", "eventCount", "phaseCounts", "firstProgress", "lastProgress",
                  "scanReady", "review", "error", "terminalReply", "terminal"}
    for index, (case, count) in enumerate((("at-source-limit", 180), ("over-source-limit", 181),
                                         ("recovery-request", 87))):
        accepted = index != 1
        owner, intake, record, home = owners[index], intakes[index], handoffs[index], exits[index]
        phases = {"scanProgress": count - 2, "scanReady": 1, "review": 1, "closedReply": 1} if accepted \
            else {"unifiedError": 1}
        if set(owner) != owner_keys or owner.get("case") != case or not is_hex64(owner.get("id")) \
                or owner.get("eventCount") != (count + 1 if accepted else 1) \
                or owner.get("phaseCounts") != phases or owner.get("terminal") is not True:
            raise RuntimeError(f"Invalid runtime aggregate for {case}")
        intake_keys = {"case", "neutralHandle", "neutralResponses", "nativeAdoption", "candidateEvent",
                       "errorEvent", "homeObserved", "selectedCaptureIndex", "protectedReadsAtStart",
                       "authenticationEventsAtStart", "protectedReadsAtHome", "authenticationEventsAtHome",
                       "nativeActionsAtStart", "nativeActionsAtHome", "rootReleaseReply"}
        if accepted: intake_keys.add("adoptionReply")
        if set(intake) != intake_keys or intake.get("case") != case or intake.get("homeObserved") is not True:
            raise RuntimeError("Invalid unified intake or missing Home witness")
        for key in ("nativeActionsAtStart", "nativeActionsAtHome"):
            counts = intake[key]
            if not isinstance(counts, dict) or set(counts) != set(actions) \
                    or any(type(value) is not int or value != 0 for value in counts.values()):
                raise RuntimeError("Native action or generated response crossed the per-case zero boundary")
        if intake["neutralResponses"] != [{"ok": True, "handle": neutral[index], "status": "unifiedCandidate"}]:
            raise RuntimeError("Source-part adoption must consume a single neutral fragment")
        reads = baseline["protectedReads"]
        auth = baseline["authenticationEvents"]
        if (intake["protectedReadsAtStart"], intake["authenticationEventsAtStart"],
            intake["protectedReadsAtHome"], intake["authenticationEventsAtHome"], intake["selectedCaptureIndex"]) != \
                (reads, auth, reads, auth,
                 (0 if index == 0 else 1) if accepted else None):
            raise RuntimeError("Unified case crossed its protected-action or selected-owner boundary")
        candidate = intake["candidateEvent"]
        envelope_keys = {"version", "id", "handle", "generation", "phase", "result"}
        if not isinstance(candidate, dict) or set(candidate) != envelope_keys \
                or candidate.get("version") != 1 or candidate.get("id") != owner["id"] \
                or candidate.get("handle") != neutral[index] or candidate.get("phase") != "candidate" \
                or type(candidate.get("generation")) is not int or candidate["generation"] <= 0 \
                or not isinstance(candidate.get("result"), dict) or set(candidate["result"]) != {"lifetime"} \
                or not _lifetime(candidate["result"]["lifetime"]):
            raise RuntimeError("Invalid actual unified candidate event")
        raw = intake["nativeAdoption"]
        raw_expected = {"status": 4 if accepted else 13, "frameState": 1 if accepted else 0,
                        "scanPresent": accepted, "uniqueFragments": 1 if accepted else 0,
                        "expectedFragments": count if accepted else 0,
                        "lifetimeKind": 2 if accepted else 0, "remainingMs": 0,
                        "protectedReads": reads, "authenticationEvents": auth}
        if not isinstance(raw, dict) or set(raw) != set(raw_expected) or raw != raw_expected \
                or raw.get("scanPresent") is not accepted \
                or any(type(raw[key]) is not int for key in raw if key != "scanPresent"):
            raise RuntimeError("Raw native unified adoption result does not match the case")
        if accepted:
            reply = intake["adoptionReply"]
            if not isinstance(reply, dict) or set(reply) != {
                    "version", "id", "handle", "generation", "selection", "session", "requestState", "progress"} \
                    or any(reply.get(key) != candidate[key] for key in ("version", "id", "handle", "generation")) \
                    or reply.get("selection") != "request" or reply.get("requestState") != "scanning" \
                    or reply.get("progress") != {"uniqueFragments": 1, "expectedFragments": count}:
                raise RuntimeError("Unified adoption did not preserve first-fragment progress")
            session = reply["session"]
            if not isinstance(session, dict) or set(session) != {
                    "version", "id", "handle", "phase", "lifetime", "stagedFinalCandidate"} \
                    or session.get("version") != 1 or session.get("id") != owner["id"] \
                    or session.get("handle") != handles[index] or session.get("phase") != "scanning" \
                    or session.get("stagedFinalCandidate") is not False or not _lifetime(session.get("lifetime")):
                raise RuntimeError("Invalid selected owner in native adoption reply")
            if intake["errorEvent"] is not None:
                raise RuntimeError("Accepted unified request emitted a neutral error")
        else:
            if intake["errorEvent"] != dict(candidate, phase="error", result={"code": "resource_limit"}) \
                    or any(owner[key] is not None for key in
                           ("firstProgress", "lastProgress", "scanReady", "review", "terminalReply")) \
                    or owner["error"] != {"code": "resource_limit"}:
                raise RuntimeError("Over-limit request crossed the unified rejection boundary")

        common = {"cameraAuthorized", "evidenceScope", "physicalCameraEvidence", "neutralFragments",
                  "logicalLifecycleOrder", "captureInstalled", "captureToken", "captureViewId",
                  "captureGeneration", "sourceEpoch", "sourceHandle", "sourceRoot", "sourceSession",
                  "sourcePreview", "sourceFenced", "firstFragmentReinjected", "captureFactsClosed", "wasRunning",
                  "closedCount", "stopConfirmed", "stopEvidence", "captureConsumerAtRelease", "rootReleased",
                  "releasedCaptureToken", "rootReleaseCallbackObserved"}
        selected_keys = {"hiddenAdoptionObserved", "selection", "terminalCapture", "selectedHandle", "selectedAckObserved",
                         "sameCaptureTransferred", "sameStableSessionAttested", "selectedEpoch", "selectedCaptureToken",
                         "selectedCaptureViewId", "selectedCaptureGeneration", "selectedRoot", "selectedSession",
                         "selectedPreview", "selectedTailFirstOrdinal", "selectedTailCount"}
        if set(record) != common | (selected_keys if accepted else set()) \
                or record.get("evidenceScope") != "synthetic_logical_capture" \
                or record.get("physicalCameraEvidence") is not False or record.get("neutralFragments") != 1 \
                or record.get("sourceHandle") != neutral[index] or record.get("firstFragmentReinjected") is not False \
                or record.get("closedCount") != 1 or record.get("stopEvidence") != "CLOSED" \
                or record.get("releasedCaptureToken") != record.get("captureToken"):
            raise RuntimeError("Invalid unified capture identity, replay or cleanup evidence")
        for key in ("cameraAuthorized", "captureInstalled", "sourceFenced", "captureFactsClosed", "wasRunning",
                    "stopConfirmed", "rootReleased", "rootReleaseCallbackObserved"):
            if record[key] is not True: raise RuntimeError("Missing exact unified capture cleanup")
        for key in ("captureToken", "captureGeneration", "sourceEpoch"):
            if type(record[key]) is not int or record[key] <= 0: raise RuntimeError("Invalid source capture identity")
        if type(record["captureViewId"]) is not int or record["captureViewId"] < 0 \
                or any(not isinstance(record[key], str) or not record[key] for key in ("sourceRoot", "sourceSession", "sourcePreview")):
            raise RuntimeError("Missing stable view/session/preview identity")
        order = ["captureInstalled", "sourceFenced"]
        if accepted:
            if record["selection"] != "request" or record["terminalCapture"] is not False \
                    or record["selectedHandle"] != handles[index] \
                    or record["selectedEpoch"] != record["sourceEpoch"] + 1 \
                    or record["selectedTailFirstOrdinal"] != 2 or record["selectedTailCount"] != count - 1:
                raise RuntimeError("Selected capture lost its owner, epoch or tail boundary")
            for key in ("hiddenAdoptionObserved", "selectedAckObserved", "sameCaptureTransferred", "sameStableSessionAttested"):
                if record[key] is not True: raise RuntimeError("Missing native selection/transfer acknowledgement")
            for key in ("CaptureToken", "CaptureViewId", "CaptureGeneration", "Root", "Session", "Preview"):
                source_key = ("capture" + key.removeprefix("Capture")) if key.startswith("Capture") else "source" + key
                if record["selected" + key] != record[source_key]:
                    raise RuntimeError("Selected capture replaced its source authority")
            order += ["nativeAdoptionProgress", "nativePrefixConsumed", "sameCaptureTransferred",
                      "nativeSelectionAckAccepted", "selectedTailResumed"]
            first, last = owner["firstProgress"], owner["lastProgress"]
            if any(not isinstance(value, dict) or set(value) != {"uniqueFragments", "expectedFragments", "lifetime"}
                   or value.get("uniqueFragments") != unique or value.get("expectedFragments") != count
                   or not _lifetime(value.get("lifetime")) for value, unique in ((first, 2), (last, count - 1))):
                raise RuntimeError("Invalid selected-tail progress receipts")
            expected_summary = {"matchedOracle": True, "operationId": expected_review["operationId"],
                                "reviewBinding": expected_review["reviewBinding"], "memberCount": len(expected_review["members"]),
                                "lifetime": {"kind": "untimed"}}
            ready = owner["scanReady"]
            if not isinstance(ready, dict) or set(ready) != {"handle", "lifetime"} \
                    or ready.get("handle") != handles[index] or not _lifetime(ready.get("lifetime")) \
                    or owner["review"] != expected_summary or owner["error"] is not None \
                    or owner["terminalReply"] != {"version": 1, "id": owner["id"], "status": "closed"}:
                raise RuntimeError("Selected request did not terminate the verified review with the exact closed reply after native cleanup")
        else: order += ["nativeAdoptionRejected"]
        consumer = "selected_request" if accepted else "source_unselected"
        order += ["captureClosedAppDrained", "syntheticCameraClosed"]
        order += ["transferredRequestRenderedHiddenAcknowledged" if accepted else "unselectedSourceRenderedHiddenAcknowledged",
                  "captureRootReleaseCallback", "captureRootReleased"]
        if accepted: order.append("nativeTerminalClosedObserved")
        order.append("homeOwnerZeroObserved")
        expected_root_reply = ({"version": 1, "id": owner["id"], "handle": handles[index],
                                "selection": "request", "status": "hidden"} if accepted else
                               {"version": 1, "id": owner["id"], "handle": neutral[index],
                                "generation": candidate["generation"], "status": "closed"})
        if intake["rootReleaseReply"] != expected_root_reply:
            raise RuntimeError("Missing exact native rendered-hidden/root-release acknowledgement")
        if record["captureConsumerAtRelease"] != consumer or record["logicalLifecycleOrder"] != order:
            raise RuntimeError("Unified hidden/transfer/drain/root-release order changed")
        expected_home = {key: False for key in ("canonicalOwnerPresent", "addressOwnerPresent", "sharedOwnerPresent",
            "unifiedOwnerPresent", "unifiedPassivePresent", "cameraOwnerPresent", "vaultBusy", "storageOwnerPresent",
            "cleanupFault", "responseRetained", "framesRetained")}
        expected_home["additionalProtectedReads"] = 0
        if home != expected_home:
            raise RuntimeError("Missing post-Home owner/storage/response cleanup witness")

    if len({record["captureToken"] for record in handoffs}) != 3:
        raise RuntimeError("Unified requests reused a capture token")
    stops = [{"handle": handles[index], "wasRunning": True, "confirmed": True} for index in (0, 2)]
    if evidence["sharedSpendCameraStops"] != stops:
        raise RuntimeError("Accepted owners did not each acknowledge camera stop")
    if evidence["cameraStopProtectedReads"] != [
        {"handle": handles[0], "protectedReads": baseline["protectedReads"]},
        {"handle": handles[2], "protectedReads": baseline["protectedReads"]},
    ]:
        raise RuntimeError("Protected review reads did not begin after each camera-stop acknowledgement")
    if evidence["authenticationEvents"] != []:
        raise RuntimeError("Public process-view review must not authenticate")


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
    record = {"schema": "vault.ios-source-part-failure.v1", "stage": stage, "detail": detail,
              "installedAppMatchesBuild": False, "nativeEvidence": None, "captureErrors": []}
    try:
        installed = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        record["installedAppMatchesBuild"] = app_identity(installed) == expected_app
    except Exception as error:
        record["captureErrors"].append(f"installed-app: {type(error).__name__}: {error}")
    try:
        data = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        source = data / "Documents/vault-ios-source-parts-evidence.json"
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
    parser.add_argument("--resource-manifest", type=Path, required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    output = claim_output_directory(args.output)
    destination = f"platform=iOS Simulator,id={args.simulator}"
    simulator, resource_sha = parse_destination(
        destination, args.resource_manifest, args.resource_owner)
    head = run(["git", "rev-parse", "HEAD"])
    source_before = source_identity()

    staged_root = os.environ.get("VAULT_PROTOCOL_V1_STAGED_ROOT")
    fixture = (staged_fixture_root(staged_root) if staged_root
               else output / "generated-source-parts")
    with (output / "generate.log").open("x") as log:
        if staged_root:
            log.write(f"frozen protocol-v1 source-part input: {fixture}\n")
        else:
            subprocess.run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                            "source-part-boundary-fixtures", fixture], cwd=ROOT,
                           stdout=log, stderr=subprocess.STDOUT, check=True, timeout=300)
    manifest, expected_review = validate_fixture_root(fixture)
    fixture_before = hashes(fixture.rglob("*"), fixture)

    build = output / "build"
    command = build_command(simulator, build)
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
    target = bundle / "vault-app-e2e/source-parts"
    if staged_root:
        if (target.is_symlink() or not target.is_dir()
                or hashes(target.rglob("*"), target) != fixture_before):
            raise RuntimeError("Frozen source-part bundle differs from the staged input")
    else:
        if target.exists() or target.is_symlink():
            raise RuntimeError("Source-part bundle destination must be fresh")
        shutil.copytree(fixture, target)
    expected_app = app_identity(bundle)

    run(["xcrun", "simctl", "uninstall", simulator, PACKAGE], optional=True)
    run(["xcrun", "simctl", "privacy", simulator, "reset", "camera", PACKAGE])
    run(["xcrun", "simctl", "install", simulator, bundle], timeout=120)
    installed = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
    if app_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from the source-part build")
    result = output / "result.xcresult"
    with (output / "test.log").open("x") as log:
        process = subprocess.run([
            "xcodebuild", "test-without-building", "-xctestrun", manifests[0],
            "-destination", destination,
            "-parallel-testing-enabled", "NO", "-only-testing:" + SELECTOR,
            "-collect-test-diagnostics", "never", "-resultBundlePath", result,
        ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=900)
    if process.returncode:
        failure = preserve_failure(output, simulator, expected_app, "test-without-building",
                                   f"xcodebuild exited with {process.returncode}")
        raise RuntimeError(f"Focused source-part UI test failed; failure evidence: {failure}")
    try:
        summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
        verify_test_result(summary, tests, simulator)
        installed_after = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
        if (app_identity(installed_after) != expected_app or app_identity(bundle) != expected_app
                or tree_identity(test_runner) != test_runner_hashes
                or sha256(regular_bytes(test_run, 4 * 1024 * 1024)) != test_run_hash):
            raise RuntimeError("App, UI runner, or test-run identity changed during the source-part test")
        data = Path(run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
        evidence_path = data / "Documents/vault-ios-source-parts-evidence.json"
        evidence = json.loads(regular_bytes(evidence_path, 512 * 1024))
        verify_evidence(evidence, manifest, expected_review)
        copied = output / "native-evidence.json"
        shutil.copyfile(evidence_path, copied)
    except Exception as error:
        failure = preserve_failure(output, simulator, expected_app, "post-test-verification",
                                   f"{type(error).__name__}: {error}")
        raise RuntimeError(f"Source-part evidence verification failed; failure evidence: {failure}") from error

    if (source_identity() != source_before or fixture_before != hashes(fixture.rglob("*"), fixture)
            or run(["git", "rev-parse", "HEAD"]) != head):
        raise RuntimeError("Source or generated fixture identity changed during execution")
    verify_resource_manifest_unchanged(args.resource_manifest, resource_sha)
    report = {
        "schema": "vault.ios-source-part-report.v3", "status": "pass", "head": head,
        "simulator": simulator, "network": "testnet", "dartDefinesSha256": define_sha256,
        "resourceManifestSha256": resource_sha, "resourceOwner": args.resource_owner,
        "sourceHashesBefore": source_before, "sourceHashesAfter": source_identity(),
        "fixtureHashesBefore": fixture_before, "fixtureHashesAfter": hashes(fixture.rglob("*"), fixture),
        "builtAppHashes": expected_app, "testRunnerHashes": test_runner_hashes,
        "testRunSha256": test_run_hash, "test": TEST, "selector": SELECTOR,
        "xcresult": str(result.relative_to(ROOT)), "nativeEvidence": str(copied.relative_to(ROOT)),
        "nativeEvidenceSha256": sha256(copied.read_bytes()),
        "syntheticOnly": ["Keychain custody", "authentication", "camera sensor stop"],
        "verified": [
            "180-source-part carrier retained its unified capture and selected tail, then its verified review terminated via terminateSigningOperation with the exact closed reply after native cleanup, without signing",
            "181-source-part native unified adoption returned status 13 without a selected owner and returned to the exact capacity Home notice",
            "fresh 87-source-part owner reached the same verified review and terminated via terminateSigningOperation with the exact closed reply after native cleanup, without signing",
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
    print("iOS 180/181/87 source-part boundary recovery passed.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError,
            subprocess.SubprocessError) as error:
        print(f"iOS source-part verification failed: {error}", file=sys.stderr)
        sys.exit(1)
