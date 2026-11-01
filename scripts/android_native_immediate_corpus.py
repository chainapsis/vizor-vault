#!/usr/bin/env python3
"""Strict descriptor for excluded Android Immediate corpus app fixtures."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import stat


ROOT = Path(__file__).resolve().parents[1]
CORPUS = ROOT / "fixtures/native-immediate-producer"
INDEX_SHA256 = "4138c8c78fcf503587eb33f86f3a621c71c5451b6f202d4338543cd675a48dd3"
PRODUCER_COMMIT = "cee14604d3e6ef7855f44a277ce63f9303a1183e"
CASES = {
    "test-immediate-3": {
        "network": "testnet", "inputs": 3, "target_zat": 280_000,
        "fee_zat": 20_000, "primary_frames": 22,
    },
    "test-immediate-17": {
        "network": "testnet", "inputs": 17, "target_zat": 1_610_000,
        "fee_zat": 90_000, "primary_frames": 104,
    },
    "main-immediate-3": {
        "network": "mainnet", "inputs": 3, "target_zat": 280_000,
        "fee_zat": 20_000, "primary_frames": 22,
    },
    "main-immediate-17": {
        "network": "mainnet", "inputs": 17, "target_zat": 1_610_000,
        "fee_zat": 90_000, "primary_frames": 104,
    },
}
REVIEW_KEYS = {
    "account_commitment", "action_counts", "consensus_branch_id",
    "conventional_fee_zat", "effect_hash", "expiry_height",
    "external_debit_zat", "external_payment_zat", "fee_above_standard", "fee_overpay_zat",
    "fee_zat", "inputs", "network", "outputs", "pool_balances",
    "request_digest", "request_id", "required_signatures", "resource_usage",
    "review_hash", "schema_version", "scope", "shielded_sighash",
    "transaction_version",
}


def read_regular(path: Path, maximum: int) -> bytes:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= maximum:
        raise RuntimeError(f"Expected a bounded regular file: {path}")
    return path.read_bytes()


def digest_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def read_object(path: Path, maximum: int = 192 * 1024) -> dict:
    value = json.loads(read_regular(path, maximum))
    if not isinstance(value, dict):
        raise RuntimeError(f"Expected a JSON object: {path}")
    return value


def verify_fixture(case: str, directory: Path) -> dict:
    expected = CASES.get(case)
    if expected is None:
        raise RuntimeError("Unknown native Immediate case")
    pairing = read_regular(directory / "account-pairing.cbor", 8 * 1024)
    request = read_regular(directory / "request.cbor", 64 * 1024)
    review_bytes = read_regular(directory / "expected-review.json", 128 * 1024)
    review = json.loads(review_bytes)
    manifest = read_object(directory / "manifest.json")
    if manifest.get("synthetic_only") is not True:
        raise RuntimeError("Immediate app fixture must be explicitly synthetic-only")
    source_index = read_regular(directory / "source-index.json", 128 * 1024)
    cases = read_regular(directory / "cases.json", 128 * 1024)
    packaged_frames = directory / "request-frames.json"
    generated_frames = directory / "request-qr" / "frames.json"
    frames = read_object(packaged_frames if packaged_frames.exists() else generated_frames)

    if source_index != read_regular(CORPUS / "INDEX.json", 128 * 1024):
        raise RuntimeError("Generated Immediate source index differs from the immutable corpus")
    if cases != read_regular(CORPUS / "cases.json", 128 * 1024):
        raise RuntimeError("Generated Immediate case inventory differs from the immutable corpus")
    if set(review) != REVIEW_KEYS or len(review) != 24 or not isinstance(review.get("fee_above_standard"), bool):
        raise RuntimeError("Generated Immediate review is not the full schema-2 object")
    if review.get("network") != expected["network"]:
        raise RuntimeError("Generated Immediate review uses the wrong network")
    outputs = review.get("outputs")
    if not isinstance(outputs, list) or len(outputs) != 1:
        raise RuntimeError("Immediate review must disclose one owned internal output")
    output = outputs[0]
    if (
        not isinstance(output, dict)
        or output.get("pool") != "ironwood"
        or output.get("role") != "owned_internal"
        or output.get("amount_zat") != expected["target_zat"]
        or not isinstance(output.get("address"), str)
        or not output["address"]
    ):
        raise RuntimeError("Immediate target output classification differs")
    if (
        review.get("external_payment_zat") != 0
        or review.get("external_debit_zat") != expected["fee_zat"]
        or review.get("fee_zat") != expected["fee_zat"]
        or len(review.get("required_signatures", [])) != expected["inputs"]
    ):
        raise RuntimeError("Immediate totals or required signatures differ")

    source = manifest.get("source")
    transport = manifest.get("request_transport")
    if (
        manifest.get("schema") != "vizor.native-immediate-ui-fixture.v1"
        or manifest.get("case") != case
        or manifest.get("network") != expected["network"]
        or source != {"producer_commit": PRODUCER_COMMIT, "corpus_index_sha256": INDEX_SHA256}
        or manifest.get("target_amount_zat") != expected["target_zat"]
        or manifest.get("external_payment_zat") != 0
        or manifest.get("external_debit_zat") != expected["fee_zat"]
        or manifest.get("fee_zat") != expected["fee_zat"]
        or manifest.get("owned_internal_address") != output["address"]
        or manifest.get("all_note_selection_authenticated") is not False
        or manifest.get("proof_or_finalization_verified") is not False
    ):
        raise RuntimeError("Generated Immediate manifest facts differ")
    expected_transport = {
        "fragment_data_bytes": 200,
        "primary_frame_interval_ms": 200,
        "primary_frame_count": expected["primary_frames"],
        "scope": "companion_primary_cycle_configuration",
        "camera_measurement": False,
    }
    if transport != expected_transport:
        raise RuntimeError("Generated Immediate request transport differs")
    if (
        set(frames) != {
            "synthetic", "message", "maxFragmentDataBytes", "cadenceMs",
            "quietZoneModules", "moduleScale", "frames",
        }
        or frames.get("synthetic") is not True
        or frames.get("message") != "ImmediateSigningRequest"
        or frames.get("maxFragmentDataBytes") != 200
        or frames.get("cadenceMs") != 200
        or not isinstance(frames.get("frames"), list)
        or len(frames["frames"]) != expected["primary_frames"]
        or any(not isinstance(frame, str) or not 1 <= len(frame) <= 2048 for frame in frames["frames"])
    ):
        raise RuntimeError("Generated Immediate request frames differ")

    commitments = {
        "pairing": (pairing, manifest.get("pairing")),
        "request": (request, manifest.get("request")),
        "expected_review": (review_bytes, manifest.get("expected_review")),
        "source_index": (source_index, manifest.get("source_index")),
        "cases": (cases, manifest.get("cases")),
    }
    for name, (value, commitment) in commitments.items():
        if commitment != {"bytes": len(value), "sha256": digest_bytes(value)}:
            raise RuntimeError(f"Generated Immediate {name} commitment differs")
    return {
        "case": case,
        "network": expected["network"],
        "inputCount": expected["inputs"],
        "targetAmountZat": expected["target_zat"],
        "feeZat": expected["fee_zat"],
        "ownedInternalAddress": output["address"],
        "expectedReviewSha256": digest_bytes(review_bytes),
        "pairingSha256": digest_bytes(pairing),
        "requestSha256": digest_bytes(request),
        "sourceIndexSha256": digest_bytes(source_index),
        "casesSha256": digest_bytes(cases),
        "requestTransport": expected_transport,
    }
