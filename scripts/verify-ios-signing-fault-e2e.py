#!/usr/bin/env python3
"""Build, run, and strictly verify the excluded iOS signing-fault lane."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import tempfile
import time
import re

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
TESTNET_FIXTURE_NETWORK = "testnet"
FROZEN_MANIFEST_SHA256 = "b5aeb9c19dea810ce6625380d51f04fb9d6af62ff97608464473c8220eb80629"
VALID_FRAMES_SHA256 = "0a5d8c85701879714ac77c122c5fff048827a8e896c50d8f800e853dbf4f0be8"
VALID_PAYLOAD_SHA256 = "644f880578e405c6299207236939a4987a2c8642ab8ebe3869ce1572dcef20c3"
CAMERA_SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSigningFaultCameraPermissionDenied"
BATCH_SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSigningFaultBatch"
REPLAY_SELECTOR = "RunnerAppUITests/AppFlowUITests/testIOSSigningFaultConsumedLeaseReplay"
CASE_ORDER = (
    "camera_permission_denied", "review_auth_denied", "sign_auth_denied",
    "background_held_sign_completion", "expired_held_sign_completion",
    "custody_missing_at_sign", "custody_corrupt_at_sign",
    "response_render_rejected", "consumed_lease_replay",
)
COUNTERS = (
    "reviewKeyLoadAttempts", "signKeyLoadAttempts", "reviewSeedReadsSucceeded",
    "signSeedReadsSucceeded", "reviewNativeCalls", "reviewNativeSuccesses",
    "signNativeCalls", "signNativeSuccesses", "finishResponsesHeld",
    "finishResponsesReleased", "finishResponsesDiscardedLate",
    "renderFaultsInjected", "oldCompletionDispatched",
)
EXPECTED_COUNTERS = {
    "camera_permission_denied": (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    "review_auth_denied": (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    "sign_auth_denied": (1, 1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "background_held_sign_completion": (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1),
    "expired_held_sign_completion": (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0),
    "custody_missing_at_sign": (1, 0, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "custody_corrupt_at_sign": (1, 1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "response_render_rejected": (1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 0),
    "consumed_lease_replay": (1, 1, 1, 1, 1, 1, 2, 1, 0, 0, 0, 0, 0),
}
TERMINALS = {
    "camera_permission_denied": "camera_permission_denied",
    "review_auth_denied": "review_auth_denied",
    "sign_auth_denied": "sign_auth_denied",
    "background_held_sign_completion": "background_revoked",
    "expired_held_sign_completion": "expired",
    "custody_missing_at_sign": "custody_missing",
    "custody_corrupt_at_sign": "custody_corrupt",
    "response_render_rejected": "response_render_rejected",
    "consumed_lease_replay": "response_acknowledged",
}
EXPECTED_UI = {
    "camera_permission_denied": ["Camera permission is required. Allow it in settings and retry."],
    "review_auth_denied": ["Request closed. Start a new scan when you are ready."],
    "sign_auth_denied": ["Review send", "Request closed. Start a new scan when you are ready."],
    "background_held_sign_completion": ["Review send"],
    "expired_held_sign_completion": ["Review send", "Request expired. Scan it again to start a new review."],
    "custody_missing_at_sign": ["Review send", "Protected storage is missing"],
    "custody_corrupt_at_sign": ["Review send", "Your wallet data didn't pass its check"],
    "response_render_rejected": ["Review send", "Signed response unavailable. Check Vizor before signing again."],
    "consumed_lease_replay": ["Review send", "Show to Vizor"],
}
EXPECTED_AUTH_SOURCES = {
    "camera_permission_denied": [], "review_auth_denied": ["deny"],
    "sign_auth_denied": ["allow", "deny"],
    "background_held_sign_completion": ["allow", "allow"],
    "expired_held_sign_completion": ["allow", "allow"],
    "custody_missing_at_sign": ["allow"],
    "custody_corrupt_at_sign": ["allow", "allow"],
    "response_render_rejected": ["allow", "allow"],
    "consumed_lease_replay": ["allow", "allow"],
}
REQUIRED_EVENTS = {
    "camera_permission_denied": ["cameraPermissionDenied"],
    "review_auth_denied": ["inputFramesFullOwner", "reviewStage", "reviewKeyLoadAttempt", "reviewAuthenticationDenied", "reviewAuthenticationRevoked", "inputFramesFirstFragmentOwner"],
    "sign_auth_denied": ["inputFramesFullOwner", "reviewNativeSuccess", "signStage", "signKeyLoadAttempt", "signAuthenticationDenied", "signAuthenticationRevoked", "inputFramesFirstFragmentOwner"],
    "background_held_sign_completion": ["inputFramesFullOwner", "signNativeSuccess", "finishResponseHeld", "backgroundRetirementObserved", "finishResponseReleased", "oldSigningCompletionDispatched", "finishResponseDiscardedLate", "inputFramesFirstFragmentOwner", "oldCompletionIgnoredByReplacement"],
    "expired_held_sign_completion": ["inputFramesFullOwner", "signNativeSuccess", "finishResponseHeld", "finishResponseReleased", "expiredResponseRejected", "inputFramesFirstFragmentOwner"],
    "custody_missing_at_sign": ["inputFramesFullOwner", "reviewNativeSuccess", "custodyKeyMarkerDeleted", "missingCustodyRejected"],
    "custody_corrupt_at_sign": ["inputFramesFullOwner", "reviewNativeSuccess", "custodyCiphertextCorrupted", "corruptCustodyRejected"],
    "response_render_rejected": ["inputFramesFullOwner", "signNativeSuccess", "responseConversionFaultInjected", "responseConversionRejected", "inputFramesFirstFragmentOwner"],
    "consumed_lease_replay": ["inputFramesFullOwner", "signNativeSuccess", "signNativeFailure", "consumedLeaseReplayed", "firstResponseVisible", "firstResponseDisplayedAndClosed", "inputFramesFirstFragmentOwner"],
}
CASE_KEYS = {
    "id", "terminal", "actualEventSequence", "exactUiStrings", "permissionDialog",
    "actualCameraAuthorizationStatus", "inputFramesSha256",
    "oldCompletionAffectedReplacement", "configuredDeadlineMs", "releasedAfterDeadline",
    *COUNTERS, "replayStatus",
    "replayResponseBytes", "heldPhase", "heldNativeRemainingMs", "heldElapsedMs",
    "runtimeSnapshots", "finishDeliveryObservations", "authenticationEvents",
}
RUNTIME_SNAPSHOT_KEYS = {
    "witness", "source", "sharedOwner", "sharedPhase", "responseLeaseRetained",
    "framesRetained", "cleanupFault", "cameraOwner", "vaultBusy",
}
ALLOWED_CHANGES = {
    "app/ios/AppE2E/IOSSigningFaultE2E.swift", "app/ios/AppE2E/IOSAppE2E.swift",
    "app/ios/RunnerAppUITests/AppFlowUITests.swift", "app/ios/Runner.xcodeproj/project.pbxproj",
    "scripts/verify-ios-signing-fault-e2e.py", "scripts/test-verify-ios-signing-fault-e2e.py",
    "app/ios/Runner/NativeBridge.swift", "app/ios/Runner/SharedSpendCoordinator.swift",
}
FORBIDDEN_KEYS = {"payload", "request", "response", "frames", "qr", "seed", "mnemonic", "protected"}


def run(command, *, timeout=1800, check=True):
    result = subprocess.run([str(x) for x in command], cwd=ROOT, text=True,
                            capture_output=True, timeout=timeout)
    if check and result.returncode:
        raise RuntimeError(f"Command failed ({result.returncode}): {Path(str(command[0])).name}\n{result.stderr[-2000:]}")
    return result


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def is_hex64(value) -> bool:
    return isinstance(value, str) and len(value) == 64 and set(value) <= set("0123456789abcdef")


def regular_bytes(path, maximum=256 * 1024, *, allow_empty=False):
    path = Path(path); before = path.lstat()
    if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
            or before.st_size > maximum or (not allow_empty and before.st_size == 0)):
        raise RuntimeError(f"Unsafe evidence file: {path}")
    data = path.read_bytes(); after = path.lstat()
    if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"Evidence changed while reading: {path}")
    return data


def strict_subsequence(events, required):
    cursor = iter(events)
    if not all(any(item == expected for item in cursor) for expected in required):
        raise RuntimeError("Required native event order is absent")


def reject_sensitive(value):
    if isinstance(value, dict):
        for key, nested in value.items():
            if key.lower() in FORBIDDEN_KEYS:
                raise RuntimeError("Evidence contains transport or protected material")
            reject_sensitive(nested)
    elif isinstance(value, list):
        for nested in value: reject_sensitive(nested)
    elif isinstance(value, str) and ("ur:bytes/" in value.lower() or len(value) > 512):
        raise RuntimeError("Evidence contains an unsafe long string")


def verify_case_evidence(document, case, run_id=None):
    if set(document) != {"schema", "syntheticCustodyOnly", "osInvalidationCoverage", "runId", "nonce", "case"}:
        raise RuntimeError("Invalid signing-fault envelope keys")
    if (document["schema"] != "vault.ios-signing-faults.v1"
            or document["syntheticCustodyOnly"] is not True
            or document["osInvalidationCoverage"] != "unavailable"
            or not is_hex64(document["runId"]) or not is_hex64(document["nonce"])
            or (run_id is not None and document["runId"] != run_id)):
        raise RuntimeError("Invalid signing-fault envelope identity")
    item = document["case"]
    if not isinstance(item, dict) or set(item) != CASE_KEYS or item["id"] != case:
        raise RuntimeError("Invalid signing-fault case schema")
    reject_sensitive(item)
    if item["terminal"] != TERMINALS[case]:
        raise RuntimeError(f"Wrong terminal for {case}")
    if (item["exactUiStrings"] != EXPECTED_UI[case]
            or item["permissionDialog"] is not (case == "camera_permission_denied")):
        raise RuntimeError(f"Wrong UI evidence for {case}")
    expected_camera_authorization = 2 if case == "camera_permission_denied" else 3
    if (type(item["actualCameraAuthorizationStatus"]) is not int
            or item["actualCameraAuthorizationStatus"] != expected_camera_authorization):
        raise RuntimeError(f"Wrong actual camera authorization for {case}")
    expected_input_frames = None if case == "camera_permission_denied" else VALID_FRAMES_SHA256
    if item["inputFramesSha256"] != expected_input_frames:
        raise RuntimeError(f"Wrong actual input frame bytes for {case}")
    for key, expected in zip(COUNTERS, EXPECTED_COUNTERS[case]):
        if type(item[key]) is not int or item[key] != expected:
            raise RuntimeError(f"Wrong {key} for {case}")
    events = item["actualEventSequence"]
    if not isinstance(events, list) or not all(isinstance(x, str) and len(x) <= 80 for x in events):
        raise RuntimeError("Invalid event sequence")
    strict_subsequence(events, REQUIRED_EVENTS[case])
    deliveries = item["finishDeliveryObservations"]
    if not isinstance(deliveries, list):
        raise RuntimeError("Invalid finish delivery observations")
    if case in {"background_held_sign_completion", "expired_held_sign_completion"}:
        expected_delivery = [{
            "source": "IOSSharedSpendCoordinator.finishProtected.completion",
            "stage": "callback", "primaryOwner": True,
            "accepted": case == "expired_held_sign_completion",
            "outcome": "failure",
        }]
        if deliveries != expected_delivery:
            raise RuntimeError("Held finish outcome was not observed at the actual coordinator delivery guard")
        if case == "background_held_sign_completion":
            if events.index("finishResponseReleased") >= events.index("finishResponseDiscardedLate"):
                raise RuntimeError("Held finish delivery outcome preceded the native finish return")
        elif events.index("finishResponseReleased") >= events.index("expiredResponseRejected"):
            raise RuntimeError("Typed expiry preceded the released native finish result")
    elif deliveries:
        raise RuntimeError("Unexpected finish delivery observation")
    auth = item["authenticationEvents"]
    sources = EXPECTED_AUTH_SOURCES[case]
    if len(auth) != 2 * len(sources):
        raise RuntimeError("Wrong authentication event count")
    for index, source in enumerate(sources, 1):
        if auth[2 * index - 2] != {"sequence": index, "event": "presented"}:
            raise RuntimeError("Authentication presentation order changed")
        resolved = auth[2 * index - 1]
        if resolved != {"sequence": index, "event": "resolved", "source": source}:
            raise RuntimeError("Authentication resolution order changed")
    snapshots = item["runtimeSnapshots"]
    if not isinstance(snapshots, list) or not snapshots:
        raise RuntimeError("Actual runtime observation is absent")
    for snapshot in snapshots:
        if (not isinstance(snapshot, dict) or set(snapshot) != RUNTIME_SNAPSHOT_KEYS
                or snapshot["source"] != "NativeBridge.appE2ERuntimeSnapshot"
                or snapshot["witness"] not in {"held", "retiring", "replacementAccepted", "drained",
                                                    "responseVisible", "responseClosed"}
                or not all(type(snapshot[key]) is bool for key in (
                    "sharedOwner", "responseLeaseRetained", "framesRetained", "cleanupFault",
                    "cameraOwner", "vaultBusy"))
                or not (snapshot["sharedPhase"] is None or isinstance(snapshot["sharedPhase"], str))):
            raise RuntimeError("Invalid actual runtime snapshot")
    drained = [snapshot for snapshot in snapshots if snapshot["witness"] == "drained"]
    if len(drained) != 1 or drained[0] != {
        "witness": "drained", "source": "NativeBridge.appE2ERuntimeSnapshot",
        "sharedOwner": False, "sharedPhase": None, "responseLeaseRetained": False,
        "framesRetained": False, "cleanupFault": False, "cameraOwner": False,
        "vaultBusy": False,
    }:
        raise RuntimeError("Actual coordinator, camera, response, frame, or vault state did not drain")
    if case == "camera_permission_denied" and snapshots != drained:
        raise RuntimeError("Camera denial unexpectedly created shared-spend runtime evidence")
    if case != "camera_permission_denied":
        if not any(snapshot["witness"] == "retiring" and snapshot["sharedOwner"]
                   and snapshot["sharedPhase"] == "retiring" for snapshot in snapshots):
            raise RuntimeError("Actual coordinator retirement was not observed")
        replacements = [snapshot for snapshot in snapshots
                        if snapshot["witness"] == "replacementAccepted"]
        if case in {"custody_missing_at_sign", "custody_corrupt_at_sign"}:
            if replacements:
                raise RuntimeError("Custody-fault storage block unexpectedly admitted a replacement")
        elif not any(snapshot["sharedOwner"] for snapshot in replacements):
            raise RuntimeError("Actual replacement owner was not observed")
    if case == "expired_held_sign_completion":
        held = [snapshot for snapshot in snapshots if snapshot["witness"] == "held"]
        if (type(item["configuredDeadlineMs"]) is not int
                or not 1 <= item["configuredDeadlineMs"] <= 120000
                or item["releasedAfterDeadline"] is not True
                or type(item["heldElapsedMs"]) is not int or item["heldElapsedMs"] < 120250
                or item["heldElapsedMs"] < item["configuredDeadlineMs"]):
            raise RuntimeError("Deadline hold did not cross the real 120.25 second boundary")
        if len(held) != 1 or not held[0]["sharedOwner"] or held[0]["sharedPhase"] != "authorizing":
            raise RuntimeError("Deadline hold lacks an actual authorizing-owner observation")
    if case == "background_held_sign_completion":
        held = [snapshot for snapshot in snapshots if snapshot["witness"] == "held"]
        if (item["oldCompletionAffectedReplacement"] is not False or item["heldPhase"] != 8
                or len(held) != 1 or not held[0]["sharedOwner"]
                or held[0]["sharedPhase"] != "authorizing"):
            raise RuntimeError("Background late completion isolation is absent")
    if case == "consumed_lease_replay" and (item["replayStatus"] != 6 or item["replayResponseBytes"] != 0):
        raise RuntimeError("Consumed lease did not reject the exact replay")
    replay_observations = [snapshot for snapshot in snapshots
                           if snapshot["witness"] in {"responseVisible", "responseClosed"}]
    if case == "consumed_lease_replay":
        expected_replay_observations = [{
            "witness": "responseVisible", "source": "NativeBridge.appE2ERuntimeSnapshot",
            "sharedOwner": True, "sharedPhase": "responded",
            "responseLeaseRetained": True, "framesRetained": True,
            "cleanupFault": False, "cameraOwner": False, "vaultBusy": False,
        }, {
            "witness": "responseClosed", "source": "NativeBridge.appE2ERuntimeSnapshot",
            "sharedOwner": False, "sharedPhase": None,
            "responseLeaseRetained": False, "framesRetained": False,
            "cleanupFault": False, "cameraOwner": False, "vaultBusy": False,
        }]
        if replay_observations != expected_replay_observations:
            raise RuntimeError("Replay response visibility and closure were not observed exactly")
        shown = snapshots.index(replay_observations[0])
        closed = snapshots.index(replay_observations[1])
        drained_index = snapshots.index(drained[0])
        if not shown < closed < drained_index:
            raise RuntimeError("Replay response observations are out of order")
    elif replay_observations:
        raise RuntimeError("Unexpected replay response observation")
    if case == "response_render_rejected" and item["renderFaultsInjected"] != 1:
        raise RuntimeError("Render rejection was not injected exactly once")
    return item


def claim_output(value):
    artifacts = (ROOT / "artifacts").resolve()
    artifacts.mkdir(exist_ok=True)
    output = Path(value)
    output = (output if output.is_absolute() else ROOT / output).resolve()
    if output.parent != artifacts or output.exists() or output.is_symlink():
        raise RuntimeError("Output must be a fresh direct child of ROOT/artifacts")
    output.mkdir(mode=0o700)
    return output


def write_failure(output, execution_error, restoration_error, restoration_attempted,
                  resource_manifest_sha256=None, resource_manifest_post_sha256=None,
                  partial_evidence_error=None):
    failure = {
        "schema": "vault.ios-signing-fault-failure.v1",
        "executionFailure": None if execution_error is None else
            f"{type(execution_error).__name__}: {execution_error}",
        "restorationFailure": None if restoration_error is None else
            f"{type(restoration_error).__name__}: {restoration_error}",
        "restorationAttempted": restoration_attempted,
        "partialEvidenceFailure": None if partial_evidence_error is None else
            f"{type(partial_evidence_error).__name__}: {partial_evidence_error}",
        "resourceManifestSha256": resource_manifest_sha256,
        "resourceManifestPostRestoreSha256": resource_manifest_post_sha256,
    }
    path = Path(output) / "failure.json"
    path.write_text(json.dumps(failure, indent=2, sort_keys=True) + "\n")
    return failure


def validate_owned_simulator(manifest_path, resource_key, resource_owner, simulator):
    if (not isinstance(resource_key, str) or not re.fullmatch(r"[a-z][a-z0-9_]{0,63}", resource_key)
            or not isinstance(resource_owner, str) or not 1 <= len(resource_owner) <= 128):
        raise RuntimeError("Invalid typed Simulator resource selection")
    data = regular_bytes(manifest_path, 64 * 1024)
    try: manifest = json.loads(data)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise RuntimeError("Invalid Simulator resource manifest") from error
    if not isinstance(manifest, dict) or resource_key not in manifest:
        raise RuntimeError("Simulator resource key is absent")
    record = manifest[resource_key]
    keys = {"id", "name", "model", "runtime", "owner", "purpose"}
    if (not isinstance(record, dict) or set(record) != keys
            or any(not isinstance(record[key], str) or not 1 <= len(record[key]) <= 256 for key in keys)
            or record["id"] != simulator or record["owner"] != resource_owner
            or record["purpose"] != "isolated-software-acceptance"
            or re.fullmatch(r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}", simulator) is None):
        raise RuntimeError("Simulator resource record does not authorize this exact owned target")

    inventory = json.loads(run(["xcrun", "simctl", "list", "--json"], timeout=60).stdout)
    matches = []
    runtime_identifier = None
    for identifier, devices in inventory.get("devices", {}).items():
        for device in devices:
            if device.get("udid") == simulator:
                matches.append(device); runtime_identifier = identifier
    if len(matches) != 1:
        raise RuntimeError("Owned Simulator is absent or ambiguous in simctl inventory")
    device = matches[0]
    device_types = {item.get("identifier"): item for item in inventory.get("devicetypes", [])}
    runtimes = {item.get("identifier"): item for item in inventory.get("runtimes", [])}
    device_type = device_types.get(device.get("deviceTypeIdentifier"), {})
    runtime = runtimes.get(runtime_identifier, {})
    if (device.get("name") != record["name"] or device.get("state") != "Booted"
            or device.get("isAvailable") is not True or device_type.get("name") != record["model"]
            or runtime.get("name") != record["runtime"] or runtime.get("isAvailable") is not True):
        raise RuntimeError("Actual simctl metadata differs from the owned Simulator record")
    return sha256(data), record


def git(*args):
    return run(["git", *args], timeout=60).stdout.strip()


def verify_source(revision, tree):
    if not is_hex64(revision) and len(revision) != 40: raise RuntimeError("Invalid source revision")
    if not is_hex64(tree) and len(tree) != 40: raise RuntimeError("Invalid source tree")
    if git("rev-parse", "HEAD") != revision or git("rev-parse", "HEAD^{tree}") != tree:
        raise RuntimeError("Source revision/tree differs from explicit input")
    if git("status", "--porcelain=v1"):
        raise RuntimeError("Signing-fault verification requires the exact clean source revision/tree")


def verify_producer_linkage(
    coordinator_source=None, adapter_source=None, consumer_source=None, ui_test_source=None
):
    source = coordinator_source
    if source is None:
        source = regular_bytes(
            ROOT / "app/ios/Runner/SharedSpendCoordinator.swift", 256 * 1024).decode()
    adapter = adapter_source
    if adapter is None:
        adapter = regular_bytes(
            ROOT / "app/ios/AppE2E/IOSSigningFaultE2E.swift", 256 * 1024).decode()
    consumer = consumer_source
    if consumer is None:
        consumer = regular_bytes(
            ROOT / "app/ios/AppE2E/IOSAppE2E.swift", 512 * 1024).decode()
    ui_test = ui_test_source
    if ui_test is None:
        ui_test = regular_bytes(
            ROOT / "app/ios/RunnerAppUITests/AppFlowUITests.swift", 512 * 1024).decode()
    producer = "finishProtected(review.binding, current.deadline, current.storageOwner) { result in"
    ownership = "let deliveryAccepted = self.operation === current && current.phase == .authorizing"
    observed = "IOSSigningFaultE2E.observeFinishDelivery("
    observed_arguments = "id: current.id, accepted: deliveryAccepted, succeeded: deliverySucceeded)"
    guard = "guard deliveryAccepted else {"
    phase = "switch self.phase(lease, expected: 8) {"
    phase_observed = "IOSSigningFaultE2E.observeFinishPhaseRejection("
    phase_arguments = "id: current.id, code: self.sharedErrorCode(failure))"
    rejected = "response.close(); self.retire(current, failure); return"
    if (source.count(observed) != 1 or source.count(producer) != 1
            or source.count(ownership) != 1 or source.count(observed_arguments) != 1
            or source.count(guard) != 1 or source.count(phase_observed) != 1
            or source.count(phase_arguments) != 1):
        raise RuntimeError("Held-finish producer linkage is absent or ambiguous")
    producer_index = source.index(producer)
    ownership_index = source.index(ownership)
    observed_index = source.index(observed)
    guard_index = source.index(guard)
    phase_index = source.index(phase, guard_index)
    phase_observed_index = source.index(phase_observed)
    rejected_index = source.index(rejected, phase_index)
    if not (producer_index < ownership_index < observed_index < guard_index
            < phase_index < phase_observed_index < rejected_index):
        raise RuntimeError("Held-finish observation is not attached to the coordinator delivery guard")
    native_call = "let result = call()"
    held = "finishResponsesHeld += 1"
    released = 'finishResponsesReleased += 1; record("finishResponseReleased")'
    returned = "return result"
    expired_error = 'selected == "expired_held_sign_completion" && code == "expired"'
    expired_receipt = 'record("expiredResponseRejected")'
    markers = (native_call, held, released, returned, expired_error, expired_receipt)
    if any(adapter.count(marker) != 1 for marker in markers):
        raise RuntimeError("Held-finish adapter producer linkage is absent or ambiguous")
    if not (adapter.index(native_call) < adapter.index(held) < adapter.index(released)
            < adapter.index(returned)) or not (
                adapter.index(expired_error) < adapter.index(expired_receipt)):
        raise RuntimeError("Held-finish adapter does not preserve native, hold, release, and expiry order")
    branch_markers = ('case "error":', 'case "revoked":', "default:")
    if any(adapter.count(marker) != 1 for marker in branch_markers):
        raise RuntimeError("Signing-fault adapter phase routing is absent or ambiguous")
    error_start = adapter.index(branch_markers[0])
    revoked_start = adapter.index(branch_markers[1], error_start)
    revoked_end = adapter.index(branch_markers[2], revoked_start)
    error_branch = adapter[error_start:revoked_start]
    revoked_branch = adapter[revoked_start:revoked_end]
    auth_routes = (
        ('selected == "review_auth_denied" && id == primaryOwner',
         'record("reviewAuthenticationRevoked")'),
        ('selected == "sign_auth_denied" && id == primaryOwner',
         'record("signAuthenticationRevoked")'),
    )
    if (any(route in error_branch or receipt in error_branch for route, receipt in auth_routes)
            or any(revoked_branch.count(route) != 1 or revoked_branch.count(receipt) != 1
                   or revoked_branch.index(route) > revoked_branch.index(receipt)
                   for route, receipt in auth_routes)):
        raise RuntimeError("Authentication denial is not linked to primary-owner revocation")
    signing_call = "IOSSigningFaultE2E.cameraInput(owner: admission.handle)"
    intake_guard = "admission.purpose == .requestReview && signingInput == nil"
    intake_call = "IOSAppE2E.configureIntakeFault(admission: admission)"
    signing_branch = "if let signingInput {"
    signing_assignment = "frames = signingInput"
    legacy_fallback = 'fixture = "request-frames"'
    if (consumer.count(signing_call) != 1 or consumer.count(intake_guard) != 1
            or consumer.count(intake_call) != 1 or consumer.count(signing_branch) != 1
            or consumer.count(signing_assignment) != 1 or consumer.count(legacy_fallback) != 1
            or "IOSSigningFaultE2E.cameraOwnerBegan()" in consumer
            or not (consumer.index(signing_call) < consumer.index(intake_guard)
                    < consumer.index(intake_call) < consumer.index(signing_branch)
                    < consumer.index(signing_assignment) < consumer.index(legacy_fallback))):
        raise RuntimeError("Signing-fault camera input is not linked ahead of legacy fallback")
    input_markers = (
        'subdirectory: "vault-app-e2e/intake-faults/valid-current-request"',
        "info.st_size == 8265 && info.st_size <= 96 * 1024",
        f'digest == "{VALID_FRAMES_SHA256}"',
        "frames.count == 5 && frames.allSatisfy",
        "inputFramesSha256 = digest",
        'record("inputFramesFullOwner")',
        'record("inputFramesFirstFragmentOwner")',
        "return [frames[0]]",
    )
    if any(adapter.count(marker) != 1 for marker in input_markers):
        raise RuntimeError("Signing-fault frozen camera input validation is absent or ambiguous")
    replay_adapter_markers = (
        'selected == "consumed_lease_replay"',
        "!replayResponseVisible && !replayResponseClosed",
        'value.sharedOwner && value.sharedPhase == "responded"',
        "value.responseLeaseRetained && value.framesRetained",
        "replayResponseVisible = true",
        'record("firstResponseVisible")',
        "replayResponseVisible && !replayResponseClosed",
        "!value.sharedOwner && value.sharedPhase == nil",
        "!value.responseLeaseRetained && !value.framesRetained",
        "replayResponseClosed = true",
        'record("firstResponseDisplayedAndClosed")',
        "precondition(raw.hasPrefix(prefix))",
        'CFNotificationName("\\(prefix)\\(action)-written" as CFString)',
    )
    if any(adapter.count(marker) < 1 for marker in replay_adapter_markers):
        raise RuntimeError("Replay response observation is not linked to actual runtime state")
    if (adapter.count('terminal = "response_acknowledged"') != 1
            or adapter.count('record("firstResponseDisplayedAndClosed")') != 1):
        raise RuntimeError("Replay success can be terminalized outside the closed observation")
    replay_test_start = ui_test.index('XCTAssertEqual(scenario, "consumed_lease_replay")')
    replay_test_end = ui_test.index("try proveSigningFaultReplacement(fromHome: true)", replay_test_start)
    replay_test = ui_test[replay_test_start:replay_test_end]
    replay_ui_markers = (
        'waitForScreen(identifier: "vault.screen.response", expectedText: "Step 2 of 2")',
        'let responseQr = waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")',
        'XCTAssertTrue(responseQr.label.hasPrefix("Signed response QR frame "))',
        'try captureSigningFaultObservation("response-visible")', 'tap(identifier: "vault.response.done")',
        "waitForLockedHome()", 'try captureSigningFaultObservation("response-closed")',
    )
    if (any(replay_test.count(marker) != 1 for marker in replay_ui_markers)
            or [replay_test.index(marker) for marker in replay_ui_markers]
            != sorted(replay_test.index(marker) for marker in replay_ui_markers)):
        raise RuntimeError("Replay UI does not bind shown and closed observations in order")
    replay_ui_support = (
        'let prefix = "com.keplr.vizor.vault.signing-fault.\\(runId).\\(nonce)."',
        'DarwinSignal(test: self, name: prefix + action + "-written")',
        "DarwinSignal.post(prefix + action)",
    )
    if any(ui_test.count(marker) != 1 for marker in replay_ui_support):
        raise RuntimeError("Replay UI observation signal is not run and nonce bound")


def build_command(simulator, build, fixture_root):
    return ["xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
            "-configuration", "Debug", "-sdk", "iphonesimulator",
            "-destination", f"platform=iOS Simulator,id={simulator}", "-derivedDataPath", str(build),
            "CODE_SIGNING_ALLOWED=NO", "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E",
            f"VAULT_APP_BUNDLE_IDENTIFIER={PACKAGE}", f"VAULT_E2E_FIXTURE_NETWORK={TESTNET_FIXTURE_NETWORK}",
            f"VAULT_IOS_INTAKE_FAULT_FIXTURE_ROOT={fixture_root}", "-parallel-testing-enabled", "NO"]


def execution_scope(case):
    if case is None:
        return CASE_ORDER, ((CAMERA_SELECTOR, "camera", 900), (BATCH_SELECTOR, "batch", 1800))
    if case == "consumed_lease_replay":
        return (case,), ((REPLAY_SELECTOR, "replay", 900),)
    raise RuntimeError("Unsupported signing-fault case scope")


def inject_test_manifest(original, destination, selector, run_id, nonce):
    original = Path(original); destination = Path(destination)
    if (selector not in {CAMERA_SELECTOR, BATCH_SELECTOR, REPLAY_SELECTOR}
            or not is_hex64(run_id) or not is_hex64(nonce) or run_id == nonce):
        raise RuntimeError("Invalid signing-fault test manifest binding")
    if destination.exists() or destination.is_symlink() or original.parent != destination.parent:
        raise RuntimeError("Effective test manifest must be new and beside its original")
    original_bytes = regular_bytes(original, 8 * 1024 * 1024)
    try: manifest = plistlib.loads(original_bytes)
    except plistlib.InvalidFileException as error:
        raise RuntimeError("Invalid original iOS test manifest") from error
    if (not isinstance(manifest, dict)
            or set(manifest) != {"RunnerAppUITests", "__xctestrun_metadata__"}
            or not isinstance(manifest["RunnerAppUITests"], dict)
            or not isinstance(manifest["__xctestrun_metadata__"], dict)
            or manifest["__xctestrun_metadata__"].get("FormatVersion") != 1):
        raise RuntimeError("Unexpected iOS test manifest schema")
    target = manifest["RunnerAppUITests"]
    bindings = {
        "VAULT_IOS_SIGNING_FAULT_RUN_ID": run_id,
        "VAULT_IOS_SIGNING_FAULT_NONCE": nonce,
    }
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables",
                "UITargetAppEnvironmentVariables"):
        values = target.get(key, {})
        if (not isinstance(values, dict)
                or any(not isinstance(name, str) or not isinstance(value, str)
                       for name, value in values.items())):
            raise RuntimeError("Invalid iOS test manifest environment")
        values = dict(values)
        for name in bindings: values.pop(name, None)
        if key != "UITargetAppEnvironmentVariables": values.update(bindings)
        target[key] = values
    target["OnlyTestIdentifiers"] = [selector.removeprefix("RunnerAppUITests/")]
    target.pop("SkipTestIdentifiers", None)
    target["UITargetAppCommandLineArguments"] = []
    with destination.open("xb") as stream:
        plistlib.dump(manifest, stream, sort_keys=True)
    effective_bytes = regular_bytes(destination, 8 * 1024 * 1024)
    effective = plistlib.loads(effective_bytes)
    effective_target = effective["RunnerAppUITests"]
    if (effective_target.get("OnlyTestIdentifiers") != [selector.removeprefix("RunnerAppUITests/")]
            or "SkipTestIdentifiers" in effective_target
            or effective_target.get("EnvironmentVariables", {}).get(
                "VAULT_IOS_SIGNING_FAULT_RUN_ID") != run_id
            or effective_target.get("TestingEnvironmentVariables", {}).get(
                "VAULT_IOS_SIGNING_FAULT_NONCE") != nonce
            or any(name in effective_target.get("UITargetAppEnvironmentVariables", {})
                   for name in bindings)):
        raise RuntimeError("Effective iOS test manifest binding changed")
    return sha256(original_bytes), sha256(effective_bytes)


def test_command(manifest, simulator, selector, result):
    return ["xcodebuild", "test-without-building", "-xctestrun", manifest,
            "-destination", f"platform=iOS Simulator,id={simulator}",
            "-parallel-testing-enabled", "NO", "-only-testing:" + selector,
            "-collect-test-diagnostics", "never", "-resultBundlePath", result]


def verify_xcresult(path, expected_identifier):
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                              "--path", path, "--compact"], timeout=60).stdout)
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests",
                            "--path", path, "--compact"], timeout=60).stdout)
    if (summary.get("result") != "Passed" or summary.get("totalTestCount") != 1
            or summary.get("passedTests") != 1 or summary.get("failedTests") != 0
            or summary.get("skippedTests") != 0 or summary.get("expectedFailures") != 0):
        raise RuntimeError("Focused selector did not pass exactly once")
    identifiers = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                identifiers.append((node.get("nodeIdentifier", "").removesuffix("()"), node.get("result")))
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    expected = expected_identifier.removeprefix("RunnerAppUITests/")
    if identifiers != [(expected, "Passed")]:
        raise RuntimeError("xcresult contains an extra, missing, skipped, or retried test")


def app_container(simulator, kind):
    result = run(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, kind], check=False, timeout=30)
    return Path(result.stdout.strip()) if result.returncode == 0 and result.stdout.strip() else None


def capture_partial_case_evidence(simulator, output, requested_cases=CASE_ORDER):
    requested_cases = tuple(requested_cases)
    if (not requested_cases or len(set(requested_cases)) != len(requested_cases)
            or any(case not in CASE_ORDER for case in requested_cases)):
        raise RuntimeError("Invalid partial signing-fault case scope")
    data = app_container(simulator, "data")
    if data is None:
        raise RuntimeError("Missing signing-fault app data container for partial evidence")
    destination = Path(output) / "partial-case-evidence"
    if destination.exists() or destination.is_symlink():
        raise RuntimeError("Partial signing-fault evidence output must be fresh")
    destination.mkdir(mode=0o700)
    cases = []
    for case in requested_cases:
        name = f"vault-ios-signing-fault-{case}.json"
        source = data / "Documents" / name
        try:
            payload = regular_bytes(source, 128 * 1024)
        except FileNotFoundError:
            continue
        target = destination / name
        target.write_bytes(payload)
        copied = regular_bytes(target, 128 * 1024)
        if copied != payload:
            raise RuntimeError("Partial signing-fault evidence changed while copying")
        cases.append({"id": case, "file": name, "bytes": len(payload),
                      "sha256": sha256(payload)})
    index = {
        "schema": "vault.ios-signing-fault-partial-evidence.v1",
        "accepted": False,
        "bundleIdentifier": PACKAGE,
        "requestedCases": list(requested_cases),
        "cases": cases,
    }
    (destination / "index.json").write_text(
        json.dumps(index, indent=2, sort_keys=True) + "\n")
    return index


def regular_tcc_database(path):
    path = Path(path)
    try: info = path.lstat()
    except OSError as error:
        raise RuntimeError("Simulator TCC database is unavailable") from error
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size == 0:
        raise RuntimeError("Simulator TCC database is not an existing regular file")
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)


def simulator_tcc_database(simulator):
    if (not isinstance(simulator, str)
            or re.fullmatch(r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}", simulator) is None):
        raise RuntimeError("Invalid Simulator UUID for TCC inspection")
    try:
        inventory = json.loads(run(["xcrun", "simctl", "list", "--json"], timeout=60).stdout)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise RuntimeError("Could not read Simulator inventory for TCC inspection") from error
    matches = [device for devices in inventory.get("devices", {}).values() for device in devices
               if device.get("udid") == simulator]
    if len(matches) != 1:
        raise RuntimeError("TCC Simulator is absent or ambiguous in simctl inventory")
    device = matches[0]
    data_path = device.get("dataPath")
    if (device.get("udid") != simulator or device.get("state") != "Booted"
            or device.get("isAvailable") is not True or not isinstance(data_path, str)):
        raise RuntimeError("TCC Simulator is not the exact available Booted target")
    root = Path(data_path)
    if not root.is_absolute() or root.name != "data" or root.parent.name != simulator:
        raise RuntimeError("Simulator inventory returned an invalid dataPath")
    database = root / "Library" / "TCC" / "TCC.db"
    regular_tcc_database(database)
    return database


def simulator_sqlite(database, statement):
    before = regular_tcc_database(database)
    result = run(["/usr/bin/sqlite3", "-readonly", "-separator", "\x1f",
                  database, statement], check=False, timeout=30)
    if result.returncode != 0 or result.stderr.strip():
        raise RuntimeError("Could not inspect the Simulator CAMERA TCC row before effects")
    if len(result.stdout.encode()) > 256 * 1024:
        raise RuntimeError("Simulator TCC inspection exceeded its bound")
    if regular_tcc_database(database) != before:
        raise RuntimeError("Simulator TCC database changed during inspection")
    return result.stdout


def camera_tcc_snapshot(simulator):
    database = simulator_tcc_database(simulator)
    schema_sql = simulator_sqlite(
        database, "SELECT sql FROM sqlite_master WHERE type='table' AND name='access';")
    table_info = simulator_sqlite(database, "PRAGMA table_info(access);")
    if not schema_sql.strip() or not table_info.strip():
        raise RuntimeError("Simulator TCC access schema is unavailable")
    columns = []
    for line in table_info.splitlines():
        parts = line.split("\x1f")
        if len(parts) < 2 or not parts[1].replace("_", "").isalnum():
            raise RuntimeError("Unexpected Simulator TCC access schema")
        columns.append(parts[1])
    quoted = ",".join(f"quote(\"{column}\")" for column in columns)
    predicate = "service='kTCCServiceCamera' AND client='" + PACKAGE + "'"
    rows = simulator_sqlite(database, f"SELECT {quoted} FROM access WHERE {predicate};")
    if len([line for line in rows.splitlines() if line]) > 1:
        raise RuntimeError("Unexpected duplicate CAMERA TCC rows for the isolated bundle")
    return {"schemaSql": schema_sql, "tableInfo": table_info, "columns": columns, "rows": rows}


def tree_identity(root):
    root = Path(root)
    records = []
    for path in sorted(root.rglob("*")):
        relative = str(path.relative_to(root))
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode): records.append((relative, "link", os.readlink(path)))
        elif stat.S_ISREG(info.st_mode): records.append((relative, "file", info.st_mode & 0o7777,
                                                         info.st_size, sha256(path.read_bytes())))
        elif stat.S_ISDIR(info.st_mode): records.append((relative, "dir", info.st_mode & 0o7777))
        else: raise RuntimeError(f"Unsupported preserved entry: {relative}")
    return sha256(json.dumps(records, separators=(",", ":")).encode())


def snapshot_install(simulator, temporary):
    app, data = app_container(simulator, "app"), app_container(simulator, "data")
    camera = camera_tcc_snapshot(simulator)
    # simctl privacy can create/delete an owned row but cannot restore every
    # schema-dependent column, timestamp and flag byte-for-byte. Refuse before
    # any test/install/privacy effect when such a row already exists.
    if camera["rows"]:
        raise RuntimeError("Preexisting CAMERA TCC row is not exactly restorable; refusing effects")
    state = {"installed": app is not None, "camera": camera}
    if app:
        shutil.copytree(app, temporary / "app", symlinks=True)
        shutil.copytree(data, temporary / "data", symlinks=True)
        state["appIdentity"] = tree_identity(temporary / "app")
        state["dataIdentity"] = tree_identity(temporary / "data")
    return state


def restore_install(simulator, temporary, state):
    run(["xcrun", "simctl", "terminate", simulator, PACKAGE], check=False, timeout=30)
    run(["xcrun", "simctl", "uninstall", simulator, PACKAGE], check=False, timeout=30)
    if state["installed"]:
        run(["xcrun", "simctl", "install", simulator, temporary / "app"])
        destination = app_container(simulator, "data")
        if destination is None: raise RuntimeError("Could not restore prior app data container")
        for child in destination.iterdir():
            if child.is_dir() and not child.is_symlink(): shutil.rmtree(child)
            else: child.unlink()
        for child in (temporary / "data").iterdir():
            target = destination / child.name
            if child.is_dir() and not child.is_symlink(): shutil.copytree(child, target, symlinks=True)
            else: shutil.copy2(child, target, follow_symlinks=False)
        restored_app = app_container(simulator, "app")
        if (restored_app is None or tree_identity(restored_app) != state["appIdentity"]
                or tree_identity(destination) != state["dataIdentity"]):
            raise RuntimeError("Prior isolated app/data bytes were not restored exactly")
    elif app_container(simulator, "app") is not None:
        raise RuntimeError("Prior absent installation was not restored")
    result = run(["xcrun", "simctl", "privacy", simulator, "reset", "camera", PACKAGE],
                 check=False, timeout=30)
    if result.returncode:
        raise RuntimeError("Could not reset the isolated CAMERA TCC row during restoration")
    if camera_tcc_snapshot(simulator) != state["camera"]:
        raise RuntimeError("Prior complete CAMERA TCC row/schema was not restored exactly")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--source-revision", required=True)
    parser.add_argument("--source-tree", required=True)
    parser.add_argument("--resource-manifest", required=True)
    parser.add_argument("--resource-key", required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--fixture-root", default=os.environ.get("VAULT_IOS_INTAKE_FAULT_FIXTURE_ROOT"))
    parser.add_argument("--case", dest="case_name", choices=["consumed_lease_replay"])
    args = parser.parse_args()
    selected_cases, selector_plan = execution_scope(args.case_name)
    verify_source(args.source_revision, args.source_tree)
    verify_producer_linkage()
    output = claim_output(args.output)  # Must precede every build/Simulator effect.
    resource_manifest_argument = Path(args.resource_manifest)
    resource_manifest_sha256 = None
    try:
        # Enforce the caller-path type before canonicalization. Resolving first
        # would follow a caller-supplied symlink and hide it from lstat.
        caller_manifest = regular_bytes(resource_manifest_argument, 64 * 1024)
        resource_manifest = resource_manifest_argument.resolve(strict=True)
        if regular_bytes(resource_manifest, 64 * 1024) != caller_manifest:
            raise RuntimeError("Simulator resource manifest changed during canonicalization")
        resource_manifest_sha256 = sha256(caller_manifest)
        verified_sha256, resource_record = validate_owned_simulator(
            resource_manifest, args.resource_key, args.resource_owner, args.simulator)
        if verified_sha256 != resource_manifest_sha256:
            raise RuntimeError("Simulator resource manifest changed during preflight")
    except Exception as error:
        write_failure(output, error, None, False, resource_manifest_sha256)
        raise
    if not args.fixture_root: raise RuntimeError("Pass the existing frozen-v2 fixture root explicitly")
    fixture_root = Path(args.fixture_root).resolve()
    manifest = regular_bytes(fixture_root / "manifest.json")
    manifest_object = json.loads(manifest)
    if manifest_object.get("schema") != "vizor.app-fault-fixtures.v2" or manifest_object.get("synthetic") is not True:
        raise RuntimeError("Fixture root is not the existing frozen-v2 public package")
    frames = regular_bytes(fixture_root / "signer/valid-current-request/frames.json")
    payload = regular_bytes(fixture_root / "signer/valid-current-request/payload.cbor")
    if (sha256(manifest) != FROZEN_MANIFEST_SHA256 or sha256(frames) != VALID_FRAMES_SHA256
            or sha256(payload) != VALID_PAYLOAD_SHA256):
        raise RuntimeError("Frozen valid-current-request bytes changed")
    run_id = hashlib.sha256(f"{args.source_revision}:{time.monotonic_ns()}".encode()).hexdigest()
    nonce = os.urandom(32).hex()
    build = output / "build"
    if build.exists() or build.is_symlink():
        raise RuntimeError("Signing-fault build output must be fresh")
    base = build_command(args.simulator, build, fixture_root)
    with tempfile.TemporaryDirectory(prefix="vault-ios-signing-preserve-") as temp_name:
        temp = Path(temp_name)
        state = None
        execution_error = None
        restoration_error = None
        partial_evidence_error = None
        selector_execution_started = False
        post_resource_sha256 = None
        report = None
        try:
            state = snapshot_install(args.simulator, temp)
            build_command_line = [*base, "build-for-testing"]
            build_result = run(build_command_line, check=False)
            (output / "build.log").write_text(build_result.stdout + build_result.stderr)
            if build_result.returncode:
                raise RuntimeError(
                    f"Command failed ({build_result.returncode}): "
                    f"{Path(str(build_command_line[0])).name}\n{build_result.stderr[-2000:]}")
            products = build / "Build" / "Products"
            originals = list(products.glob("RunnerAppE2E_*.xctestrun"))
            if len(originals) != 1:
                raise RuntimeError("Expected exactly one fresh built iOS test manifest")
            original_test_run = originals[0]
            original_test_run_sha256 = sha256(
                regular_bytes(original_test_run, 8 * 1024 * 1024))
            environment = os.environ.copy()
            environment.pop("VAULT_IOS_SIGNING_FAULT_RUN_ID", None)
            environment.pop("VAULT_IOS_SIGNING_FAULT_NONCE", None)
            # subprocess calls inherit through an explicit wrapper to avoid mutating the parent.
            run(["xcrun", "simctl", "privacy", args.simulator, "reset", "camera", PACKAGE])
            effective_test_runs = {}
            for selector, name, timeout in selector_plan:
                effective_test_run = original_test_run.with_name(
                    original_test_run.stem + f"-signing-fault-{name}.xctestrun")
                original_hash, effective_hash = inject_test_manifest(
                    original_test_run, effective_test_run, selector, run_id, nonce)
                if original_hash != original_test_run_sha256:
                    raise RuntimeError("Original iOS test manifest changed before selector execution")
                effective_test_runs[name] = {
                    "name": effective_test_run.name, "sha256": effective_hash,
                    "selector": selector,
                }
                command = test_command(
                    effective_test_run, args.simulator, selector, output / f"{name}.xcresult")
                selector_execution_started = True
                result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True,
                                        timeout=timeout, env=environment)
                (output / f"{name}.log").write_text(result.stdout + result.stderr)
                if result.returncode: raise RuntimeError(f"Focused selector failed: {selector}")
                if (sha256(regular_bytes(original_test_run, 8 * 1024 * 1024))
                        != original_test_run_sha256
                        or sha256(regular_bytes(effective_test_run, 8 * 1024 * 1024))
                        != effective_hash):
                    raise RuntimeError("iOS test manifest changed during selector execution")
                verify_xcresult(output / f"{name}.xcresult", selector)
                if selector == CAMERA_SELECTOR:
                    reset = run(["xcrun", "simctl", "privacy", args.simulator,
                                 "reset", "camera", PACKAGE], check=False)
                    if reset.returncode or camera_tcc_snapshot(args.simulator) != state["camera"]:
                        raise RuntimeError("Camera selector TCC state did not return to its exact baseline")
            data = app_container(args.simulator, "data")
            if data is None: raise RuntimeError("Missing signing-fault app data container")
            cases = []
            for case in selected_cases:
                source = data / "Documents" / f"vault-ios-signing-fault-{case}.json"
                document = json.loads(regular_bytes(source))
                cases.append(verify_case_evidence(document, case, run_id))
                shutil.copy2(source, output / f"{case}.json")
            if [item["id"] for item in cases] != list(selected_cases):
                raise RuntimeError("Verified case count or scope changed")
            report = {"schema": "vault.ios-signing-fault-e2e.report.v1", "sourceRevision": args.source_revision,
                      "sourceTree": args.source_tree, "fixtureManifestSha256": sha256(manifest),
                      "resourceManifestSha256": resource_manifest_sha256,
                      "resourceKey": args.resource_key, "resource": resource_record,
                      "originalTestRunManifest": {
                          "name": original_test_run.name, "sha256": original_test_run_sha256},
                      "effectiveTestRunManifests": effective_test_runs,
                      "simulator": args.simulator,
                      "scope": {"requestedCase": args.case_name, "caseCount": len(selected_cases),
                                "cases": list(selected_cases), "selectorCount": len(selector_plan)},
                      "selectors": [selector for selector, _, _ in selector_plan],
                      "syntheticCustodyOnly": True, "osInvalidationCoverage": "unavailable", "cases": cases}
        except Exception as error:
            execution_error = error
            if selector_execution_started:
                try:
                    capture_partial_case_evidence(args.simulator, output, selected_cases)
                except Exception as partial_error:
                    partial_evidence_error = partial_error
        if state is not None:
            try:
                restore_install(args.simulator, temp, state)
            except Exception as error:
                restoration_error = error
        try:
            if sha256(regular_bytes(resource_manifest_argument, 64 * 1024)) != resource_manifest_sha256:
                raise RuntimeError("Caller resource manifest changed during verification")
            post_resource_sha256, post_resource_record = validate_owned_simulator(
                resource_manifest, args.resource_key, args.resource_owner, args.simulator)
            if (post_resource_sha256 != resource_manifest_sha256
                    or post_resource_record != resource_record):
                raise RuntimeError("Owned Simulator resource manifest changed during verification")
        except Exception as error:
            if execution_error is None: execution_error = error
            else: execution_error = RuntimeError(f"{execution_error}; post-resource-check: {error}")
        if execution_error is not None or restoration_error is not None:
            failure = write_failure(
                output, execution_error, restoration_error, state is not None,
                resource_manifest_sha256, post_resource_sha256, partial_evidence_error)
            detail = "; ".join(value for value in
                (failure["executionFailure"], failure["restorationFailure"]) if value is not None)
            raise RuntimeError(detail) from (restoration_error or execution_error)
        if report is None or post_resource_sha256 is None:
            raise RuntimeError("Verified report state was not retained")
        report["resourceManifestPostRestoreSha256"] = post_resource_sha256
        (output / "report.json.tmp").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    verify_source(args.source_revision, args.source_tree)
    if (sha256(regular_bytes(fixture_root / "manifest.json")) != FROZEN_MANIFEST_SHA256
            or sha256(regular_bytes(fixture_root / "signer/valid-current-request/frames.json")) != VALID_FRAMES_SHA256
            or sha256(regular_bytes(fixture_root / "signer/valid-current-request/payload.cbor")) != VALID_PAYLOAD_SHA256):
        raise RuntimeError("Frozen input changed during verification")
    os.replace(output / "report.json.tmp", output / "report.json")
    print(output / "report.json")


if __name__ == "__main__":
    main()
