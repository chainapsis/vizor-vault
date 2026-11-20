#!/usr/bin/env python3
"""Prepare and verify excluded Android Immediate native app evidence.

The verifier binds source/install bytes and native component evidence. Injected
QR frames, synthetic custody and authentication remain disclosed; response
matrices are native output and are not a physical camera measurement.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess

import android_native_immediate_corpus as corpus


ROOT = Path(__file__).resolve().parents[1]
LEGACY_PATH = Path(__file__).with_name("verify-android-native-corpus-e2e.py")
SPEC = importlib.util.spec_from_file_location("android_native_corpus_verifier", LEGACY_PATH)
assert SPEC is not None and SPEC.loader is not None
LEGACY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(LEGACY)
HEX64 = LEGACY.HEX64
REVIEW_KEYS = LEGACY.REVIEW_KEYS
INSTALL_SCHEMA = "vault.android-native-immediate-install.v1"
EVIDENCE_SCHEMA = "vault.android-native-immediate-spend-e2e.v1"


def verify_evidence(case: str, evidence: dict, expected_bytes: bytes, response: bytes) -> dict:
    facts = corpus.CASES.get(case)
    if facts is None:
        raise RuntimeError("Unknown native Immediate case")
    required = {
        "schema", "case", "network", "syntheticOnly", "captures", "cameraStops",
        "authenticationEvents", "protectedReads", "reviewPacketHex", "responseHex",
        "responseMatrices", "assistiveApproval", "reviewVisibility",
        "responseHiddenOwnerCount", "returnedHome", "oneUseOwnerRetired",
        "responsePixelEvidence", "proofAndFinalTransaction", "allNoteSelectionAuthenticated",
        "source",
    }
    if set(evidence) != required or evidence.get("schema") != EVIDENCE_SCHEMA:
        raise RuntimeError("Invalid Android native Immediate evidence envelope")
    if evidence.get("case") != case or evidence.get("network") != facts["network"]:
        raise RuntimeError("Immediate evidence case or network differs from the selected build lane")
    if evidence.get("syntheticOnly") != [
        "vault custody", "authentication", "decoded camera frames",
        "camera permission pre-grant",
    ]:
        raise RuntimeError("Immediate evidence synthetic-boundary declaration changed")
    if (
        evidence.get("protectedReads") != 2
        or evidence.get("assistiveApproval") is not True
        or evidence.get("responseHiddenOwnerCount") != 0
        or evidence.get("returnedHome") is not True
        or evidence.get("oneUseOwnerRetired") is not True
        or evidence.get("responsePixelEvidence") != "native-matrix-snapshot-no-screenshot-decode"
        or evidence.get("proofAndFinalTransaction") != "not-verified-by-app-lane"
        or evidence.get("allNoteSelectionAuthenticated") is not False
    ):
        raise RuntimeError("Immediate protected review, finish, or scope evidence is missing")

    captures = evidence.get("captures")
    if not isinstance(captures, list) or len(captures) != 1:
        raise RuntimeError("Expected one Immediate decoded-camera capture")
    capture = captures[0]
    if not isinstance(capture, dict) or set(capture) != {"handle", "responses"}:
        raise RuntimeError("Invalid Immediate decoded-camera capture")
    handle = capture.get("handle")
    responses = capture.get("responses")
    if (
        not isinstance(handle, str) or HEX64.fullmatch(handle) is None
        or not isinstance(responses, list) or not responses
        or not isinstance(responses[-1], dict)
        or responses[-1].get("status") != "sharedSpendAccepted"
        or responses[-1].get("handle") != handle
    ):
        raise RuntimeError("Immediate capture did not reach exact terminal preflight")
    if evidence.get("cameraStops") != [{"handle": handle, "wasRunning": True, "confirmed": True}]:
        raise RuntimeError("Immediate camera stop was not confirmed")
    if evidence.get("authenticationEvents") != [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ]:
        raise RuntimeError("Immediate review and finish did not use distinct fresh authentication")

    packet = LEGACY.hex_bytes(evidence.get("reviewPacketHex"), "review packet", 132 * 1024)
    if len(packet) <= 224:
        raise RuntimeError("Immediate review packet lacks its seven-field binding")
    review_bytes = packet[224:]
    review = json.loads(review_bytes)
    expected_review = json.loads(expected_bytes)
    if not isinstance(review, dict) or set(review) != REVIEW_KEYS or review != expected_review or not isinstance(review.get("fee_above_standard"), bool):
        raise RuntimeError("Immediate native schema-2 review differs from the host fixture")
    if (
        review.get("network") != facts["network"]
        or review.get("external_payment_zat") != 0
        or review.get("external_debit_zat") != facts["fee_zat"]
        or review.get("fee_zat") != facts["fee_zat"]
        or len(review.get("required_signatures", [])) != facts["inputs"]
    ):
        raise RuntimeError("Immediate review network, totals, or signature set differs")
    outputs = review.get("outputs")
    if (
        not isinstance(outputs, list) or len(outputs) != 1
        or outputs[0].get("pool") != "ironwood"
        or outputs[0].get("role") != "owned_internal"
        or outputs[0].get("amount_zat") != facts["target_zat"]
        or not isinstance(outputs[0].get("address"), str) or not outputs[0]["address"]
    ):
        raise RuntimeError("Immediate owned internal output disclosure differs")
    binding = [packet[offset:offset + 32].hex() for offset in range(0, 224, 32)]
    expected_binding = [handle] + [review[name] for name in (
        "request_id", "request_digest", "account_commitment", "review_hash",
        "effect_hash", "shielded_sighash",
    )]
    if binding != expected_binding:
        raise RuntimeError("Immediate review binding differs from the displayed review")
    LEGACY.verify_visibility(evidence.get("reviewVisibility"), review, expected_bytes)
    observed_response = LEGACY.hex_bytes(evidence.get("responseHex"), "response", 192 * 1024)
    if observed_response != response:
        raise RuntimeError("Android Immediate response differs from the selected response")
    LEGACY.verify_matrices(evidence.get("responseMatrices"))
    return review


def prepare(case: str, destination: Path) -> None:
    if case not in corpus.CASES:
        raise RuntimeError("Unknown native Immediate case")
    subprocess.run([
        "cargo", "run", "--locked", "-p", "vault-test-host", "--",
        "immediate-corpus-request-qr-fixture", case, str(destination),
    ], cwd=ROOT, check=True)
    corpus.verify_fixture(case, destination)


def verify(
    case: str,
    evidence_path: Path,
    response_path: Path,
    fixture: Path,
    install_receipt: Path,
    decoded_frames: Path,
) -> None:
    fixture_facts = corpus.verify_fixture(case, fixture)
    expected = corpus.read_regular(fixture / "expected-review.json", 128 * 1024)
    response = corpus.read_regular(response_path, 192 * 1024)
    evidence = LEGACY.read_object(evidence_path)
    verify_evidence(case, evidence, expected, response)
    source = evidence.get("source")
    expected_source = {
        "producerCommit": corpus.PRODUCER_COMMIT,
        "corpusIndexSha256": corpus.INDEX_SHA256,
        "pairingSha256": fixture_facts["pairingSha256"],
        "requestSha256": fixture_facts["requestSha256"],
        "expectedReviewSha256": fixture_facts["expectedReviewSha256"],
        "sourceIndexSha256": fixture_facts["sourceIndexSha256"],
        "casesSha256": fixture_facts["casesSha256"],
        "requestTransport": fixture_facts["requestTransport"],
    }
    if source != expected_source:
        raise RuntimeError("Android Immediate account, request, or source identity differs")
    current_head = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True,
    ).strip()
    LEGACY.verify_install_receipt(
        LEGACY.read_object(install_receipt),
        corpus.CASES[case]["network"],
        current_head,
        INSTALL_SCHEMA,
    )
    verified_response = fixture / "verified-response-qr"
    subprocess.run([
        "cargo", "run", "--locked", "-p", "vault-test-host", "--",
        "immediate-corpus-response-qr-fixture", case, str(response_path),
        str(verified_response),
    ], cwd=ROOT, check=True)
    canonical = LEGACY.read_object(
        verified_response / "response-qr/expected-matrices.json", 192 * 1024,
    )
    if evidence["responseMatrices"] != canonical:
        raise RuntimeError("Displayed Immediate QR matrices differ from canonical native output")
    subprocess.run([
        "cargo", "run", "--locked", "-p", "vault-test-host", "--",
        "verify-immediate-corpus-response-frames", case, str(decoded_frames),
        str(response_path),
    ], cwd=ROOT, check=True)
    result = subprocess.run([
        "cargo", "run", "--locked", "-p", "vault-test-host", "--",
        "finalize-immediate-corpus-response", case, str(response_path),
    ], cwd=ROOT, check=True, capture_output=True, text=True)
    finalization = json.loads(result.stdout)
    if (
        finalization.get("schema") != "vault.native-immediate-response-finalization.v1"
        or finalization.get("case") != case
        or finalization.get("network") != corpus.CASES[case]["network"]
        or finalization.get("proof_and_extraction_verified") is not True
        or finalization.get("all_note_selection_authenticated") is not False
        or HEX64.fullmatch(str(finalization.get("txid"))) is None
    ):
        raise RuntimeError("Immediate proof/final extraction result differs")
    (fixture / "proof-finalization.json").write_text(
        json.dumps(finalization, sort_keys=True, separators=(",", ":")) + "\n"
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    prepare_parser = commands.add_parser("prepare")
    prepare_parser.add_argument("case", choices=corpus.CASES)
    prepare_parser.add_argument("destination", type=Path)
    verify_parser = commands.add_parser("verify")
    verify_parser.add_argument("case", choices=corpus.CASES)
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
