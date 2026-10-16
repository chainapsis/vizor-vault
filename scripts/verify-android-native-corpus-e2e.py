#!/usr/bin/env python3
"""Prepare and verify the excluded Android native-corpus app evidence.

This adapter intentionally does not start an emulator or claim physical camera,
Android authentication, proof, or final-transaction coverage. The caller owns
the device run and supplies the exact instrumentation evidence and response.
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
CORPUS = ROOT / "fixtures/native-producer-roundtrip"
CASES = {
    "testnet-maximum-no-change": "testnet",
    "testnet-external-sapling": "testnet",
    "testnet-internal-sapling-self": "testnet",
    "mainnet-maximum-no-change": "mainnet",
    "mainnet-ordinary": "mainnet",
    "mainnet-self-payment": "mainnet",
    "mainnet-external-sapling": "mainnet",
    "mainnet-internal-sapling-self": "mainnet",
}
REVIEW_KEYS = {
    "account_commitment", "action_counts", "consensus_branch_id",
    "conventional_fee_zat", "effect_hash", "expiry_height",
    "external_debit_zat", "external_payment_zat", "fee_overpay_zat",
    "fee_zat", "inputs", "network", "outputs", "pool_balances",
    "request_digest", "request_id", "required_signatures", "resource_usage",
    "review_hash", "schema_version", "scope", "shielded_sighash",
    "transaction_version",
}
HEX64 = re.compile(r"[0-9a-f]{64}")
HEX40 = re.compile(r"[0-9a-f]{40}")


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def read_regular(path: Path, maximum: int) -> bytes:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise RuntimeError(f"Expected a bounded regular file: {path}")
    return path.read_bytes()


def read_object(path: Path, maximum: int = 192 * 1024) -> dict:
    value = json.loads(read_regular(path, maximum))
    if not isinstance(value, dict):
        raise RuntimeError(f"Expected a JSON object: {path}")
    return value


def hex_bytes(value: object, label: str, maximum: int) -> bytes:
    if not isinstance(value, str) or len(value) % 2 or len(value) > maximum * 2:
        raise RuntimeError(f"Invalid {label} encoding")
    try:
        result = bytes.fromhex(value)
    except ValueError as error:
        raise RuntimeError(f"Invalid {label} encoding") from error
    if not result:
        raise RuntimeError(f"Missing {label}")
    return result


def expected_visibility(review: dict) -> dict:
    outputs = review.get("outputs")
    if not isinstance(outputs, list):
        raise RuntimeError("Schema-2 review outputs are missing")
    payments, internal = [], []
    for output in outputs:
        if not isinstance(output, dict) or not isinstance(output.get("address"), str):
            raise RuntimeError("Malformed schema-2 output")
        role = output.get("role")
        if role in {"external_payment", "owned_external_payment"}:
            payments.append(output)
        elif role == "owned_internal":
            internal.append(output)
        else:
            raise RuntimeError("Unknown schema-2 output role")
    return {
        "expectedReviewSha256": hashlib.sha256(
            json.dumps(review, separators=(",", ":"), sort_keys=True).encode()
        ).hexdigest(),
        "fieldCount": 23,
        "paymentCount": len(payments),
        "internalOutputCount": len(internal),
        "paymentAddresses": [item["address"] for item in payments],
        "ownedExternalAddresses": [
            item["address"] for item in payments
            if item["role"] == "owned_external_payment"
        ],
        "internalAddresses": [item["address"] for item in internal],
        "noChangeReturned": not internal,
    }


def verify_visibility(actual: object, review: dict, expected_bytes: bytes) -> None:
    expected = expected_visibility(review)
    expected["expectedReviewSha256"] = hashlib.sha256(expected_bytes).hexdigest()
    if actual != expected:
        raise RuntimeError("Android review did not disclose every classified output exactly")


def verify_matrices(value: object) -> None:
    if not isinstance(value, dict) or set(value) != {"version", "frames"} or value["version"] != 1:
        raise RuntimeError("Invalid native response matrix envelope")
    frames = value["frames"]
    if not isinstance(frames, list) or not 1 <= len(frames) <= 12:
        raise RuntimeError("Invalid native response frame count")
    for index, frame in enumerate(frames):
        if not isinstance(frame, dict) or set(frame) != {"index", "count", "size", "modules"}:
            raise RuntimeError("Invalid native response frame")
        size = frame["size"]
        modules = frame["modules"]
        if (
            type(frame["index"]) is not int or frame["index"] != index
            or type(frame["count"]) is not int or frame["count"] != len(frames)
            or type(size) is not int or not 21 <= size <= 117 or size % 4 != 1
            or not isinstance(modules, str) or len(modules) != size * size
            or set(modules) - {"0", "1"}
        ):
            raise RuntimeError("Invalid native response matrix geometry")


def verify_evidence(case: str, evidence: dict, expected_bytes: bytes, response: bytes) -> dict:
    """Verify component evidence; app acceptance additionally requires install receipt."""
    network = CASES.get(case)
    if network is None:
        raise RuntimeError("Unknown native corpus case")
    required = {
        "schema", "case", "network", "syntheticOnly", "captures", "cameraStops",
        "authenticationEvents", "protectedReads", "reviewPacketHex", "responseHex",
        "responseMatrices", "assistiveApproval", "reviewVisibility",
        "responseHiddenOwnerCount", "returnedHome", "oneUseOwnerRetired", "responsePixelEvidence",
        "proofAndFinalTransaction", "source",
    }
    if set(evidence) != required or evidence.get("schema") != "seal.android-native-corpus-spend-e2e.v1":
        raise RuntimeError("Invalid Android native-corpus evidence envelope")
    if evidence.get("case") != case or evidence.get("network") != network:
        raise RuntimeError("Android evidence case or network differs from the selected build lane")
    if evidence.get("syntheticOnly") != ["vault custody", "authentication", "decoded camera frames"]:
        raise RuntimeError("Android evidence synthetic-boundary declaration changed")
    if (
        evidence.get("protectedReads") != 2
        or evidence.get("assistiveApproval") is not True
        or evidence.get("responseHiddenOwnerCount") != 0
        or evidence.get("returnedHome") is not True
        or evidence.get("oneUseOwnerRetired") is not True
        or evidence.get("responsePixelEvidence") != "native-matrix-snapshot-no-screenshot-decode"
        or evidence.get("proofAndFinalTransaction") != "not-verified-by-app-lane"
    ):
        raise RuntimeError("Protected review, finish, or response retirement evidence is missing")

    captures = evidence.get("captures")
    if not isinstance(captures, list) or len(captures) != 1:
        raise RuntimeError("Expected one decoded-camera capture")
    capture = captures[0]
    if not isinstance(capture, dict) or set(capture) != {"handle", "responses"}:
        raise RuntimeError("Invalid decoded-camera capture")
    handle = capture.get("handle")
    responses = capture.get("responses")
    if (
        not isinstance(handle, str) or HEX64.fullmatch(handle) is None
        or not isinstance(responses, list) or not responses
        or responses[-1].get("status") != "sharedSpendAccepted"
        or responses[-1].get("handle") != handle
    ):
        raise RuntimeError("Native corpus capture did not reach exact terminal preflight")
    if evidence.get("cameraStops") != [{"handle": handle, "wasRunning": True, "confirmed": True}]:
        raise RuntimeError("Native corpus camera stop was not confirmed")
    if evidence.get("authenticationEvents") != [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ]:
        raise RuntimeError("Review and finish did not use distinct fresh authentication")

    packet = hex_bytes(evidence.get("reviewPacketHex"), "review packet", 132 * 1024)
    if len(packet) <= 224:
        raise RuntimeError("Review packet lacks its seven-field binding")
    review_bytes = packet[224:]
    review = json.loads(review_bytes)
    expected_review = json.loads(expected_bytes)
    if not isinstance(review, dict) or set(review) != REVIEW_KEYS or review != expected_review:
        raise RuntimeError("Native schema-2 review differs from the immutable host fixture")
    if review.get("network") != network:
        raise RuntimeError("Native schema-2 review uses the wrong network")
    binding = [packet[offset:offset + 32].hex() for offset in range(0, 224, 32)]
    expected_binding = [handle] + [review[name] for name in (
        "request_id", "request_digest", "account_commitment", "review_hash",
        "effect_hash", "shielded_sighash",
    )]
    if binding != expected_binding:
        raise RuntimeError("Native review binding differs from the displayed review")
    verify_visibility(evidence.get("reviewVisibility"), review, expected_bytes)
    observed_response = hex_bytes(evidence.get("responseHex"), "response", 192 * 1024)
    if observed_response != response:
        raise RuntimeError("Android response differs from the response being verified")
    verify_matrices(evidence.get("responseMatrices"))
    return review


def verify_install_receipt(
    receipt: dict,
    network: str,
    expected_head: str | None = None,
    schema: str = "seal.android-native-corpus-install.v1",
) -> None:
    required = {"schema", "network", "sourceHead", "app", "test", "native"}
    if set(receipt) != required or receipt.get("schema") != schema:
        raise RuntimeError("Invalid installed-artifact receipt")
    if receipt.get("network") != network or HEX40.fullmatch(str(receipt.get("sourceHead"))) is None:
        raise RuntimeError("Installed-artifact receipt network or source identity is invalid")
    if expected_head is not None and receipt["sourceHead"] != expected_head:
        raise RuntimeError("Installed artifacts were selected from another source revision")
    for name, package in (("app", "com.chainapsis.seal.e2e"), ("test", "com.chainapsis.seal.e2e.test")):
        item = receipt.get(name)
        if not isinstance(item, dict) or set(item) != {
            "package", "installedPath", "selectedSha256", "pulledBeforeSha256",
            "pulledAfterSha256", "localAfterSha256",
        }:
            raise RuntimeError(f"Invalid {name} APK receipt")
        if item.get("package") != package:
            raise RuntimeError(f"Wrong {name} APK package")
        if re.fullmatch(r"/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", str(item.get("installedPath"))) is None:
            raise RuntimeError(f"Invalid {name} installed APK path")
        hashes = [item.get(key) for key in (
            "selectedSha256", "pulledBeforeSha256", "pulledAfterSha256", "localAfterSha256",
        )]
        if any(not isinstance(value, str) or HEX64.fullmatch(value) is None for value in hashes) or len(set(hashes)) != 1:
            raise RuntimeError(f"{name} APK bytes changed between selection, installation, and capture")
    native = receipt.get("native")
    if not isinstance(native, dict) or set(native) != {
        "builtSha256", "strippedSha256", "packagedSha256", "localAfterSha256",
    }:
        raise RuntimeError("Invalid native library receipt")
    hashes = list(native.values())
    if any(not isinstance(value, str) or HEX64.fullmatch(value) is None for value in hashes):
        raise RuntimeError("Invalid native library hash")
    if (
        native["builtSha256"] != native["localAfterSha256"]
        or native["strippedSha256"] != native["packagedSha256"]
    ):
        raise RuntimeError("Native library bytes changed during the run")


def prepare(case: str, destination: Path) -> None:
    if case not in CASES:
        raise RuntimeError("Unknown native corpus case")
    subprocess.run([
        "cargo", "run", "--locked", "-p", "seal-test-host", "--",
        "native-corpus-request-qr-fixture", case, str(destination),
    ], cwd=ROOT, check=True)


def verify(case: str, evidence_path: Path, response_path: Path, fixture: Path,
           install_receipt: Path, decoded_frames: Path) -> None:
    expected = read_regular(fixture / "expected-review.json", 128 * 1024)
    response = read_regular(response_path, 192 * 1024)
    evidence = read_object(evidence_path)
    verify_evidence(case, evidence, expected, response)
    source_manifest = read_regular(fixture / "source-manifest.json", 96 * 1024)
    generated_manifest = read_object(fixture / "manifest.json")
    source = evidence.get("source")
    expected_source = {
        "producerCommit": generated_manifest["source"]["producer_commit"],
        "corpusIndexSha256": generated_manifest["source"]["corpus_index_sha256"],
        "pairingSha256": digest(fixture / "account-pairing.cbor"),
        "requestSha256": digest(fixture / "request.cbor"),
        "expectedReviewSha256": hashlib.sha256(expected).hexdigest(),
        "sourceManifestSha256": hashlib.sha256(source_manifest).hexdigest(),
    }
    if source != expected_source:
        raise RuntimeError("Android account, request, or corpus source identity differs")
    current_head = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True,
    ).strip()
    verify_install_receipt(read_object(install_receipt), CASES[case], current_head)
    subprocess.run([
        "cargo", "run", "--locked", "-p", "seal-test-host", "--",
        "native-corpus-response-qr-fixture", case, str(response_path),
        str(fixture / "verified-response-qr"),
    ], cwd=ROOT, check=True)
    canonical = read_object(
        fixture / "verified-response-qr/response-qr/expected-matrices.json",
        192 * 1024,
    )
    if evidence["responseMatrices"] != canonical:
        raise RuntimeError("Displayed Android QR pixels differ from the canonical response matrices")
    subprocess.run([
        "cargo", "run", "--locked", "-p", "seal-test-host", "--",
        "verify-native-corpus-response-frames", case, str(decoded_frames),
        str(response_path),
    ], cwd=ROOT, check=True)


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    prepare_parser = commands.add_parser("prepare")
    prepare_parser.add_argument("case", choices=CASES)
    prepare_parser.add_argument("destination", type=Path)
    verify_parser = commands.add_parser("verify")
    verify_parser.add_argument("case", choices=CASES)
    verify_parser.add_argument("evidence", type=Path)
    verify_parser.add_argument("response", type=Path)
    verify_parser.add_argument("fixture", type=Path)
    verify_parser.add_argument("--install-receipt", type=Path, required=True)
    verify_parser.add_argument("--decoded-frames", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "prepare":
        prepare(args.case, args.destination)
    else:
        verify(
            args.case, args.evidence, args.response, args.fixture,
            args.install_receipt, args.decoded_frames,
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
