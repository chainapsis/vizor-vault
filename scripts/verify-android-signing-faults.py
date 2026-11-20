#!/usr/bin/env python3
"""Run and verify the excluded Android signing-fault adapter lane."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tarfile
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
verify_runtime_network_entry = runpy.run_path(str(ROOT / "scripts/read-fixture-network.py"))["verify_runtime_network_entry"]
TEST_PACKAGE = PACKAGE + ".test"
INSTRUMENTATION = TEST_PACKAGE + "/com.keplr.vizor.vault.RecoveryInstrumentation"
OWNED_SERIAL = "emulator-5582"
OWNED_AVD = "vizor_offline_basic_01a12dcd_20261017"
FIXTURE_NETWORK = "testnet"
CAMERA_PERMISSION = "android.permission.CAMERA"
RESTORABLE_CAMERA_FLAGS = ("user-set", "user-fixed")
SYSTEM_DERIVED_CAMERA_FLAGS = (
    "user-sensitive-when-granted", "user-sensitive-when-denied",
)
CASE_ORDER = [
    "camera_permission_denied",
    "review_auth_denied",
    "sign_auth_denied",
    "background_held_sign_completion",
    "expired_held_sign_completion",
    "custody_missing_at_sign",
    "custody_corrupt_at_sign",
    "response_render_rejected",
    "consumed_lease_replay",
]
COUNTERS = (
    "reviewKeyLoadAttempts", "signKeyLoadAttempts",
    "reviewSeedReadsSucceeded", "signSeedReadsSucceeded",
    "reviewNativeCalls", "reviewNativeSuccesses",
    "signNativeCalls", "signNativeSuccesses",
    "finishResponsesHeld", "finishResponsesReleased",
    "finishResponsesDiscardedLate", "renderFaultsInjected",
    "oldCompletionDispatched",
)
EXPECTED_COUNTERS = {
    "camera_permission_denied": (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    "review_auth_denied": (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    "sign_auth_denied": (1, 1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0),
    "background_held_sign_completion": (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1),
    "expired_held_sign_completion": (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0),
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
    "camera_permission_denied": [
        "Camera permission is required. Allow it in settings and retry.",
    ],
    "review_auth_denied": [
        "Authentication was cancelled. Start a new scan when you are ready.",
    ],
    "sign_auth_denied": [
        "Review send", "Signing stopped. Scan a new request when you are ready.",
    ],
    "background_held_sign_completion": ["Review send"],
    "expired_held_sign_completion": [
        "Review send", "Request expired. Scan it again to start a new review.",
    ],
    "custody_missing_at_sign": [
        "Review send",
        "Protected storage is missing",
    ],
    "custody_corrupt_at_sign": [
        "Review send",
        "Your wallet data didn't pass its check",
    ],
    "response_render_rejected": [
        "Review send", "Signed response unavailable. Check Vizor before signing again.",
    ],
    "consumed_lease_replay": ["Review send", "Show to Vizor"],
}
EXPECTED_AUTHENTICATION_EVENTS = {
    "camera_permission_denied": [],
    "review_auth_denied": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "deny"},
    ],
    "sign_auth_denied": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "deny"},
    ],
    "background_held_sign_completion": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ],
    "expired_held_sign_completion": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ],
    "custody_missing_at_sign": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
    ],
    "custody_corrupt_at_sign": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ],
    "response_render_rejected": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ],
    "consumed_lease_replay": [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ],
}
REQUIRED_EVENT_SUBSEQUENCES = {
    "camera_permission_denied": ["cameraPermissionDenied"],
    "review_auth_denied": [
        "reviewStage", "reviewKeyLoadAttempt", "reviewAuthenticationDenied",
    ],
    "sign_auth_denied": [
        "reviewStage", "reviewKeyLoadAttempt", "reviewNativeSuccess", "signStage",
        "signKeyLoadAttempt", "signAuthenticationDenied",
    ],
    "background_held_sign_completion": [
        "reviewNativeSuccess", "signStage", "signKeyLoadAttempt", "signSeedReadSucceeded",
        "signNativeSuccess", "finishResponseHeld", "backgroundActivityStopped", "backgroundRetirementObserved",
        "finishResponseReleased", "finishResponseDiscardedLate",
        "oldSigningCompletionDispatched", "oldCompletionIgnoredByReplacement",
    ],
    "expired_held_sign_completion": [
        "reviewNativeSuccess", "signStage", "signKeyLoadAttempt", "signSeedReadSucceeded",
        "signNativeSuccess", "finishResponseHeld", "finishResponseReleased",
        "finishResponseDiscardedLate", "expiredResponseRejected",
    ],
    "custody_missing_at_sign": [
        "reviewNativeSuccess", "signStage", "custodyKeyMarkerDeleted", "missingCustodyRejected",
    ],
    "custody_corrupt_at_sign": [
        "reviewNativeSuccess", "signStage", "custodyCiphertextCorrupted",
        "signKeyLoadAttempt", "corruptCustodyRejected",
    ],
    "response_render_rejected": [
        "reviewNativeSuccess", "signStage", "signKeyLoadAttempt", "signSeedReadSucceeded",
        "signNativeSuccess", "responseConversionFaultInjected", "responseConversionRejected",
    ],
    "consumed_lease_replay": [
        "reviewNativeSuccess", "signStage", "signKeyLoadAttempt", "signSeedReadSucceeded",
        "signNativeSuccess", "signNativeFailure", "consumedLeaseReplayed",
        "firstResponseDisplayedAndClosed",
    ],
}
CASE_FIELDS = {
    "id", "terminal", "actualEventSequence", "exactUiStrings", "permissionDialog",
    "ownerPhaseWhileHeld", "replacementAvailableWhileHeld",
    "oldCompletionAffectedReplacement", "configuredDeadlineMs",
    "releasedAfterDeadline", "reviewKeyLoadAttempts", "signKeyLoadAttempts",
    "reviewSeedReadsSucceeded", "signSeedReadsSucceeded", "reviewNativeCalls",
    "reviewNativeSuccesses", "signNativeCalls", "signNativeSuccesses",
    "finishResponsesHeld", "finishResponsesReleased",
    "finishResponsesDiscardedLate", "renderFaultsInjected",
    "oldCompletionDispatched", "replayStatus", "replayResponseBytes",
    "heldPhase", "heldNativeRemainingMs", "heldElapsedMs",
    "requestOwnersAfter", "cameraOwnersAfter", "nativeVaultBusyAfter",
    "ownerPhase", "responseRetained", "frameRetained", "cleanupFault",
    "authenticationEvents",
}
FORBIDDEN_KEYS = {
    "payload", "payloadHex", "request", "requestBytes", "response",
    "responseBytes", "frames", "qr", "seed", "mnemonic", "protectedPayload",
}
ALLOWED_CHANGES = {
    "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EMainActivity.kt",
    "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt",
    "scripts/verify-android-signing-faults.py",
    "scripts/test-verify-android-signing-faults.py",
}
EVIDENCE_FIELDS = {
    "schema", "syntheticCustodyOnly", "fixtureSchema", "head", "apkSha256",
    "device", "signerNetwork", "fixtureManifestSha256",
    "runStartedMonotonicMs", "runFinishedMonotonicMs", "cases",
}


def run(command, *, timeout=60, cwd=ROOT):
    result = subprocess.run(
        [str(item) for item in command], cwd=cwd, capture_output=True,
        text=True, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(
            f"Command failed: {Path(str(command[0])).name} (exit {result.returncode})"
        )
    return result.stdout


def run_optional(command, *, timeout=60, cwd=ROOT):
    return subprocess.run(
        [str(item) for item in command], cwd=cwd, capture_output=True,
        text=True, timeout=timeout,
    )


def _reject_sensitive_fields(value):
    if isinstance(value, dict):
        if set(value) & FORBIDDEN_KEYS:
            raise RuntimeError("Signing-fault evidence contains protected or transport data")
        for nested in value.values():
            _reject_sensitive_fields(nested)
    elif isinstance(value, list):
        for nested in value:
            _reject_sensitive_fields(nested)
    elif isinstance(value, str) and ("ur:bytes/" in value.lower() or len(value) > 512):
        raise RuntimeError("Signing-fault evidence contains an oversized or QR transport string")


def verify_case(case):
    if not isinstance(case, dict) or set(case) != CASE_FIELDS:
        raise RuntimeError("Unexpected Android signing-fault case shape")
    _reject_sensitive_fields(case)
    case_id = case.get("id")
    if case_id not in EXPECTED_COUNTERS or case.get("terminal") != TERMINALS[case_id]:
        raise RuntimeError("Unknown signing-fault case or terminal")
    if tuple(case.get(field) for field in COUNTERS) != EXPECTED_COUNTERS[case_id] or any(
        type(case.get(field)) is not int for field in COUNTERS
    ):
        raise RuntimeError(f"Unexpected boundary counters for {case_id}")
    if not isinstance(case["actualEventSequence"], list) or not all(
        isinstance(item, str) and 1 <= len(item) <= 80 for item in case["actualEventSequence"]
    ):
        raise RuntimeError(f"Invalid event sequence for {case_id}")
    cursor = 0
    for required in REQUIRED_EVENT_SUBSEQUENCES[case_id]:
        try:
            cursor = case["actualEventSequence"].index(required, cursor) + 1
        except ValueError as error:
            raise RuntimeError(f"Missing ordered boundary event {required} in {case_id}") from error
    if case["exactUiStrings"] != EXPECTED_UI[case_id]:
        raise RuntimeError(f"Missing exact UI observations for {case_id}")
    if case["authenticationEvents"] != EXPECTED_AUTHENTICATION_EVENTS[case_id]:
        raise RuntimeError(f"Unexpected authentication event sequence for {case_id}")
    for field in ("requestOwnersAfter", "cameraOwnersAfter"):
        if type(case[field]) is not int or case[field] != 0:
            raise RuntimeError(f"Owner leak in {case_id}")
    for field in ("nativeVaultBusyAfter", "responseRetained", "frameRetained", "cleanupFault"):
        if case[field] is not False:
            raise RuntimeError(f"Retained or faulted state in {case_id}")
    if case["ownerPhase"] != "none":
        raise RuntimeError(f"Unexpected final owner phase in {case_id}")

    if case_id == "camera_permission_denied":
        permission = case["permissionDialog"]
        if not isinstance(permission, dict) or set(permission) != {"package", "resource", "text"} or \
                "permissioncontroller" not in permission["package"] or \
                permission["text"] not in {"Don’t allow", "Don't allow", "Deny"}:
            raise RuntimeError("Camera denial lacks real OS permission-controller evidence")
    elif case["permissionDialog"] is not None:
        raise RuntimeError(f"Unexpected permission evidence in {case_id}")

    if case_id in {"background_held_sign_completion", "expired_held_sign_completion"}:
        if case["heldPhase"] != 8 or type(case["heldNativeRemainingMs"]) is not int or \
                not 1 <= case["heldNativeRemainingMs"] <= 120_000 or \
                type(case["heldElapsedMs"]) is not int or case["heldElapsedMs"] <= 0:
            raise RuntimeError(f"Invalid held-response timing in {case_id}")
    else:
        for field in ("heldPhase", "heldNativeRemainingMs", "heldElapsedMs"):
            if case[field] is not None:
                raise RuntimeError(f"Unexpected held-response value in {case_id}")

    if case_id == "background_held_sign_completion":
        if case["ownerPhaseWhileHeld"] != "RETIRING" or \
                case["replacementAvailableWhileHeld"] is not False or \
                case["oldCompletionAffectedReplacement"] is not False:
            raise RuntimeError("Background hold did not prove drain and stale isolation")
    elif any(case[field] is not None for field in (
        "ownerPhaseWhileHeld", "replacementAvailableWhileHeld", "oldCompletionAffectedReplacement",
    )):
        raise RuntimeError(f"Unexpected background observation in {case_id}")

    if case_id == "expired_held_sign_completion":
        if case["configuredDeadlineMs"] != 120_000 or case["releasedAfterDeadline"] is not True or \
                case["heldElapsedMs"] < 120_000:
            raise RuntimeError("Expiry case did not wait for the real 120-second deadline")
    elif case["configuredDeadlineMs"] is not None or case["releasedAfterDeadline"] is not None:
        raise RuntimeError(f"Unexpected expiry claim in {case_id}")

    if case_id == "consumed_lease_replay":
        if case["replayStatus"] != 6 or case["replayResponseBytes"] != 0:
            raise RuntimeError("Consumed lease replay was not exact InvalidLease status 6")
    elif case["replayStatus"] is not None or case["replayResponseBytes"] is not None:
        raise RuntimeError(f"Unexpected replay result in {case_id}")
    return case


def verify_evidence(value):
    if not isinstance(value, dict) or set(value) != EVIDENCE_FIELDS or \
            value.get("schema") != "vault.android-signing-faults.v1" or \
            value.get("syntheticCustodyOnly") is not True or \
            value.get("fixtureSchema") != "vizor.app-fault-fixtures.v2":
        raise RuntimeError("Unexpected Android signing-fault evidence contract")
    if not isinstance(value["head"], str) or re.fullmatch(r"[0-9a-f]{40}", value["head"]) is None:
        raise RuntimeError("Signing-fault evidence has no exact Git head")
    if not isinstance(value["apkSha256"], dict) or set(value["apkSha256"]) != {"app", "test"} or \
            any(not isinstance(item, str) or re.fullmatch(r"[0-9a-f]{64}", item) is None
                for item in value["apkSha256"].values()):
        raise RuntimeError("Signing-fault evidence has invalid APK hashes")
    device = value["device"]
    if not isinstance(device, dict) or set(device) != {"serial", "avd", "model", "api"} or \
            device["serial"] != OWNED_SERIAL or device["avd"] != OWNED_AVD or \
            not isinstance(device["model"], str) or not device["model"] or \
            type(device["api"]) is not int or device["api"] < 21:
        raise RuntimeError("Signing-fault evidence has an unowned or invalid device")
    if value["signerNetwork"] != FIXTURE_NETWORK or \
            not isinstance(value["fixtureManifestSha256"], str) or \
            re.fullmatch(r"[0-9a-f]{64}", value["fixtureManifestSha256"]) is None:
        raise RuntimeError("Signing-fault evidence has invalid build or fixture identity")
    started = value["runStartedMonotonicMs"]
    finished = value["runFinishedMonotonicMs"]
    if type(started) is not int or type(finished) is not int or started < 0 or finished < started:
        raise RuntimeError("Signing-fault evidence has invalid monotonic timing")
    cases = value["cases"]
    if not isinstance(cases, list) or [case.get("id") for case in cases if isinstance(case, dict)] != CASE_ORDER:
        raise RuntimeError("Signing-fault cases are missing, duplicated, unknown, or reordered")
    for case in cases:
        verify_case(case)
    _reject_sensitive_fields(value)
    return value


def source_identity():
    paths = run([
        "git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--",
        "app/android", "app/lib", "app/assets", "crates", "fixtures/native-vault",
        "fixtures/native-vault-producer", "fixtures/native-vault-producer-proofs",
        ".fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml",
        "app/pubspec.yaml", "app/pubspec.lock",
        "scripts/verify-android-signing-faults.py",
        "scripts/test-verify-android-signing-faults.py",
        "scripts/verify-android-app-faults.py", "scripts/read-fixture-network.py", "scripts/build-mobile-native.sh",
        "scripts/inspect-android-artifact.py",
    ])
    return {
        name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
        for name in sorted(set(paths.split("\0")) - {""})
    }


def verify_sources(source, head):
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]).strip() != head:
        raise RuntimeError("Source identity changed during the Android signing-fault run")


def verify_change_scope():
    status = run(["git", "status", "--porcelain=v1", "-z"])
    entries = [entry for entry in status.split("\0") if entry]
    changed = set()
    for entry in entries:
        path = entry[3:]
        if " -> " in path:
            path = path.split(" -> ", 1)[1]
        changed.add(path)
    outside = changed - ALLOWED_CHANGES
    if outside:
        raise RuntimeError(f"Signing-fault worktree has out-of-scope changes: {sorted(outside)}")


def parse_instrumentation(raw, key, maximum=65536):
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        raise RuntimeError(f"Android instrumentation failed for {key}")
    matches = re.findall(
        rf"^INSTRUMENTATION_RESULT: {re.escape(key)}=([^\r\n]{{1,{maximum}}})$",
        raw,
        re.MULTILINE,
    )
    if len(matches) != 1:
        raise RuntimeError(f"Missing or ambiguous instrumentation result {key}")
    return json.loads(matches[0])


def run_instrumentation(target, lane, raw_path, *, timeout):
    command = target + [
        "shell", "am", "instrument", "-r", "-w", "-e", "lane", lane,
        "-e", "fixtureNetwork", FIXTURE_NETWORK,
        INSTRUMENTATION,
    ]
    try:
        result = subprocess.run(
            [str(item) for item in command], cwd=ROOT, capture_output=True,
            text=True, timeout=timeout,
        )
    except subprocess.TimeoutExpired as error:
        def text(value):
            return value.decode(errors="replace") if isinstance(value, bytes) else value or ""
        raw_path.write_text(
            "STDOUT\n" + text(error.stdout) + "\nSTDERR\n" + text(error.stderr),
        )
        raise
    raw_path.write_text("STDOUT\n" + result.stdout + "\nSTDERR\n" + result.stderr)
    if result.returncode:
        raise RuntimeError(f"Android instrumentation {lane} exited {result.returncode}")
    return result.stdout


def _capture_app_data(target, destination):
    with destination.open("wb") as archive:
        result = subprocess.run(
            [str(item) for item in target + [
                "exec-out", "run-as", PACKAGE, "tar", "-cf", "-", ".",
            ]],
            cwd=ROOT,
            stdout=archive,
            stderr=subprocess.PIPE,
            timeout=60,
        )
    if result.returncode:
        raise RuntimeError("Could not preserve the complete pre-existing E2E app data")


def _archive_manifest(archive):
    manifest = {}
    with tarfile.open(archive, "r:*") as value:
        for member in value:
            name = member.name.removeprefix("./").rstrip("/") or "."
            path = Path(name)
            if path.is_absolute() or ".." in path.parts or name in manifest:
                raise RuntimeError("Pre-existing E2E app data archive has an unsafe path")
            if member.isdir():
                manifest[name] = {"type": "directory", "mode": member.mode & 0o777}
            elif member.isfile():
                source = value.extractfile(member)
                if source is None:
                    raise RuntimeError("Could not read pre-existing E2E app data archive")
                payload = source.read()
                manifest[name] = {
                    "type": "file",
                    "mode": member.mode & 0o777,
                    "size": len(payload),
                    "sha256": hashlib.sha256(payload).hexdigest(),
                }
            else:
                raise RuntimeError("Pre-existing E2E app data contains an unsupported entry")
    return manifest


def _manifest_sha256(manifest):
    return hashlib.sha256(json.dumps(
        manifest, sort_keys=True, separators=(",", ":"),
    ).encode()).hexdigest()


def _parse_camera_permission_state(raw):
    lines = raw.splitlines()
    package_headers = []
    for index, line in enumerate(lines):
        match = re.fullmatch(r"(\s*)Package \[([^]]+)] \([^)]+\):\s*", line)
        if match is not None:
            package_headers.append((index, len(match.group(1)), match.group(2)))
    if len(package_headers) != 1 or package_headers[0][2] != PACKAGE:
        raise RuntimeError("Could not identify exactly one E2E package block")

    package_start, package_indent, _ = package_headers[0]
    package_end = len(lines)
    for index in range(package_start + 1, len(lines)):
        line = lines[index]
        if line.strip() and len(line) - len(line.lstrip()) <= package_indent:
            package_end = index
            break
    package_lines = lines[package_start + 1:package_end]

    user_headers = []
    for index, line in enumerate(package_lines):
        match = re.fullmatch(r"(\s*)User (\d+):(?:\s+.*)?", line)
        if match is not None:
            user_headers.append((index, len(match.group(1)), int(match.group(2))))
    if len(user_headers) != 1 or user_headers[0][2] != 0:
        raise RuntimeError("Could not identify exactly one User 0 package state")

    user_start, user_indent, _ = user_headers[0]
    user_end = len(package_lines)
    for index in range(user_start + 1, len(package_lines)):
        line = package_lines[index]
        if line.strip() and len(line) - len(line.lstrip()) <= user_indent:
            user_end = index
            break
    user_lines = package_lines[user_start + 1:user_end]

    runtime_headers = [
        (index, len(line) - len(line.lstrip()))
        for index, line in enumerate(user_lines)
        if re.fullmatch(r"\s*runtime permissions:\s*", line)
    ]
    if len(runtime_headers) != 1:
        raise RuntimeError("Could not identify exactly one runtime permission block")
    runtime_start, runtime_indent = runtime_headers[0]
    runtime_end = len(user_lines)
    for index in range(runtime_start + 1, len(user_lines)):
        line = user_lines[index]
        if line.strip() and len(line) - len(line.lstrip()) <= runtime_indent:
            runtime_end = index
            break

    camera_lines = [
        (index, line) for index, line in enumerate(user_lines)
        if f"{CAMERA_PERMISSION}:" in line
    ]
    if len(camera_lines) != 1:
        raise RuntimeError("Could not identify exactly one CAMERA permission row")
    camera_index, camera_line = camera_lines[0]
    if not runtime_start < camera_index < runtime_end:
        raise RuntimeError("CAMERA permission row is outside runtime permissions")
    match = re.fullmatch(
        rf"\s*{re.escape(CAMERA_PERMISSION)}:\s*"
        r"granted=(true|false),\s*flags=\[\s*(.*?)\s*]\s*",
        camera_line,
    )
    if match is None:
        raise RuntimeError("Could not parse CAMERA permission row")

    tokens = []
    if match.group(2):
        tokens = [
            item.strip().lower().replace("_", "-")
            for item in match.group(2).split("|")
        ]
    if any(not token for token in tokens) or len(tokens) != len(set(tokens)):
        raise RuntimeError("Pre-existing CAMERA permission has malformed flags")
    known_flags = set(RESTORABLE_CAMERA_FLAGS + SYSTEM_DERIVED_CAMERA_FLAGS)
    unsupported = set(tokens) - known_flags
    if unsupported:
        raise RuntimeError(
            f"Pre-existing CAMERA permission has unsupported flags: {sorted(unsupported)}"
        )
    return {
        "granted": match.group(1) == "true",
        "restorableFlags": {
            flag: flag in tokens for flag in RESTORABLE_CAMERA_FLAGS
        },
        "systemDerivedFlags": {
            flag: flag in tokens for flag in SYSTEM_DERIVED_CAMERA_FLAGS
        },
    }


def _camera_permission_state(target):
    result = run_optional(target + ["shell", "dumpsys", "package", PACKAGE])
    if result.returncode:
        raise RuntimeError("Could not read pre-existing CAMERA permission state")
    return _parse_camera_permission_state(result.stdout)


def preserve_existing(target, output):
    preserved = {"packages": [], "appData": None, "cameraPermission": None}
    directory = output / "preexisting"
    directory.mkdir()
    for package in (PACKAGE, TEST_PACKAGE):
        result = run_optional(target + ["shell", "pm", "path", package])
        paths = [line.removeprefix("package:") for line in result.stdout.splitlines()
                 if line.startswith("package:")]
        if result.returncode == 0 and paths:
            if len(paths) != 1:
                raise RuntimeError("Pre-existing test package has split APKs")
            local = directory / ("app.apk" if package == PACKAGE else "test.apk")
            run(target + ["pull", paths[0], local])
            preserved["packages"].append({
                "package": package,
                "path": str(local.relative_to(ROOT)),
                "sha256": hashlib.sha256(local.read_bytes()).hexdigest(),
            })
    if any(item["package"] == PACKAGE for item in preserved["packages"]):
        archive = directory / "complete-e2e-app-data.tar"
        _capture_app_data(target, archive)
        manifest = _archive_manifest(archive)
        preserved["appData"] = {
            "path": str(archive.relative_to(ROOT)),
            "archiveSha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
            "manifestSha256": _manifest_sha256(manifest),
            "entryCount": len(manifest),
        }
        preserved["cameraPermission"] = _camera_permission_state(target)
    return preserved


def restore_existing(target, preserved):
    by_package = {
        item["package"]: ROOT / item["path"] for item in preserved["packages"]
    }
    for package in (TEST_PACKAGE, PACKAGE):
        if package not in by_package:
            run_optional(target + ["uninstall", package])
    if PACKAGE in by_package:
        run(target + ["install", "-r", "-d", by_package[PACKAGE]], timeout=120)
        run(target + ["shell", "pm", "clear", PACKAGE])
        data = preserved.get("appData")
        if data is not None:
            archive = ROOT / data["path"]
            result = subprocess.run(
                [str(item) for item in target + [
                    "shell", "run-as", PACKAGE, "tar", "-xf", "-",
                ]],
                cwd=ROOT,
                input=archive.read_bytes(),
                capture_output=True,
                timeout=60,
            )
            if result.returncode:
                raise RuntimeError("Could not restore pre-existing public E2E test data")
        permission = preserved.get("cameraPermission")
        if permission is None:
            raise RuntimeError("Pre-existing E2E app has no CAMERA permission snapshot")
        action = "grant" if permission["granted"] else "revoke"
        run(target + ["shell", "pm", action, PACKAGE, CAMERA_PERMISSION])
        run(target + [
            "shell", "pm", "clear-permission-flags", PACKAGE,
            CAMERA_PERMISSION, *RESTORABLE_CAMERA_FLAGS,
        ])
        selected = [
            flag for flag in RESTORABLE_CAMERA_FLAGS
            if permission["restorableFlags"][flag]
        ]
        if selected:
            run(target + [
                "shell", "pm", "set-permission-flags", PACKAGE,
                CAMERA_PERMISSION, *selected,
            ])
    if TEST_PACKAGE in by_package:
        run(target + ["install", "-r", "-d", by_package[TEST_PACKAGE]], timeout=120)


def collect_package_state(target):
    state = []
    for package in (PACKAGE, TEST_PACKAGE):
        result = run_optional(target + ["shell", "pm", "path", package])
        paths = [line.removeprefix("package:") for line in result.stdout.splitlines()
                 if line.startswith("package:")]
        if result.returncode != 0 or not paths:
            state.append({"package": package, "installed": False})
            continue
        if len(paths) != 1:
            raise RuntimeError("Final package state contains split APKs")
        digest = run(target + ["shell", "sha256sum", paths[0]]).split()
        if not digest or re.fullmatch(r"[0-9a-f]{64}", digest[0]) is None:
            raise RuntimeError("Final package state has no APK hash")
        state.append({
            "package": package,
            "installed": True,
            "remotePath": paths[0],
            "sha256": digest[0],
        })
    return state


def verify_restored_state(target, preserved):
    packages = collect_package_state(target)
    expected = {item["package"]: item for item in preserved["packages"]}
    for actual in packages:
        prior = expected.get(actual["package"])
        if prior is None:
            if actual["installed"]:
                raise RuntimeError("A package absent before the run remains installed")
        elif not actual["installed"] or actual["sha256"] != prior["sha256"]:
            raise RuntimeError("A restored package does not match its pre-run APK")

    verification = {"packages": packages, "appDataManifestSha256": None,
                    "cameraPermission": None}
    data = preserved.get("appData")
    if data is not None:
        with tempfile.TemporaryDirectory(prefix="vault-restored-e2e-data-") as temporary:
            restored = Path(temporary) / "restored.tar"
            _capture_app_data(target, restored)
            restored_manifest = _archive_manifest(restored)
        expected_manifest = _archive_manifest(ROOT / data["path"])
        if restored_manifest != expected_manifest:
            raise RuntimeError("Restored E2E app data does not match its pre-run files")
        verification["appDataManifestSha256"] = _manifest_sha256(restored_manifest)
        if verification["appDataManifestSha256"] != data["manifestSha256"]:
            raise RuntimeError("Restored E2E app data manifest identity changed")
        verification["cameraPermission"] = _camera_permission_state(target)
        if verification["cameraPermission"] != preserved["cameraPermission"]:
            raise RuntimeError("Restored CAMERA permission state does not match its pre-run state")
    return verification


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--avd", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    if args.serial != OWNED_SERIAL or args.avd != OWNED_AVD:
        raise RuntimeError("This lane only accepts its explicitly owned BASIC emulator and AVD")

    artifacts = (ROOT / "artifacts").resolve()
    output = Path(args.output)
    if not output.is_absolute():
        output = ROOT / output
    if output.resolve(strict=False).parent != artifacts:
        raise RuntimeError("Output must be a fresh direct child of artifacts")
    try:
        output.mkdir()
    except FileExistsError as error:
        raise RuntimeError("Output directory already exists; refusing before device or build effects") from error

    inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
    sdk, _, aapt, _ = inspection["find_build_tools"]()
    adb = sdk / "platform-tools/adb"
    target = [adb, "-s", args.serial]
    avd = run(target + ["emu", "avd", "name"]).splitlines()
    if not avd or avd[0].strip() != args.avd or \
            run(target + ["shell", "getprop", "ro.kernel.qemu"]).strip() != "1":
        raise RuntimeError("Target is not the explicitly selected owned emulator")
    if run(target + ["shell", "settings", "get", "global", "airplane_mode_on"]).strip() != "1":
        raise RuntimeError("Owned BASIC emulator must already be in airplane mode")

    verify_change_scope()
    source = source_identity()
    head = run(["git", "rev-parse", "HEAD"]).strip()
    preserved = preserve_existing(target, output)
    run_started_ms = time.monotonic_ns() // 1_000_000
    run_finished_ms = None
    restore_error = None
    restored_state = None
    report_value = None
    try:
        app_fault = runpy.run_path(str(ROOT / "scripts/verify-android-app-faults.py"))
        with tempfile.TemporaryDirectory(prefix="vault-signing-fault-reference-") as temporary:
            reference = app_fault["generate_reference_fixtures"](Path(temporary) / "fixtures")
            with (output / "build.log").open("w") as log:
                subprocess.run(
                    [
                        "./gradlew", "-PvaultNativeE2e=true",
                        "assembleE2e", "assembleE2eAndroidTest",
                    ],
                    cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                    check=True, timeout=600,
                )
            if "Built runtime-network native session library for aarch64-linux-android." not in \
                    (output / "build.log").read_text(errors="replace"):
                raise RuntimeError("Build log does not prove the runtime-network native input")
            verify_sources(source, head)
            apks = [
                ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
                ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk",
            ]
            fixture_manifest_sha256 = app_fault["verify_apk_fixtures"](apks[0], reference)

        installed = []
        for apk, expected, filename in zip(
            apks, (PACKAGE, TEST_PACKAGE), ("installed-app.apk", "installed-test.apk"),
        ):
            badging = run([aapt, "dump", "badging", apk])
            if not re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE):
                raise RuntimeError("APK package is outside the isolated E2E lane")
            digest = hashlib.sha256(apk.read_bytes()).hexdigest()
            run(target + ["install", "-r", apk], timeout=120)
            remote_lines = run(target + ["shell", "pm", "path", expected]).splitlines()
            if len(remote_lines) != 1 or not remote_lines[0].startswith("package:/data/app/"):
                raise RuntimeError("Installed package does not have one bounded base APK")
            remote = remote_lines[0].removeprefix("package:")
            evidence_apk = output / filename
            run(target + ["pull", remote, evidence_apk])
            if hashlib.sha256(evidence_apk.read_bytes()).hexdigest() != digest:
                raise RuntimeError("Installed APK differs from the selected build")
            installed.append({
                "package": expected, "remotePath": remote,
                "path": str(evidence_apk.relative_to(ROOT)), "sha256": digest,
            })

        run(target + ["shell", "pm", "clear", PACKAGE])
        run_optional(target + ["shell", "pm", "revoke", PACKAGE, "android.permission.CAMERA"])
        run(target + [
            "shell", "pm", "clear-permission-flags", PACKAGE,
            "android.permission.CAMERA", "user-set", "user-fixed",
        ])
        permission_raw = run_instrumentation(
            target,
            "signing-fault-permission",
            output / "permission-instrumentation.txt",
            timeout=120,
        )
        permission_network = verify_runtime_network_entry(permission_raw, FIXTURE_NETWORK)
        permission_value = parse_instrumentation(
            permission_raw, "signingFaultPermissionEvidence", maximum=16384,
        )
        if not isinstance(permission_value, dict) or set(permission_value) != {
            "schema", "syntheticCustodyOnly", "case",
        } or permission_value.get("schema") != "vault.android-signing-fault-permission.v1" or \
                permission_value.get("syntheticCustodyOnly") is not True:
            raise RuntimeError("Unexpected signing-fault permission evidence")
        (output / "partial-evidence.json").write_text(json.dumps({
            "schema": "vault.android-signing-faults-partial.v1",
            "permission": permission_value,
            "batch": None,
        }, indent=2) + "\n")

        run(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])
        batch_raw = run_instrumentation(
            target,
            "signing-faults",
            output / "signing-instrumentation.txt",
            timeout=360,
        )
        batch_network = verify_runtime_network_entry(batch_raw, FIXTURE_NETWORK)
        batch_value = parse_instrumentation(batch_raw, "signingFaultEvidence")
        if not isinstance(batch_value, dict) or set(batch_value) != {
            "schema", "syntheticCustodyOnly", "fixtureSchema", "cases",
        } or batch_value.get("schema") != "vault.android-signing-faults-batch.v1" or \
                batch_value.get("syntheticCustodyOnly") is not True or \
                batch_value.get("fixtureSchema") != "vizor.app-fault-fixtures.v2":
            raise RuntimeError("Unexpected signing-fault batch evidence")
        (output / "partial-evidence.json").write_text(json.dumps({
            "schema": "vault.android-signing-faults-partial.v1",
            "permission": permission_value,
            "batch": batch_value,
        }, indent=2) + "\n")
        for item in installed:
            paths = run(target + ["shell", "pm", "path", item["package"]]).splitlines()
            digest = run(target + ["shell", "sha256sum", item["remotePath"]]).split()
            if paths != ["package:" + item["remotePath"]] or not digest or digest[0] != item["sha256"]:
                raise RuntimeError("Installed APK identity changed during the run")
        verify_sources(source, head)
        run_finished_ms = time.monotonic_ns() // 1_000_000
        device = {
            "serial": args.serial,
            "avd": args.avd,
            "model": run(target + ["shell", "getprop", "ro.product.model"]).strip(),
            "api": int(run(target + ["shell", "getprop", "ro.build.version.sdk"]).strip()),
            "airplaneMode": True,
        }
        evidence = verify_evidence({
            "schema": "vault.android-signing-faults.v1",
            "syntheticCustodyOnly": True,
            "fixtureSchema": "vizor.app-fault-fixtures.v2",
            "head": head,
            "apkSha256": {"app": installed[0]["sha256"], "test": installed[1]["sha256"]},
            "device": {key: device[key] for key in ("serial", "avd", "model", "api")},
            "signerNetwork": FIXTURE_NETWORK,
            "fixtureManifestSha256": fixture_manifest_sha256,
            "runStartedMonotonicMs": run_started_ms,
            "runFinishedMonotonicMs": run_finished_ms,
            "cases": [permission_value["case"], *batch_value["cases"]],
        })
        (output / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
        report_value = {
            "schema": "vault.android-signing-faults-run.v1",
            "status": "pass",
            "head": head,
            "sourceHashes": source,
            "freshBuild": True,
            "device": device,
            "apks": installed,
            "fixtureManifestSha256": fixture_manifest_sha256,
            "fixtureNetwork": FIXTURE_NETWORK,
            "runtimeNetworkEntry": {"permission": permission_network, "signing": batch_network},
            "runStartedMonotonicMs": run_started_ms,
            "runFinishedMonotonicMs": run_finished_ms,
            "evidence": str((output / "evidence.json").relative_to(ROOT)),
            "preexistingState": preserved,
            "syntheticCustodyOnly": True,
        }
    finally:
        try:
            restore_existing(target, preserved)
            restored_state = verify_restored_state(target, preserved)
        except Exception as error:  # preserve run evidence and report restoration separately
            restore_error = f"{type(error).__name__}: {error}"
            (output / "restore-error.txt").write_text(restore_error + "\n")
    if restore_error is not None:
        raise RuntimeError(f"Signing-fault run completed but prior emulator state restore failed: {restore_error}")
    if report_value is None:
        raise RuntimeError("Signing-fault run produced no report")
    report_value["preexistingStateRestored"] = True
    report_value["finalPackageState"] = restored_state["packages"]
    report_value["restorationVerification"] = restored_state
    (output / "report.json").write_text(json.dumps(report_value, indent=2) + "\n")
    print(f"Android signing-fault lane passed: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android signing-fault lane failed: {error}", file=sys.stderr)
        sys.exit(1)
