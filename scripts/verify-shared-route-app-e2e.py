#!/usr/bin/env python3
"""Verify exported iOS or Android app evidence for a shared transparent route.

The app lane uses synthetic custody, authentication and decoded camera frames.
This verifier binds that UI run to the committed native review fixture and then
delegates response verification to vault-test-host's independent original-PCZT
verifier. It makes no device-custody or physical-camera claim.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import stat
import subprocess


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "fixtures/transparent-operations"
CASES = {
    "linked-ordinary-shielded-parent-testnet",
    "linked-ordinary-transparent-parent-testnet",
    "ordinary-transparent-external-testnet",
    "shield-ephemeral-testnet",
}
HEX64 = re.compile(r"[0-9a-f]{64}")
IOS_EVIDENCE_KEYS = {
    "schema", "captures", "addressCaptures", "sharedSpendEvents",
    "sharedSpendCameraStops", "sharedSpendRenderEvents", "authenticationEvents",
    "nativeCreations", "protectedReads", "corruptFixtureReads", "postFaultCustody",
    "cameraAuthorization", "retirementReceipts", "retirementEmptyObservations",
    "viewingStatusBeforeScan", "beforeSlide", "afterSign",
}


def read_regular(path: Path, maximum: int) -> bytes:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise RuntimeError(f"Expected a bounded regular file: {path}")
    return path.read_bytes()


def read_object(path: Path, maximum: int = 512 * 1024) -> dict:
    value = json.loads(read_regular(path, maximum))
    if not isinstance(value, dict):
        raise RuntimeError(f"Expected a JSON object: {path}")
    return value


def sha256(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def is_hex64(value: object) -> bool:
    return isinstance(value, str) and HEX64.fullmatch(value) is not None


def fixture(case: str) -> tuple[Path, dict, int]:
    if case not in CASES:
        raise RuntimeError("Unknown shared-route case")
    root = FIXTURES / case
    if root.is_symlink() or not root.is_dir():
        raise RuntimeError("Shared-route fixture directory is missing or unsafe")
    review = read_object(root / "review.json", 128 * 1024)
    frames = json.loads(read_regular(root / "request-frames.json", 192 * 1024))
    manifest = read_object(root / "manifest.json", 64 * 1024)
    if (
        not isinstance(frames, list) or not 1 <= len(frames) <= 128
        or review.get("network") != "testnet"
        or review.get("presentation_kind") not in {"payment", "linked_payment", "shielding"}
        or manifest.get("network") != "testnet"
        or manifest.get("synthetic_only") is not True
        or manifest.get("native_vault_signing") is not True
    ):
        raise RuntimeError("Shared-route fixture contract changed")
    return root, review, len(frames)


def verify_capture(captures: object, expected_parts: int) -> str:
    if not isinstance(captures, list) or len(captures) != 1:
        raise RuntimeError("Expected one decoded-camera capture")
    capture = captures[0]
    if not isinstance(capture, dict) or set(capture) - {"handle", "responses", "final"}:
        raise RuntimeError("Invalid decoded-camera capture")
    handle, responses = capture.get("handle"), capture.get("responses")
    if not is_hex64(handle) or not isinstance(responses, list) or len(responses) != expected_parts:
        raise RuntimeError("Decoded-camera capture does not match the committed request parts")
    if not isinstance(responses[-1], dict) or responses[-1].get("status") != "sharedSpendAccepted" \
            or responses[-1].get("handle") != handle:
        raise RuntimeError("Decoded-camera capture did not reach native admission")
    return handle


def verify_authentication(value: object) -> None:
    expected = [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
    ]
    if value != expected:
        raise RuntimeError("Signing did not use exactly one fresh synthetic authentication")



def verify_viewing_transition(evidence: dict) -> None:
    if type(evidence.get("viewingStatusBeforeScan")) is not int \
            or evidence["viewingStatusBeforeScan"] != 0:
        raise RuntimeError("Native process viewing identity was not ready before scan")
    expected = {
        "beforeSlide": {
            "authenticationPresented": 0, "authenticationResolved": 0,
            "protectedReads": 0, "reviewNativeCalls": 1, "reviewPacketPresent": True,
        },
        "afterSign": {
            "authenticationPresented": 1, "authenticationResolved": 1,
            "protectedReads": 1, "reviewProtectedReads": 0,
            "signProtectedReads": 1, "finishCalls": 1, "responsePresent": True,
        },
    }
    for label, fields in expected.items():
        actual = evidence.get(label)
        if not isinstance(actual, dict) or set(actual) != set(fields) or any(
            type(actual[key]) is not type(value) or actual[key] != value
            for key, value in fields.items()
        ):
            raise RuntimeError("Viewing-only review or fresh signing transition is incomplete")


def verify_binding(binding: object, handle: str) -> None:
    keys = {"profile", "handle", "operationDigest", "reviewHash"}
    if not isinstance(binding, dict) or set(binding) != keys:
        raise RuntimeError("Transparent-operation binding shape changed")
    if binding.get("profile") != "transparent_operation_v1" or binding.get("handle") != handle:
        raise RuntimeError("Transparent-operation binding belongs to another profile or owner")
    if not is_hex64(binding.get("operationDigest")) or not is_hex64(binding.get("reviewHash")):
        raise RuntimeError("Transparent-operation binding digest is malformed")


def verify_ios(evidence: dict, review: dict, parts: int, response: bytes) -> dict:
    if set(evidence) != IOS_EVIDENCE_KEYS or evidence.get("schema") != "vault.ios-shared-route-app-e2e.v2":
        raise RuntimeError("Invalid iOS shared-route evidence envelope")
    if evidence.get("nativeCreations") != 1 or evidence.get("protectedReads") != 1 \
            or evidence.get("corruptFixtureReads") != 0:
        raise RuntimeError("iOS synthetic custody read counts changed")
    if any(evidence.get(key) for key in (
        "addressCaptures", "postFaultCustody", "retirementReceipts", "retirementEmptyObservations",
    )):
        raise RuntimeError("iOS shared-route lane contains unrelated evidence")
    verify_viewing_transition(evidence)
    verify_authentication(evidence.get("authenticationEvents"))
    handle = verify_capture(evidence.get("captures"), parts)
    if evidence.get("sharedSpendCameraStops") != [
        {"handle": handle, "wasRunning": True, "confirmed": True},
    ]:
        raise RuntimeError("iOS camera stop was not confirmed before review")

    events = evidence.get("sharedSpendEvents")
    if not isinstance(events, list) or len(events) != parts + 2:
        raise RuntimeError("Unexpected iOS shared-route event count")
    if any(not isinstance(event, dict) or set(event) != {"id", "phase", "result"}
           or event.get("id") != events[0].get("id") for event in events):
        raise RuntimeError("iOS shared-route events do not have one exact owner")
    phases = [event["phase"] for event in events]
    if phases != ["scanProgress"] * (parts - 1) + ["scanReady", "review", "revoked"]:
        raise RuntimeError("iOS shared-route phase ordering changed")
    for ordinal, event in enumerate(events[:parts - 1], 1):
        result = event["result"]
        if not isinstance(result, dict) or result.get("uniqueFragments") != ordinal \
                or result.get("expectedFragments") != parts:
            raise RuntimeError("iOS request-part progress changed")
    ready = events[parts - 1]["result"]
    if not isinstance(ready, dict) or ready.get("handle") != handle:
        raise RuntimeError("iOS scan-ready owner differs from the decoded-camera owner")
    reviewed = events[parts]["result"]
    if not isinstance(reviewed, dict) or set(reviewed) != {"profile", "binding", "review", "remainingMs"} \
            or reviewed.get("profile") != "transparent_operation_v1" or reviewed.get("review") != review:
        raise RuntimeError("iOS native review differs from the committed transparent-operation review")
    verify_binding(reviewed.get("binding"), handle)
    if events[-1]["result"] != {}:
        raise RuntimeError("iOS shared-route owner was not retired")

    # Transparent-operation requests use the generic native lifetime. The iOS
    # adapter records render-phase transitions only for the ordinary SpendV2
    # lifetime, so an event here would mean this request took the wrong route.
    # The UI test separately requires the signed-response image to exist and
    # retains its screenshot; this verifier binds the exported bytes to the
    # exact original PCZT(s).
    if evidence.get("sharedSpendRenderEvents") != []:
        raise RuntimeError("iOS transparent operation used the SpendV2 render route")
    return {"handle": handle, "responseBytes": len(response), "responseSha256": sha256(response)}


def decode_hex(value: object, label: str, maximum: int) -> bytes:
    if not isinstance(value, str) or len(value) % 2 or len(value) > maximum * 2:
        raise RuntimeError(f"Invalid {label}")
    try:
        result = bytes.fromhex(value)
    except ValueError as error:
        raise RuntimeError(f"Invalid {label}") from error
    if not result:
        raise RuntimeError(f"Missing {label}")
    return result


def verify_matrices(value: object) -> None:
    if not isinstance(value, dict) or set(value) != {"version", "frames"} or value.get("version") != 1:
        raise RuntimeError("Invalid Android response matrix envelope")
    frames = value.get("frames")
    if not isinstance(frames, list) or not 1 <= len(frames) <= 64:
        raise RuntimeError("Invalid Android response frame count")
    for ordinal, frame in enumerate(frames):
        if not isinstance(frame, dict) or set(frame) != {"index", "count", "size", "modules"}:
            raise RuntimeError("Invalid Android response frame")
        size, modules = frame["size"], frame["modules"]
        if frame["index"] != ordinal or frame["count"] != len(frames) or type(size) is not int \
                or not 21 <= size <= 177 or size % 4 != 1 or not isinstance(modules, str) \
                or len(modules) != size * size or set(modules) - {"0", "1"}:
            raise RuntimeError("Invalid Android response matrix geometry")


def verify_android(evidence: dict, review: dict, parts: int, response: bytes) -> dict:
    required = {
        "schema", "syntheticOnly", "captures", "cameraStops", "authenticationEvents",
        "protectedReads", "reviewPacketHex", "responseHex", "responseMatrices",
        "assistiveApproval", "case", "network", "profile", "reviewVisibility",
        "responsePath", "responseBytes", "responseSha256", "responseHiddenOwnerCount",
        "returnedHome", "oneUseOwnerRetired", "originalPcztResponseVerification",
        "viewingStatusBeforeScan", "beforeSlide", "afterSign",
    }
    if set(evidence) != required or evidence.get("schema") != "vault.android-shared-route-app-e2e.v2":
        raise RuntimeError("Invalid Android shared-route evidence envelope")
    if evidence.get("network") != "testnet" or evidence.get("profile") != "transparent_operation_v1" \
            or evidence.get("syntheticOnly") != ["vault custody", "authentication", "decoded camera frames"]:
        raise RuntimeError("Android route profile, network or synthetic boundary changed")
    if evidence.get("protectedReads") != 1 or evidence.get("assistiveApproval") is not True \
            or evidence.get("responseHiddenOwnerCount") != 0 or evidence.get("returnedHome") is not True \
            or evidence.get("oneUseOwnerRetired") is not True:
        raise RuntimeError("Android review, signing or retirement evidence is incomplete")
    verify_viewing_transition(evidence)
    verify_authentication(evidence.get("authenticationEvents"))
    handle = verify_capture(evidence.get("captures"), parts)
    if evidence.get("cameraStops") != [{"handle": handle, "wasRunning": True, "confirmed": True}]:
        raise RuntimeError("Android camera stop was not confirmed before review")

    packet = decode_hex(evidence.get("reviewPacketHex"), "Android review packet", 128 * 1024)
    envelope = json.loads(packet)
    if not isinstance(envelope, dict) or set(envelope) != {
        "ok", "handle", "profile", "operationDigest", "reviewHash", "review",
    } or envelope.get("ok") is not True or envelope.get("review") != review:
        raise RuntimeError("Android native review differs from the committed transparent-operation review")
    verify_binding({
        "profile": envelope.get("profile"), "handle": envelope.get("handle"),
        "operationDigest": envelope.get("operationDigest"), "reviewHash": envelope.get("reviewHash"),
    }, handle)
    visibility = evidence.get("reviewVisibility")
    expected_visibility = {
        "presentationKind": review["presentation_kind"],
        "amountZat": review["amount_zat"],
        "totalFeeZat": review["total_fee_zat"],
        "totalDebitZat": review["total_debit_zat"],
        "transactionCount": review["transaction_count"],
    }
    if review["recipient"] is not None:
        expected_visibility["recipientAddress"] = review["recipient"]["address"]
    if not isinstance(visibility, dict) or set(visibility) != set(expected_visibility) | {"reviewSha256"} \
            or any(visibility.get(key) != value for key, value in expected_visibility.items()) \
            or not is_hex64(visibility.get("reviewSha256")):
        raise RuntimeError("Android product review did not expose the exact route facts")
    observed_response = decode_hex(evidence.get("responseHex"), "Android response", 64 * 1024)
    if observed_response != response or evidence.get("responseBytes") != len(response) \
            or evidence.get("responseSha256") != sha256(response):
        raise RuntimeError("Android response evidence differs from the exported response")
    verify_matrices(evidence.get("responseMatrices"))
    return {"handle": handle, "responseBytes": len(response), "responseSha256": sha256(response)}


def verify(platform: str, case: str, evidence_path: Path, response_path: Path,
           report: Path | None, host_verifier: Path | None = None) -> None:
    fixture_root, review, parts = fixture(case)
    evidence = read_object(evidence_path)
    if evidence.get("case", case) != case:
        raise RuntimeError("Evidence belongs to another shared-route case")
    response = read_regular(response_path, 64 * 1024)
    details = (verify_ios if platform == "ios" else verify_android)(evidence, review, parts, response)
    if host_verifier is None:
        command = [
            "cargo", "run", "--locked", "-p", "vault-test-host", "--bin",
            "verify_transparent_capture", "--", fixture_root, response_path,
        ]
    else:
        info = host_verifier.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 \
                or not info.st_mode & stat.S_IXUSR or info.st_size > 64 * 1024 * 1024:
            raise RuntimeError("Expected one bounded executable host verifier")
        command = [str(host_verifier.resolve()), str(fixture_root), str(response_path.resolve())]
    subprocess.run(command, cwd=ROOT, check=True, timeout=300)
    if report is not None:
        report.parent.mkdir(parents=True, exist_ok=True)
        report.write_text(json.dumps({
            "schema": "vault.shared-route-app-e2e-verification.v2",
            "status": "pass", "platform": platform, "case": case,
            "fixtureReviewSha256": sha256((fixture_root / "review.json").read_bytes()),
            **details,
            "verified": [
                "one admitted shared native kind-15 request reached the exact committed review",
                "native process viewing identity was ready before scanning",
                "review used no protected read or authentication",
                "post-approval signing used exactly one fresh synthetic protected read and authentication",
                "the generic native response was exported, hidden and retired",
                "the independent host verifier accepted the response against every original PCZT",
            ],
            "syntheticOnly": ["vault custody", "authentication", "decoded camera frames"],
        }, indent=2, sort_keys=True) + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("ios", "android"), required=True)
    parser.add_argument("--case", choices=sorted(CASES), required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--response", type=Path, required=True)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--host-verifier", type=Path)
    args = parser.parse_args()
    verify(args.platform, args.case, args.evidence, args.response, args.report, args.host_verifier)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
