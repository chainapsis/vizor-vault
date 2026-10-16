#!/usr/bin/env python3
"""Strict host-side publication helpers for the excluded current app-pairing lane."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import stat
from typing import Any


HEX32 = re.compile(r"^[0-9a-f]{32}$")
HEX40_OR_64 = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
CURRENT_SHARED_PROFILES = {
    "ordinary", "ordinary-four-change", "ordinary-public-sapling",
    "self", "maximum", "immediate",
}


def _digest(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def _exclusive(path: Path, value: bytes) -> None:
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    descriptor = os.open(path, flags, 0o600)
    try:
        offset = 0
        while offset < len(value):
            offset += os.write(descriptor, value[offset:])
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def _read_bounded_regular(path: Path, maximum: int) -> bytes:
    flags = os.O_RDONLY
    if hasattr(os, "O_CLOEXEC"):
        flags |= os.O_CLOEXEC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    descriptor = os.open(path, flags)
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 \
                or not 0 < before.st_size <= maximum:
            raise ValueError("unsafe or invalid input file")
        chunks: list[bytes] = []
        remaining = before.st_size + 1
        while remaining:
            chunk = os.read(descriptor, min(remaining, 64 * 1024))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
        value = b"".join(chunks)
        after = os.fstat(descriptor)
        if len(value) != before.st_size or (before.st_dev, before.st_ino,
                before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
                after.st_dev, after.st_ino, after.st_size,
                after.st_mtime_ns, after.st_ctime_ns):
            raise ValueError("input file changed while reading")
        return value
    finally:
        os.close(descriptor)


def _read_json(path: Path, maximum: int) -> dict[str, Any]:
    value = json.loads(_read_bounded_regular(path, maximum))
    if not isinstance(value, dict):
        raise ValueError("invalid JSON object")
    return value


def _require_absent(paths: list[Path]) -> None:
    if any(path.exists() or path.is_symlink() for path in paths):
        raise FileExistsError("publication already exists")


def _json(value: dict[str, Any]) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def _identity(value: str) -> str:
    if not HEX40_OR_64.fullmatch(value):
        raise ValueError("invalid source identity")
    return value


def prepare(root: Path, *, namespace: str, run_id: str, network: str,
            profile: str,
            poc_commit: str, poc_tree: str, companion_commit: str,
            companion_tree: str) -> None:
    if not HEX32.fullmatch(namespace) or not HEX64.fullmatch(run_id):
        raise ValueError("invalid run identity")
    if network not in {"mainnet", "testnet"}:
        raise ValueError("invalid network")
    if profile not in CURRENT_SHARED_PROFILES:
        raise ValueError("invalid current shared profile")
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    (root / "input").mkdir(mode=0o700)
    (root / "output").mkdir(mode=0o700)
    launch = {
        "schema": "seal.current-shared-launch.v1", "syntheticOnly": True,
        "namespace": namespace, "runId": run_id, "network": network,
        "profile": profile, "pocCommit": _identity(poc_commit),
        "pocTree": _identity(poc_tree), "companionCommit": _identity(companion_commit),
        "companionTree": _identity(companion_tree),
    }
    _exclusive(root / "input" / "launch.json", _json(launch))


def publish_request(root: Path, *, request: bytes, frames: list[str],
                    pairing_sha256: str, expected_review: dict[str, Any]) -> None:
    launch = _read_json(root / "input" / "launch.json", 16 * 1024)
    pairing = _read_json(root / "output" / "pairing-ready.json", 16 * 1024)
    if pairing.get("schema") != "seal.current-shared-pairing-ready.v1" \
            or pairing.get("namespace") != launch["namespace"] \
            or pairing.get("runId") != launch["runId"] \
            or pairing.get("network") != launch["network"] \
            or pairing.get("profile") != launch["profile"] \
            or pairing.get("pairingSha256") != pairing_sha256 \
            or not HEX64.fullmatch(pairing_sha256):
        raise ValueError("pairing publication mismatch")
    if not 1 <= len(request) <= 64 * 1024 or not 1 <= len(frames) <= 128 \
            or any(not frame.startswith("ur:bytes/") for frame in frames):
        raise ValueError("invalid current request")
    _validate_expected_review(expected_review, launch["network"], launch["profile"])
    expected_review_bytes = _json(expected_review)
    frame_document = {
        "schema": "seal.current-shared-request-frames.v1", "syntheticOnly": True,
        "namespace": launch["namespace"], "frames": frames,
    }
    frame_bytes = _json(frame_document)
    handoff = {
        **launch,
        "schema": "seal.current-shared-app-handoff.v1",
        "pairingSha256": pairing_sha256,
        "requestBytes": len(request), "requestSha256": _digest(request),
        "framesBytes": len(frame_bytes), "framesSha256": _digest(frame_bytes),
        "frameCount": len(frames), "urType": "bytes",
        "fragmentBytes": 200, "intervalMs": 200,
        "expectedReview": expected_review,
        "expectedReviewSha256": _digest(expected_review_bytes),
    }
    handoff_bytes = _json(handoff)
    input_dir = root / "input"
    _require_absent([input_dir / name for name in (
        "request.cbor", "request-frames.json", "handoff.json", "request-ready.json")])
    _exclusive(input_dir / "request.cbor", request)
    _exclusive(input_dir / "request-frames.json", frame_bytes)
    _exclusive(input_dir / "handoff.json", handoff_bytes)
    _exclusive(input_dir / "request-ready.json", _json({
        "schema": "seal.current-shared-request-ready.v1",
        "namespace": launch["namespace"], "runId": launch["runId"],
        "handoffSha256": _digest(handoff_bytes),
    }))


def publish_ui_oracle(app_root: Path, ui_runner_root: Path) -> None:
    marker = _read_json(ui_runner_root / "runner-launch.json", 4096)
    handoff_bytes = _read_bounded_regular(app_root / "input" / "handoff.json", 192 * 1024)
    ready_bytes = _read_bounded_regular(app_root / "input" / "request-ready.json", 4096)
    handoff = json.loads(handoff_bytes)
    ready = json.loads(ready_bytes)
    if not isinstance(handoff, dict) or not isinstance(ready, dict) \
            or set(marker) != {"schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                               "pocCommit", "pocTree", "companionCommit", "companionTree"} \
            or marker.get("schema") != "seal.current-shared-ui-runner.v1" \
            or marker.get("syntheticOnly") is not True \
            or handoff.get("schema") != "seal.current-shared-app-handoff.v1" \
            or handoff.get("namespace") != marker.get("namespace") \
            or handoff.get("runId") != marker.get("runId") \
            or any(handoff.get(key) != marker.get(key) for key in (
                "network", "profile", "pocCommit", "pocTree", "companionCommit", "companionTree")) \
            or ready != {"schema": "seal.current-shared-request-ready.v1",
                         "namespace": marker.get("namespace"), "runId": marker.get("runId"),
                         "handoffSha256": _digest(handoff_bytes)}:
        raise ValueError("UI oracle does not match current request handoff")
    targets = [ui_runner_root / "handoff.json", ui_runner_root / "request-ready.json"]
    _require_absent(targets)
    _exclusive(targets[0], handoff_bytes)
    _exclusive(targets[1], ready_bytes)


def load_ui_capture(ui_runner_root: Path, phase: str) -> dict[str, Any]:
    if phase not in {"pairing", "response"}:
        raise ValueError("invalid capture phase")
    marker = _read_json(ui_runner_root / "runner-launch.json", 4096)
    phase_root = ui_runner_root / "captures" / phase
    _require_directory(phase_root)
    ready = _read_json(phase_root / "capture-ready.json", 4096)
    receipt_bytes = _read_bounded_regular(phase_root / "capture.json", 128 * 1024)
    receipt = json.loads(receipt_bytes)
    if not isinstance(receipt, dict):
        raise ValueError("invalid capture receipt")
    source_fields = ("namespace", "runId", "network", "profile", "pocCommit", "pocTree",
                     "companionCommit", "companionTree")
    frames = receipt.get("orderedFrames")
    frame_count = receipt.get("frameCount")
    expected_files = {"capture.json", "capture-ready.json"}
    if isinstance(frame_count, int) and 1 <= frame_count <= 12:
        expected_files.update(f"frame-{index:03d}.png" for index in range(1, frame_count + 1))
    if set(marker) != {"schema", "syntheticOnly", *source_fields} \
            or marker.get("schema") != "seal.current-shared-ui-runner.v1" \
            or marker.get("syntheticOnly") is not True \
            or not HEX32.fullmatch(marker.get("namespace", "")) \
            or not HEX64.fullmatch(marker.get("runId", "")) \
            or marker.get("network") not in {"mainnet", "testnet"} \
            or marker.get("profile") not in CURRENT_SHARED_PROFILES \
            or any(not HEX40_OR_64.fullmatch(marker.get(key, "")) for key in (
                "pocCommit", "pocTree", "companionCommit", "companionTree")) \
            or set(path.name for path in phase_root.iterdir()) != expected_files \
            or set(ready) != {"schema", "syntheticOnly", "namespace", "runId", "phase",
                              "frameCount", "captureSha256"} \
            or ready.get("schema") != "seal.current-shared-ui-capture-ready.v1" \
            or ready.get("syntheticOnly") is not True \
            or ready.get("captureSha256") != _digest(receipt_bytes) \
            or set(receipt) != {"schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                                "pocCommit", "pocTree", "companionCommit", "companionTree",
                                "phase", "frameCount", "orderedFrames"} \
            or receipt.get("schema") != "seal.current-shared-ui-capture.v1" \
            or receipt.get("syntheticOnly") is not True \
            or any(receipt.get(key) != marker.get(key) for key in source_fields) \
            or ready.get("namespace") != marker.get("namespace") \
            or ready.get("runId") != marker.get("runId") \
            or ready.get("phase") != phase or receipt.get("phase") != phase \
            or ready.get("frameCount") != frame_count \
            or not isinstance(frames, list) or len(frames) != frame_count:
        raise ValueError("capture publication mismatch")
    pixels: list[bytes] = []
    for index, frame in enumerate(frames):
        file = f"frame-{index + 1:03d}.png"
        if not isinstance(frame, dict) \
                or set(frame) != {"index", "file", "pngBytes", "pngSha256"} \
                or frame.get("index") != index or frame.get("file") != file \
                or not isinstance(frame.get("pngBytes"), int) \
                or not isinstance(frame.get("pngSha256"), str) \
                or not HEX64.fullmatch(frame["pngSha256"]):
            raise ValueError("invalid ordered capture frame")
        png = _read_bounded_regular(phase_root / file, 16 * 1024 * 1024)
        if not png.startswith(b"\x89PNG\r\n\x1a\n") \
                or len(png) != frame["pngBytes"] or _digest(png) != frame["pngSha256"]:
            raise ValueError("captured PNG mismatch")
        pixels.append(png)
    return {"receipt": receipt, "receiptSha256": _digest(receipt_bytes), "frames": pixels}


def _require_directory(path: Path) -> None:
    value = path.lstat()
    if not stat.S_ISDIR(value.st_mode) or value.st_nlink < 1:
        raise ValueError("unsafe capture directory")


def publish_response_consumed(root: Path, *, native_receipt_path: Path,
                              expected_operation_id: str,
                              ui_runner_root: Path) -> None:
    """Bind the production receipt to the separately verified pixel witness.

    Native progress exports status/counters, not decoded bytes. The response
    digest comes from Root's pixel/SDK witness; it is not a native digest or a
    barrier before proof. This publication only permits the Vault UI to exit.
    """
    launch = _read_json(root / "input" / "launch.json", 16 * 1024)
    handoff = _read_json(root / "input" / "handoff.json", 192 * 1024)
    response = _read_json(root / "output" / "response-ready.json", 16 * 1024)
    evidence = _read_json(root / "output" / "evidence.json", 512 * 1024)
    receipt_bytes = _read_bounded_regular(native_receipt_path, 128 * 1024)
    receipt = json.loads(receipt_bytes)
    source_fields = {"namespace", "runId", "network", "profile", "pocCommit",
                     "pocTree", "companionCommit", "companionTree"}
    fields = {"schema", "syntheticOnly", *source_fields, "operationId",
              "requestSha256", "responseSha256", "responseDigestSource",
              "captureReceiptSha256", "frameCount", "orderedFrames",
              "nativeStatus", "uniqueFragments", "expectedFragments",
              "responseCalls", "checkpointCallsAtReceipt", "scannerRetired",
              "receiptReminderObserved"}
    if not isinstance(receipt, dict) or set(receipt) != fields \
            or receipt.get("schema") != "vizor.current-shared-native-response-received.v1" \
            or receipt.get("syntheticOnly") is not True \
            or any(receipt.get(key) != launch[key] for key in source_fields) \
            or not isinstance(expected_operation_id, str) \
            or not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", expected_operation_id) \
            or receipt.get("operationId") != expected_operation_id \
            or receipt.get("nativeStatus") != "received" \
            or receipt.get("responseDigestSource") != "root-pixel-sdk" \
            or any(type(receipt[key]) is not int or receipt[key] != 0 for key in (
                "uniqueFragments", "expectedFragments", "checkpointCallsAtReceipt")) \
            or type(receipt.get("responseCalls")) is not int \
            or not 1 <= receipt["responseCalls"] <= 256 \
            or receipt.get("scannerRetired") is not True \
            or receipt.get("receiptReminderObserved") is not True:
        raise ValueError("invalid production response receipt")
    native_response = evidence.get("response")
    matrices = native_response.get("matrices") if isinstance(native_response, dict) else None
    ordered = receipt.get("orderedFrames")
    capture = load_ui_capture(ui_runner_root, "response")
    capture_frames = capture["receipt"]["orderedFrames"]
    if not isinstance(matrices, list) or not isinstance(ordered, list) \
            or any(not isinstance(item, dict)
                   or set(item) != {"index", "pngSha256", "matrixSha256"}
                   or type(item["index"]) is not int for item in ordered):
        raise ValueError("missing native or decoded frame evidence")
    native_hashes = [item.get("modulesSha256") for item in matrices if isinstance(item, dict)]
    receipt_matrix_hashes = [item["matrixSha256"] for item in ordered]
    png_hashes = [item["pngSha256"] for item in ordered]
    indices = [item["index"] for item in ordered]
    response_hash = response.get("responseSha256")
    if response.get("schema") != "seal.current-shared-response-ready.v1" \
            or response.get("namespace") != launch["namespace"] \
            or response.get("runId") != launch["runId"] \
            or not isinstance(response_hash, str) or not HEX64.fullmatch(response_hash) \
            or native_response.get("sha256") != response_hash \
            or native_response.get("frameCount") != response.get("frameCount") \
            or receipt["requestSha256"] != handoff["requestSha256"] \
            or not isinstance(receipt["requestSha256"], str) \
            or not HEX64.fullmatch(receipt["requestSha256"]) \
            or receipt["responseSha256"] != response_hash \
            or receipt["captureReceiptSha256"] != capture["receiptSha256"] \
            or type(receipt["frameCount"]) is not int \
            or not 1 <= receipt["frameCount"] <= 12 \
            or receipt["frameCount"] != response.get("frameCount") \
            or len(ordered) != response.get("frameCount") \
            or indices != list(range(len(ordered))) \
            or png_hashes != [item["pngSha256"] for item in capture_frames] \
            or native_hashes != receipt_matrix_hashes \
            or any(not isinstance(value, str) or not HEX64.fullmatch(value)
                   for value in native_hashes + png_hashes):
        raise ValueError("production receipt does not match native publication and pixel witness")
    value = {
        "schema": "seal.current-shared-response-consumed.v2", "syntheticOnly": True,
        "namespace": launch["namespace"], "runId": launch["runId"],
        "operationId": expected_operation_id,
        "requestSha256": handoff["requestSha256"],
        "responseSha256": response_hash,
        "nativeReceiptSha256": _digest(receipt_bytes),
        "responseDigestSource": "root-pixel-sdk",
        "captureReceiptSha256": capture["receiptSha256"],
        "orderedFramePngSha256": png_hashes,
        "orderedMatrixSha256": native_hashes,
        "frameCount": response["frameCount"],
        "companionCommit": launch["companionCommit"],
        "companionTree": launch["companionTree"],
    }
    input_dir = root / "input"
    targets = [input_dir / "native-response-received.json", input_dir / "response-consumed.json"]
    _require_absent(targets)
    _exclusive(targets[0], receipt_bytes)
    _exclusive(targets[1], _json(value))


def _validate_expected_review(value: dict[str, Any], network: str, profile: str) -> None:
    if set(value) != {"schema", "case", "network", "binding", "review", "display"} \
            or value.get("schema") != "seal.current-core-expected-review.v1" \
            or value.get("case") != profile or profile not in CURRENT_SHARED_PROFILES \
            or value.get("network") != network:
        raise ValueError("invalid expected review")
    binding = value.get("binding")
    review = value.get("review")
    display = value.get("display")
    binding_fields = {"requestId", "requestDigest", "accountCommitment",
                      "reviewHash", "effectHash", "shieldedSighash"}
    display_fields = {"accountIndex", "accountName", "intent", "amountZat",
                      "externalPaymentZat", "feeZat", "externalDebitZat",
                      "payments", "ownedOutputs"}
    if not isinstance(binding, dict) or set(binding) != binding_fields \
            or any(not isinstance(item, str) or not HEX64.fullmatch(item)
                   for item in binding.values()) \
            or not isinstance(review, dict) or type(review.get("schema_version")) is not int \
            or review.get("schema_version") != 2 \
            or review.get("network") != network \
            or not isinstance(display, dict) or set(display) != display_fields \
            or type(display.get("accountIndex")) is not int or display.get("accountIndex") != 0 \
            or any(type(display.get(field)) is not int or display[field] < 0
                   for field in ("amountZat", "externalPaymentZat", "feeZat",
                                 "externalDebitZat")) \
            or display.get("accountName") != "Account 0" \
            or display.get("intent") not in {"payment", "immediate_migration"}:
        raise ValueError("invalid expected review")
    outputs = review.get("outputs")
    if not isinstance(outputs, list):
        raise ValueError("invalid expected review")
    display_outputs = [display.get("payments"), display.get("ownedOutputs")]
    output_fields = {"outputIndex", "role", "amountZat", "address", "pool"}
    if any(not isinstance(items, list) for items in display_outputs) \
            or any(not isinstance(item, dict) or set(item) != output_fields
                   or type(item.get("outputIndex")) is not int or item["outputIndex"] < 0
                   or type(item.get("amountZat")) is not int or item["amountZat"] < 0
                   or any(not isinstance(item.get(field), str) or not item[field]
                          for field in ("role", "address", "pool"))
                   for items in display_outputs for item in items):
        raise ValueError("invalid expected review")
    def displayed(index: int, item: dict[str, Any]) -> dict[str, Any]:
        return {"outputIndex": index, "role": item.get("role"),
                "amountZat": item.get("amount_zat"), "address": item.get("address"),
                "pool": item.get("pool")}
    if any(not isinstance(item, dict) or type(item.get("amount_zat")) is not int
           or item["amount_zat"] < 0 or not isinstance(item.get("role"), str)
           or not isinstance(item.get("address"), str) or not item["address"]
           or not isinstance(item.get("pool"), str) or not item["pool"]
           for item in outputs):
        raise ValueError("invalid expected review")
    payments = [displayed(index, item) for index, item in enumerate(outputs)
                if item["role"] != "owned_internal"]
    owned = [displayed(index, item) for index, item in enumerate(outputs)
             if item["role"] == "owned_internal"]
    if display.get("payments") != payments or display.get("ownedOutputs") != owned \
            or review.get("external_payment_zat") != display["externalPaymentZat"] \
            or review.get("fee_zat") != display["feeZat"] \
            or review.get("external_debit_zat") != display["externalDebitZat"]:
        raise ValueError("expected display does not match native review")
    payment_total = sum(item["amountZat"] for item in payments)
    owned_total = sum(item["amountZat"] for item in owned)
    non_owned_total = sum(item["amountZat"] for item in payments
                          if item["role"] != "owned_external_payment")
    fee = display["feeZat"]
    debit = display["externalDebitZat"]
    if profile in {"ordinary", "ordinary-four-change", "ordinary-public-sapling"}:
        valid = (display["intent"] == "payment" and non_owned_total > 0
                 and display["amountZat"] == payment_total
                 and display["externalPaymentZat"] == non_owned_total
                 and debit == display["externalPaymentZat"] + fee)
    elif profile == "self":
        valid = (display["intent"] == "payment" and non_owned_total == 0
                 and any(item["role"] == "owned_external_payment" for item in payments)
                 and display["amountZat"] == payment_total
                 and display["externalPaymentZat"] == payment_total and debit == fee)
    elif profile == "maximum":
        valid = (display["intent"] == "payment" and non_owned_total > 0
                 and owned_total == 0 and display["amountZat"] == payment_total
                 and display["externalPaymentZat"] == non_owned_total
                 and debit == display["externalPaymentZat"] + fee)
    else:
        inputs = review.get("inputs")
        required = [item for item in inputs or [] if isinstance(item, dict)
                    and item.get("authorization") == "required"]
        valid = (display["intent"] == "immediate_migration" and payments == []
                 and len(owned) == 1 and owned[0]["pool"] == "ironwood"
                 and display["amountZat"] == owned[0]["amountZat"]
                 and display["externalPaymentZat"] == 0 and debit == fee
                 and bool(required) and all(item.get("pool") == "orchard"
                                            and type(item.get("value_zat")) is int
                                            and item["value_zat"] > 0 for item in required))
    if not valid:
        raise ValueError("expected review does not match selected profile")
    if profile == "ordinary-four-change":
        _validate_ordinary_four_change(review, display)
    elif profile == "ordinary-public-sapling":
        _validate_ordinary_public_sapling(review, display)


def _validate_ordinary_public_sapling(
        review: dict[str, Any], display: dict[str, Any]) -> None:
    inputs = review.get("inputs")
    outputs = review.get("outputs")
    signatures = review.get("required_signatures")
    integer_fields = (
        "transaction_version", "fee_zat", "external_payment_zat",
        "external_debit_zat",
    )
    if any(type(review.get(field)) is not int or review[field] < 0
           for field in integer_fields) \
            or review["transaction_version"] == 0 \
            or not isinstance(inputs, list) or not isinstance(outputs, list) \
            or not isinstance(signatures, list):
        raise ValueError("ordinary public Sapling review has invalid typed fields")

    required_locations: list[tuple[str, int]] = []
    for item in inputs:
        if not isinstance(item, dict) \
                or not isinstance(item.get("pool"), str) or not item["pool"] \
                or type(item.get("action_index")) is not int \
                or item["action_index"] < 0 \
                or type(item.get("value_zat")) is not int or item["value_zat"] < 0 \
                or item.get("authorization") not in {
                    "required", "preauthorized_dummy",
                }:
            raise ValueError("ordinary public Sapling review has an invalid input")
        if item["authorization"] == "required":
            required_locations.append((item["pool"], item["action_index"]))

    signature_locations: list[tuple[str, int]] = []
    for item in signatures:
        if not isinstance(item, dict) or set(item) != {"pool", "action_index"} \
                or not isinstance(item.get("pool"), str) or not item["pool"] \
                or type(item.get("action_index")) is not int \
                or item["action_index"] < 0:
            raise ValueError(
                "ordinary public Sapling review has an invalid signature location")
        signature_locations.append((item["pool"], item["action_index"]))
    if not required_locations \
            or len(required_locations) != len(set(required_locations)) \
            or len(signature_locations) != len(set(signature_locations)) \
            or sorted(required_locations) != sorted(signature_locations):
        raise ValueError(
            "ordinary public Sapling review changed its required signature set")

    payments = [item for item in outputs if item.get("role") == "external_payment"]
    changes = [item for item in outputs if item.get("role") == "owned_internal"]
    if len(outputs) != 2 or len(payments) != 1 or len(changes) != 1 \
            or any(item.get("role") not in {"external_payment", "owned_internal"}
                   for item in outputs) \
            or payments[0].get("pool") != "sapling" \
            or payments[0].get("address_kind") != "sapling" \
            or payments[0].get("receiver_kind") != "sapling" \
            or changes[0].get("pool") != "ironwood" \
            or type(payments[0].get("amount_zat")) is not int \
            or payments[0]["amount_zat"] <= 0 \
            or type(changes[0].get("amount_zat")) is not int \
            or changes[0]["amount_zat"] <= 0 \
            or display.get("payments") != [{
                "outputIndex": outputs.index(payments[0]),
                "role": payments[0]["role"],
                "amountZat": payments[0]["amount_zat"],
                "address": payments[0]["address"],
                "pool": payments[0]["pool"],
            }] \
            or display.get("ownedOutputs") != [{
                "outputIndex": outputs.index(changes[0]),
                "role": changes[0]["role"],
                "amountZat": changes[0]["amount_zat"],
                "address": changes[0]["address"],
                "pool": changes[0]["pool"],
            }]:
        raise ValueError("ordinary public Sapling review changed its output shape")


def _validate_ordinary_four_change(review: dict[str, Any], display: dict[str, Any]) -> None:
    inputs = review.get("inputs")
    outputs = review.get("outputs")
    signatures = review.get("required_signatures")
    if review.get("transaction_version") != 6 \
            or review.get("scope") != {"kind": "single"} \
            or review.get("fee_zat") != 25_000 \
            or review.get("conventional_fee_zat") != 25_000 \
            or review.get("fee_overpay_zat") != 0 \
            or review.get("external_payment_zat") != 10_000 \
            or review.get("external_debit_zat") != 35_000 \
            or not isinstance(inputs, list) or not isinstance(outputs, list) \
            or not isinstance(signatures, list):
        raise ValueError("ordinary four-change review has another transaction shape")

    input_locations: list[tuple[str, int]] = []
    input_sum = 0
    positive_required = 0
    for item in inputs:
        if not isinstance(item, dict) or item.get("pool") != "ironwood" \
                or type(item.get("action_index")) is not int \
                or type(item.get("value_zat")) is not int or item["value_zat"] < 0 \
                or item.get("authorization") not in {"required", "preauthorized_dummy"}:
            raise ValueError("ordinary four-change review has an invalid input")
        input_sum += item["value_zat"]
        if item["authorization"] == "required":
            input_locations.append((item["pool"], item["action_index"]))
            if item["value_zat"] > 0:
                positive_required += 1
                if item["value_zat"] != 100_000_000:
                    raise ValueError("ordinary four-change review changed its positive input")
        elif item["value_zat"] != 0:
            raise ValueError("ordinary four-change review promoted a dummy input")

    signature_locations: list[tuple[str, int]] = []
    for item in signatures:
        if not isinstance(item, dict) or set(item) != {"pool", "action_index"} \
                or item.get("pool") != "ironwood" \
                or type(item.get("action_index")) is not int:
            raise ValueError("ordinary four-change review has an invalid signature location")
        signature_locations.append((item["pool"], item["action_index"]))
    if input_sum != 100_000_000 or positive_required != 1 \
            or sorted(input_locations) != sorted(signature_locations):
        raise ValueError("ordinary four-change review changed its required signature set")

    payments = [item for item in outputs if item.get("role") == "external_payment"]
    changes = [item for item in outputs if item.get("role") == "owned_internal"]
    if len(outputs) != 5 or len(payments) != 1 or len(changes) != 4 \
            or any(item.get("role") not in {"external_payment", "owned_internal"}
                   for item in outputs) \
            or payments[0].get("amount_zat") != 10_000 \
            or payments[0].get("pool") != "ironwood" \
            or payments[0].get("receiver_kind") != "orchard" \
            or payments[0].get("memo_kind") != "empty" \
            or any(item.get("amount_zat") != 24_991_250
                   or item.get("pool") != "ironwood"
                   or item.get("memo_kind") != "empty" for item in changes) \
            or sum(item["amount_zat"] for item in outputs) != 99_975_000 \
            or len(display.get("payments", [])) != 1 \
            or len(display.get("ownedOutputs", [])) != 4:
        raise ValueError("ordinary four-change review changed its output roles")
