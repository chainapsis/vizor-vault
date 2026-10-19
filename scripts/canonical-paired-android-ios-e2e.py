#!/usr/bin/env python3
"""Orchestrate the canonical Android Vault / iOS Companion app handoff.

This excluded host lane consumes already-built and already-installed artifacts.
It neither builds, installs, funds, nor reconstructs a signing request.  The
Companion's native request bytes and both applications' displayed QR pixels are
the authorities for the handoff.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import plistlib
import posixpath
import re
import shlex
import stat
import subprocess
import sys
import time
from typing import Callable, Iterable, Sequence


# Source-only contract reference used while this harness was authored. Runtime
# pins are always explicit because the checked integrated candidate can advance.
OBSERVER_REFERENCE_COMMIT = "9e8f4dec12fd6260c536cb5f6ffe8cf88406a6ee"
OBSERVER_REFERENCE_TREE = "6eda08df55a5cd517b751f7e11a32c69385a915d"
VAULT_PACKAGE = "com.chainapsis.seal.e2e"
VAULT_TEST_PACKAGE = VAULT_PACKAGE + ".test"
VAULT_INSTRUMENTATION = (
    VAULT_TEST_PACKAGE + "/com.chainapsis.seal.RecoveryInstrumentation"
)
COMPANION_BUNDLE = "com.keplr.vizor"
MAX_JSON = 512 * 1024
MAX_CBOR = 64 * 1024
MAX_PAIRING = 2048
MAX_PNG = 16 * 1024 * 1024
PIXEL_SECONDS = 20.0
HEX_32 = re.compile(r"^[0-9a-f]{32}$")
HEX_64 = re.compile(r"^[0-9a-f]{64}$")
GIT_OBJECT = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
IOS_UDID = re.compile(r"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$")
ANDROID_SERIAL = re.compile(r"^emulator-[0-9]+$")
MULTIPART = re.compile(r"^ur:bytes/([1-9][0-9]*)-([1-9][0-9]*)/([a-z]+)$")
SINGLE = re.compile(r"^ur:bytes/([a-z]+)$")


class ContractError(RuntimeError):
    pass


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def sha256_path(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def bundle_identity(root: Path) -> dict:
    """Hash the complete app-bundle inventory, file bytes, and symlink targets."""
    root = root.resolve()
    if not root.is_dir():
        raise ContractError("application bundle is not a directory")
    entries: list[tuple[str, str, str, int]] = []
    total_bytes = 0
    for directory, names, files in os.walk(root, topdown=True, followlinks=False):
        names.sort()
        files.sort()
        base = Path(directory)
        for name in names + files:
            path = base / name
            relative = path.relative_to(root).as_posix()
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                target = os.readlink(path)
                resolved = (path.parent / target).resolve()
                if os.path.isabs(target) or not resolved.is_relative_to(root):
                    raise ContractError("application bundle symlink escaped the bundle")
                entries.append((relative, "symlink", target, len(target.encode())))
            elif stat.S_ISREG(info.st_mode):
                digest = sha256_path(path)
                entries.append((relative, "file", digest, info.st_size))
                total_bytes += info.st_size
            elif stat.S_ISDIR(info.st_mode):
                entries.append((relative, "directory", "", 0))
            else:
                raise ContractError("application bundle contains a special file")
    encoded = canonical_json(entries)
    return {
        "sha256": sha256_bytes(encoded),
        "entries": len(entries),
        "fileBytes": total_bytes,
    }


def canonical_json(value: object) -> bytes:
    return (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode()


def persist_response_receipts(
    output: Path, response_ready_raw: bytes, response_pixels_raw: bytes,
) -> dict[str, str]:
    """Preserve the Android authority and separately identify host pixel QA."""
    atomic_write(output / "response-ready.json", response_ready_raw)
    return {
        "captureReceiptSha256": sha256_bytes(response_ready_raw),
        "responseReadySha256": sha256_bytes(response_ready_raw),
        "responsePixelSha256": sha256_bytes(response_pixels_raw),
    }


@dataclass(frozen=True)
class SourcePins:
    namespace: str
    run_id: str
    network: str
    vault_commit: str
    vault_tree: str
    companion_commit: str
    companion_tree: str

    def __post_init__(self) -> None:
        if not HEX_32.fullmatch(self.namespace):
            raise ContractError("namespace must be 32 lowercase hexadecimal characters")
        if not HEX_64.fullmatch(self.run_id):
            raise ContractError("run ID must be 64 lowercase hexadecimal characters")
        if self.network not in {"mainnet", "testnet"}:
            raise ContractError("network must be mainnet or testnet")
        if not all(
            GIT_OBJECT.fullmatch(value)
            for value in (
                self.vault_commit,
                self.vault_tree,
                self.companion_commit,
                self.companion_tree,
            )
        ):
            raise ContractError("source pins must be full lowercase Git object IDs")

    def companion_header(self, schema: str) -> dict:
        return {
            "schema": schema,
            "syntheticOnly": True,
            "namespace": self.namespace,
            "runId": self.run_id,
            "network": self.network,
            "vaultCommit": self.vault_commit,
            "vaultTree": self.vault_tree,
            "companionCommit": self.companion_commit,
            "companionTree": self.companion_tree,
        }

    def vault_header(self, schema: str, include_run: bool = False) -> dict:
        value = {
            "schema": schema,
            "syntheticOnly": True,
            "namespace": self.namespace,
            "network": self.network,
            "vaultCommit": self.vault_commit,
            "vaultTree": self.vault_tree,
            "companionCommit": self.companion_commit,
            "companionTree": self.companion_tree,
        }
        if include_run:
            value["runId"] = self.run_id
        return value


def require_closed(value: dict, expected: dict, fields: Iterable[str], label: str) -> None:
    field_set = set(fields)
    if set(value) != set(expected) | field_set:
        raise ContractError(f"{label} has an open or incomplete field set")
    for key, item in expected.items():
        observed = value.get(key)
        if (type(item) is bool and observed is not item) or (
            type(item) is not bool and observed != item
        ):
            raise ContractError(f"{label} has the wrong source identity")


def require_sha(value: object, label: str) -> str:
    if not isinstance(value, str) or not HEX_64.fullmatch(value):
        raise ContractError(f"{label} is not a SHA-256 digest")
    return value


def require_int(value: object, low: int, high: int, label: str) -> int:
    if type(value) is not int or not low <= value <= high:
        raise ContractError(f"{label} is outside its closed range")
    return value


def require_exact_int(value: object, expected: int, label: str) -> int:
    if type(value) is not int or value != expected:
        raise ContractError(f"{label} changed")
    return value


def request_pixel_budget(frame_count: int) -> float:
    require_int(frame_count, 1, 128, "request frame count")
    # Current widgets rotate at 200 ms. Cover the remainder of one cycle, one
    # complete cycle, and decoder startup, while staying below the peer's 120 s
    # request handoff wait.
    return min(90.0, max(20.0, frame_count * 0.4 + 5.0))


def validate_android_runtime(
    qemu: str, avd_reply: str, expected_avd: str, airplane_mode: str
) -> None:
    if qemu.strip() != "1":
        raise ContractError("selected Android target is not an emulator")
    names = [line.strip() for line in avd_reply.splitlines() if line.strip() and line.strip() != "OK"]
    if names != [expected_avd]:
        raise ContractError("selected Android emulator has the wrong AVD identity")
    if airplane_mode.strip() != "1":
        raise ContractError("selected Android emulator is not in airplane mode")


def require_string(value: object, maximum: int, label: str) -> str:
    if not isinstance(value, str) or not value or len(value) > maximum:
        raise ContractError(f"{label} is missing or oversized")
    return value


def _snapshot(info: os.stat_result) -> tuple[int, int, int, int, int, int, int]:
    return (
        info.st_dev, info.st_ino, info.st_mode, info.st_nlink, info.st_size,
        info.st_mtime_ns, info.st_ctime_ns,
    )


def stable_read(path: Path, maximum: int, *, minimum_mtime_ns: int | None = None) -> bytes:
    def read_once() -> tuple[bytes, os.stat_result]:
        try:
            descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        except OSError as error:
            raise ContractError(f"bounded artifact is unavailable: {path}") from error
        try:
            before = os.fstat(descriptor)
            if (
                not stat.S_ISREG(before.st_mode)
                or before.st_nlink != 1
                or not 0 < before.st_size <= maximum
                or (minimum_mtime_ns is not None and before.st_mtime_ns < minimum_mtime_ns)
            ):
                raise ContractError(f"artifact is stale, linked, or outside bounds: {path}")
            chunks: list[bytes] = []
            length = 0
            while length <= maximum:
                block = os.read(descriptor, min(65536, maximum + 1 - length))
                if not block:
                    break
                chunks.append(block)
                length += len(block)
            data = b"".join(chunks)
            after = os.fstat(descriptor)
            try:
                path_info = os.stat(path, follow_symlinks=False)
            except OSError as error:
                raise ContractError(f"artifact disappeared while read: {path}") from error
            if (
                len(data) != before.st_size
                or _snapshot(before) != _snapshot(after)
                or _snapshot(after) != _snapshot(path_info)
            ):
                raise ContractError(f"artifact changed while read: {path}")
            return data, after
        finally:
            os.close(descriptor)

    data, first = read_once()
    second, final = read_once()
    if data != second or _snapshot(first) != _snapshot(final):
        raise ContractError(f"artifact changed between stable reads: {path}")
    return data


def stable_json(path: Path, maximum: int = MAX_JSON, **kwargs) -> tuple[dict, bytes]:
    raw = stable_read(path, maximum, **kwargs)
    try:
        value = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ContractError(f"invalid JSON artifact: {path}") from error
    if not isinstance(value, dict):
        raise ContractError(f"JSON artifact is not an object: {path}")
    return value, raw


def atomic_write(path: Path, data: bytes) -> bytes:
    if path.exists() or path.is_symlink():
        raise ContractError(f"refusing to replace handoff artifact: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".pending")
    if temporary.exists() or temporary.is_symlink():
        raise ContractError(f"stale pending handoff artifact: {temporary}")
    with temporary.open("xb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, path)
    return data


def atomic_json(path: Path, value: dict) -> bytes:
    return atomic_write(path, canonical_json(value))


def parse_frame(frame: object) -> tuple[int, int]:
    if not isinstance(frame, str) or not 0 < len(frame) <= 4096:
        raise ContractError("QR frame is missing or oversized")
    multipart = MULTIPART.fullmatch(frame)
    if multipart:
        ordinal, count = int(multipart.group(1)), int(multipart.group(2))
        if not 1 <= ordinal <= count <= 128:
            raise ContractError("multipart QR ordinal is outside bounds")
        return ordinal, count
    if SINGLE.fullmatch(frame):
        return 1, 1
    raise ContractError("QR frame is not a bounded ur:bytes frame")


def validate_cycle(frames: object) -> list[str]:
    if not isinstance(frames, list) or not 1 <= len(frames) <= 128:
        raise ContractError("QR cycle has an invalid frame count")
    result: list[str] = []
    for index, frame in enumerate(frames, 1):
        ordinal, count = parse_frame(frame)
        if ordinal != index or count != len(frames):
            raise ContractError("QR cycle is incomplete, duplicated, or reordered")
        result.append(frame)
    if len(set(result)) != len(result):
        raise ContractError("QR cycle contains a duplicate frame")
    return result


class CycleCollector:
    """Collect stable primary frames by ordinal across repeated display cycles."""

    def __init__(self, expected: Sequence[str] | None = None):
        self.expected = validate_cycle(list(expected)) if expected is not None else None
        self.frames: list[str] = []
        self.count: int | None = len(self.expected) if self.expected else None
        self._by_ordinal: dict[int, str] = {}

    def observe(self, frame: str) -> bool:
        ordinal, count = parse_frame(frame)
        if self.count is not None and count != self.count:
            raise ContractError("displayed QR frame count changed")
        self.count = count
        if self.expected is not None:
            if frame != self.expected[ordinal - 1]:
                raise ContractError("displayed QR frame differs from the exported ordinal")
        previous = self._by_ordinal.get(ordinal)
        if previous is not None and previous != frame:
            raise ContractError("displayed QR ordinal changed across repeated cycles")
        self._by_ordinal[ordinal] = frame
        if len(self._by_ordinal) == self.count:
            self.frames = [self._by_ordinal[index] for index in range(1, self.count + 1)]
            validate_cycle(self.frames)
            if self.expected is not None and self.frames != self.expected:
                raise ContractError("displayed QR cycle differs from the exported cycle")
            return True
        return False


def frame_cycle_sha(frames: Sequence[str]) -> str:
    validate_cycle(list(frames))
    return sha256_bytes(("\n".join(frames) + "\n").encode())


def validate_decoder_receipt(value: dict) -> str:
    if set(value) != {"synthetic", "decoder", "width", "height", "frames"}:
        raise ContractError("pixel decoder receipt shape changed")
    if value.get("synthetic") is not True:
        raise ContractError("pixel decoder receipt lost its synthetic marker")
    require_string(value.get("decoder"), 256, "pixel decoder")
    require_int(value.get("width"), 1, 4096, "pixel width")
    require_int(value.get("height"), 1, 4096, "pixel height")
    frames = value.get("frames")
    if not isinstance(frames, list) or len(frames) != 1:
        raise ContractError("pixel decoder did not find exactly one QR")
    parse_frame(frames[0])
    return frames[0]


def validate_transport_receipt(
    value: dict, kind: str, canonical: bytes, frame_count: int
) -> None:
    if set(value) != {"kind", "bytes", "frameCount", "sha256", "verification"}:
        raise ContractError("transport decoder receipt shape changed")
    if (
        value.get("kind") != kind
        or type(value.get("bytes")) is not int
        or value.get("bytes") != len(canonical)
        or type(value.get("frameCount")) is not int
        or value.get("frameCount") != frame_count
        or value.get("sha256") != sha256_bytes(canonical)
        or value.get("verification") != "transport-only"
    ):
        raise ContractError("transport decoder receipt does not bind its canonical bytes")


@dataclass(frozen=True)
class VotingNativeContext:
    """Context supplied to the dedicated native voting calls, not a receipt schema."""

    account_uuid: str
    network: str
    round_id: str
    signing_session_id: str
    bundle_indices: tuple[int, ...]

    def __post_init__(self) -> None:
        require_string(self.account_uuid, 256, "voting account")
        require_string(self.signing_session_id, 256, "voting signing session")
        if self.network not in ("main", "test") or not HEX_64.fullmatch(self.round_id):
            raise ContractError("invalid native voting context")
        if (
            type(self.bundle_indices) is not tuple
            or len(self.bundle_indices) not in (1, 2)
            or any(type(index) is not int or not 0 <= index <= 0xFFFFFFFF
                   for index in self.bundle_indices)
            or tuple(sorted(set(self.bundle_indices))) != self.bundle_indices
        ):
            raise ContractError("invalid ordered voting bundle indices")


@dataclass(frozen=True)
class VotingPreparation:
    context: VotingNativeContext
    owner: str
    message_ids: tuple[str, ...]


def validate_voting_preparation(
    value: dict, context: VotingNativeContext, profile: str,
) -> VotingPreparation:
    """Check the real VaultVotingPreparation API result before artifact adaptation."""
    counts = {"voting-single": 1, "voting-multi": 2}
    if profile not in counts or len(context.bundle_indices) != counts[profile]:
        raise ContractError("voting profile does not match the native producer")
    fields = {
        "requestId", "accountUuid", "network", "roundId", "bundleIndices",
        "messageIds", "expectedSignatureCounts",
    }
    if not isinstance(value, dict) or set(value) != fields:
        raise ContractError("native voting preparation shape changed")
    owner = require_string(value["requestId"], 256, "voting owner")
    indices = value["bundleIndices"]
    message_ids = value["messageIds"]
    signatures = value["expectedSignatureCounts"]
    count = counts[profile]
    if (
        value["accountUuid"] != context.account_uuid
        or value["network"] != context.network
        or value["roundId"] != context.round_id
        or not isinstance(indices, list)
        or any(type(index) is not int for index in indices)
        or tuple(indices) != context.bundle_indices
        or not isinstance(message_ids, list) or len(message_ids) != count
        or any(not isinstance(item, str) or not 0 < len(item) <= 256 for item in message_ids)
        or len(set(message_ids)) != count
        or not isinstance(signatures, list) or len(signatures) != count
        or any(type(item) is not int or item != 1 for item in signatures)
    ):
        raise ContractError("native voting preparation changed its account or ordered members")
    return VotingPreparation(context, owner, tuple(message_ids))


def validate_voting_call(
    prepared: VotingPreparation, context: VotingNativeContext, owner: str,
) -> None:
    if context != prepared.context or owner != prepared.owner:
        raise ContractError("voting native call changed its account, session, round or owner")


def validate_voting_persistence(
    value: dict, prepared: VotingPreparation,
    context: VotingNativeContext, owner: str,
    accepted_response: bytes, displayed_response: bytes,
) -> tuple[int, ...]:
    """Check actual native completion; pixel/source/PCZT verification stay caller gates."""
    validate_voting_call(prepared, context, owner)
    if (
        type(accepted_response) is not bytes
        or type(displayed_response) is not bytes
        or not 0 < len(accepted_response) <= MAX_CBOR
        or accepted_response != displayed_response
    ):
        raise ContractError("voting native acceptance differs from displayed response bytes")
    if not isinstance(value, dict) or set(value) != {"roundId", "persistedBundleIndices"}:
        raise ContractError("native voting completion is not the dedicated persisted result")
    indices = value["persistedBundleIndices"]
    if (
        value["roundId"] != prepared.context.round_id
        or not isinstance(indices, list)
        or any(type(index) is not int for index in indices)
        or tuple(indices) != prepared.context.bundle_indices
    ):
        raise ContractError("native voting completion did not persist every ordered member")
    return tuple(indices)


_VOTING_CONTEXT_FIELDS = {
    "source", "ownerRequestId", "accountUuid", "nativeNetwork", "signingSessionId",
    "roundId", "roundIndex", "bundleIndices", "messageIds", "expectedSignatureCounts",
}


@dataclass(frozen=True)
class VotingNativeExport:
    prepared: VotingPreparation
    request_sha: str
    receipt_sha: str

    def transport_identity(self) -> dict:
        return {
            "owner": self.prepared.owner, "accountUuid": self.prepared.context.account_uuid,
            "requestSha": self.request_sha, "receiptSha": self.receipt_sha,
        }


def _voting_receipt_context(
    value: dict, context: VotingNativeContext, profile: str,
    schema: str, fields: set[str], pins: SourcePins,
) -> VotingPreparation:
    require_closed(value, pins.companion_header(schema), _VOTING_CONTEXT_FIELDS | fields, schema)
    require_exact_int(value["roundIndex"], 0, "voting round index")
    if (
        value["source"] != "companion-native-voting-signing-round"
        or value["signingSessionId"] != context.signing_session_id
        or context.network != ("main" if pins.network == "mainnet" else "test")
    ):
        raise ContractError("voting receipt changed source or native session/network")
    return validate_voting_preparation({
        "requestId": value["ownerRequestId"], "accountUuid": value["accountUuid"],
        "network": value["nativeNetwork"], "roundId": value["roundId"],
        "bundleIndices": value["bundleIndices"], "messageIds": value["messageIds"],
        "expectedSignatureCounts": value["expectedSignatureCounts"],
    }, context, profile)


def validate_native_voting_export(
    value: dict, request: bytes, receipt: bytes, pins: SourcePins,
    context: VotingNativeContext, profile: str,
) -> VotingNativeExport:
    """Check the committed observer shape; actual PCZT/source provenance stays a caller gate."""
    prepared = _voting_receipt_context(
        value, context, profile, "vizor.canonical-native-voting-export.v1",
        {"requestArtifactPath", "requestSha256", "requestBytes"}, pins,
    )
    if type(request) is not bytes or not 0 < len(request) <= MAX_CBOR:
        raise ContractError("native voting request exceeds this paired capture")
    require_exact_int(value["requestBytes"], len(request), "native voting request size")
    if value["requestSha256"] != sha256_bytes(request):
        raise ContractError("native voting export changed request bytes")
    require_string(value["requestArtifactPath"], 4096, "native voting artifact path")
    return VotingNativeExport(prepared, sha256_bytes(request), sha256_bytes(receipt))


def validate_native_voting_completion(
    accepted: dict, completion: dict, accepted_raw: bytes,
    native: VotingNativeExport, response: bytes, pins: SourcePins, profile: str,
) -> tuple[tuple[int, str, str, str], ...]:
    """Validate observer bindings/replay and row format, not cryptography or independent DB state."""
    if type(response) is not bytes or not 0 < len(response) <= MAX_CBOR:
        raise ContractError("accepted voting response exceeds this paired capture")
    for value, schema, fields in (
        (accepted, "vizor.canonical-native-voting-accept.v1", {
            "nativeExportReceiptSha256", "requestSha256", "responseSha256", "responseBytes",
        }),
        (completion, "vizor.canonical-native-voting-completion.v1", {
            "nativeExportReceiptSha256", "requestSha256", "responseSha256",
            "nativeAcceptReceiptSha256", "result", "storedSignatures",
            "repeatedResult", "repeatedStoredSignatures",
        }),
    ):
        prepared = _voting_receipt_context(
            value, native.prepared.context, profile, schema, fields, pins,
        )
        if prepared != native.prepared:
            raise ContractError("native voting completion changed owner or ordered messages")
        if (
            value["nativeExportReceiptSha256"] != native.receipt_sha
            or value["requestSha256"] != native.request_sha
            or value["responseSha256"] != sha256_bytes(response)
        ):
            raise ContractError("native voting completion changed export/request/response bytes")
    require_exact_int(accepted["responseBytes"], len(response), "accepted voting response size")
    if completion["nativeAcceptReceiptSha256"] != sha256_bytes(accepted_raw):
        raise ContractError("native voting completion changed the actual accept receipt")
    for result in (completion["result"], completion["repeatedResult"]):
        validate_voting_persistence(
            result, native.prepared, native.prepared.context, native.prepared.owner,
            response, response,
        )
    rows = completion["storedSignatures"]
    if (
        not isinstance(rows, list) or len(rows) != len(native.prepared.context.bundle_indices)
        or canonical_json(rows) != canonical_json(completion["repeatedStoredSignatures"])
    ):
        raise ContractError("native voting stored rows are partial or changed on repeat")
    records = []
    for index, row in zip(native.prepared.context.bundle_indices, rows):
        if not isinstance(row, dict) or set(row) != {"bundleIndex", "sig", "sighash", "rk"}:
            raise ContractError("native voting stored row shape changed")
        require_exact_int(row["bundleIndex"], index, "stored voting bundle index")
        if not isinstance(row["sig"], str) or not re.fullmatch(r"[a-f0-9]{128}", row["sig"]):
            raise ContractError("stored voting signature is not 64 bytes")
        require_sha(row["sighash"], "stored voting sighash")
        require_sha(row["rk"], "stored voting randomized key")
        records.append((index, row["sig"], row["sighash"], row["rk"]))
    return tuple(records)


def validate_native_export(
    value: dict, raw_request: bytes, raw_receipt: bytes, pins: SourcePins
) -> dict:
    fields = {
        "ownerRequestId", "roundIndex", "requestSha256", "source", "accountUuid",
        "nativeNetwork", "messageIds", "expectedSignatureCounts", "transactionIds",
        "expiryHeight", "proposalId", "requestArtifactPath", "requestBytes",
    }
    require_closed(
        value,
        pins.companion_header("vizor.canonical-native-export.v1"),
        fields,
        "native export",
    )
    owner = require_string(value["ownerRequestId"], 256, "native owner")
    require_exact_int(value["roundIndex"], 0, "native round index")
    if value["source"] != "companion-native-signing-round":
        raise ContractError("native export is not the supported canonical round")
    if value["nativeNetwork"] != ("main" if pins.network == "mainnet" else "test"):
        raise ContractError("native export network changed")
    require_exact_int(value["requestBytes"], len(raw_request), "native request byte count")
    if value["requestSha256"] != sha256_bytes(raw_request):
        raise ContractError("native export does not bind its raw request")
    message_ids = value["messageIds"]
    counts = value["expectedSignatureCounts"]
    txids = value["transactionIds"]
    if (
        not isinstance(message_ids, list) or len(message_ids) != 1
        or not isinstance(counts, list) or len(counts) != 1
        or type(counts[0]) is not int or counts[0] <= 0
        or not isinstance(txids, list) or len(txids) != 1
        or not all(isinstance(item, str) and item for item in message_ids + txids)
    ):
        raise ContractError("native export is not one bounded PCZT round")
    require_string(value["accountUuid"], 256, "account UUID")
    require_int(value["expiryHeight"], 0, 0xFFFFFFFF, "expiry height")
    require_int(value["proposalId"], 0, (1 << 63) - 1, "proposal ID")
    require_string(value["requestArtifactPath"], 4096, "request artifact path")
    return {
        "owner": owner,
        "requestSha": sha256_bytes(raw_request),
        "receiptSha": sha256_bytes(raw_receipt),
        "accountUuid": value["accountUuid"],
    }


def validate_request_export(
    value: dict,
    raw_request: bytes,
    raw_receipt: bytes,
    native: dict,
    pairing_sha: str,
    pins: SourcePins,
    *,
    profile: str = "ordinary",
) -> list[str]:
    if profile == "ordinary":
        schema = "vizor.canonical-request-export.v1"
        source = "companion-native-signing-round"
    elif profile in ("voting-single", "voting-multi"):
        schema = "vizor.canonical-voting-request-export.v1"
        source = "companion-native-voting-signing-round"
    else:
        raise ContractError("unsupported canonical request profile")
    fields = {
        "source", "accountUuid", "ownerRequestId", "roundIndex",
        "nativeExportReceiptSha256", "companionRequestArtifactPath",
        "requestSha256", "requestBytes", "pairingSha256", "fragmentDataBytes",
        "requestFrameCount", "frames", "frameSource", "pixelVerificationOwner",
    }
    require_closed(
        value,
        pins.companion_header(schema),
        fields,
        "request export",
    )
    frames = validate_cycle(value["frames"])
    require_exact_int(value["roundIndex"], 0, "request export round index")
    require_exact_int(value["requestBytes"], len(raw_request), "request export byte count")
    require_exact_int(value["fragmentDataBytes"], 200, "request fragment size")
    require_exact_int(value["requestFrameCount"], len(frames), "request frame count")
    if (
        value["source"] != source
        or value["accountUuid"] != native["accountUuid"]
        or value["ownerRequestId"] != native["owner"]
        or value["nativeExportReceiptSha256"] != native["receiptSha"]
        or value["requestSha256"] != native["requestSha"]
        or value["pairingSha256"] != pairing_sha
        or value["frameSource"] != "actual-displayed-widget-cycle"
        or value["pixelVerificationOwner"] != "Advanced"
    ):
        raise ContractError("request export changed owner, source, or raw binding")
    if sha256_bytes(raw_receipt) == native["receiptSha"]:
        raise ContractError("request export reused the native export artifact")
    require_string(value["companionRequestArtifactPath"], 4096, "Companion request path")
    return frames


def validate_pairing_ready(value: dict, pairing: bytes, pins: SourcePins) -> None:
    require_closed(
        value,
        pins.vault_header("seal.canonical-paired-android-pairing-ready.v1"),
        {"pairingSha256", "pairingBytes"},
        "Vault pairing",
    )
    require_exact_int(value["pairingBytes"], len(pairing), "pairing byte count")
    if value["pairingSha256"] != sha256_bytes(pairing):
        raise ContractError("Vault pairing receipt does not bind pairing.cbor")


def validate_response_ready(value: dict, native: dict, request_frames: list[str], pins: SourcePins) -> list[str]:
    fields = {
        "ownerRequestId", "roundIndex", "nativeExportReceiptSha256", "requestSha256",
        "requestFrameCount", "canonicalCoordinatorAccepted", "protectedReadDelta",
        "authenticationEventDelta", "responseFrameCount", "responseFramesSha256",
        "frames", "pixelEvidence",
    }
    require_closed(
        value,
        pins.vault_header("seal.canonical-paired-android-response-ready.v1", include_run=True),
        fields,
        "Vault response",
    )
    frames = validate_cycle(value["frames"])
    require_exact_int(value["roundIndex"], 0, "Vault response round index")
    require_exact_int(value["requestFrameCount"], len(request_frames), "Vault request frame count")
    require_exact_int(value["protectedReadDelta"], 1, "Vault protected read delta")
    require_exact_int(value["authenticationEventDelta"], 2, "Vault authentication event delta")
    require_exact_int(value["responseFrameCount"], len(frames), "Vault response frame count")
    if (
        value["ownerRequestId"] != native["owner"]
        or value["nativeExportReceiptSha256"] != native["receiptSha"]
        or value["requestSha256"] != native["requestSha"]
        or value["canonicalCoordinatorAccepted"] is not True
        or value["responseFramesSha256"] != frame_cycle_sha(frames)
    ):
        raise ContractError("Vault response changed its canonical owner or authorization facts")
    validate_android_pixel_evidence(value["pixelEvidence"], frames)
    return frames


def validate_android_pixel_evidence(value: object, frames: list[str]) -> list[dict]:
    if not isinstance(value, dict) or set(value) != {
        "frameCount", "framePolicy", "pixelDecode", "matchesNativeMatrixFragments",
        "captureAttempts", "frames",
    }:
        raise ContractError("Android pixel evidence shape changed")
    records = value["frames"]
    require_exact_int(value.get("frameCount"), len(frames), "Android pixel frame count")
    if (
        value["framePolicy"] != "1..12"
        or value["pixelDecode"] != "ZXing PURE_BARCODE from displayed response screenshot crop"
        or value["matchesNativeMatrixFragments"] is not True
        or not isinstance(value["captureAttempts"], list)
        or not isinstance(records, list)
        or len(records) != len(frames)
    ):
        raise ContractError("Android pixel evidence is incomplete")
    expected_fields = {
        "expectedOrdinal", "observedOrdinalBefore", "observedOrdinalAfter", "total",
        "attempt", "decoded", "decodeError", "expectedSha256", "observedSha256",
        "pngSha256", "sandboxPath", "ordinalStable", "matchesExpected",
    }
    for index, (record, frame) in enumerate(zip(records, frames), 1):
        if not isinstance(record, dict) or set(record) != expected_fields:
            raise ContractError("Android pixel frame evidence shape changed")
        for key, expected in (
            ("expectedOrdinal", index),
            ("observedOrdinalBefore", index),
            ("observedOrdinalAfter", index),
            ("total", len(frames)),
        ):
            require_exact_int(record[key], expected, f"Android pixel {key}")
        if (
            type(record["attempt"]) is not int
            or not 1 <= record["attempt"] <= 30
            or record["decoded"] != frame
            or record["decodeError"] is not None
            or record["expectedSha256"] != sha256_bytes(frame.encode())
            or record["observedSha256"] != sha256_bytes(frame.encode())
            or record["ordinalStable"] is not True
            or record["matchesExpected"] is not True
        ):
            raise ContractError("Android displayed response frame is not exact")
        require_sha(record["pngSha256"], "Android response PNG")
        require_string(record["sandboxPath"], 4096, "Android response sandbox path")
    return records


def validate_native_completion(
    accepted: dict,
    checkpoint: dict,
    transport: dict,
    native: dict,
    response: bytes,
    accepted_raw: bytes,
    checkpoint_raw: bytes,
    pins: SourcePins,
) -> None:
    accepted_fields = {
        "ownerRequestId", "roundIndex", "requestSha256", "nativeExportReceiptSha256",
        "responseSha256", "responseBytes", "companionNativeAccepted",
    }
    require_closed(
        accepted,
        pins.companion_header("vizor.canonical-native-accepted.v1"),
        accepted_fields,
        "native accepted receipt",
    )
    response_sha = sha256_bytes(response)
    require_exact_int(accepted["roundIndex"], 0, "accepted round index")
    require_exact_int(accepted["responseBytes"], len(response), "accepted response byte count")
    if (
        accepted["ownerRequestId"] != native["owner"]
        or accepted["requestSha256"] != native["requestSha"]
        or accepted["nativeExportReceiptSha256"] != native["receiptSha"]
        or accepted["responseSha256"] != response_sha
        or accepted["companionNativeAccepted"] is not True
    ):
        raise ContractError("native accepted receipt is not the exact response owner")

    checkpoint_fields = {
        "ownerRequestId", "roundIndex", "requestSha256", "preparedOperationId",
        "checkpointOperationId", "responseSha256", "nativeAcceptedReceiptSha256", "operation",
    }
    require_closed(
        checkpoint,
        pins.companion_header("vizor.canonical-native-checkpoint.v1"),
        checkpoint_fields,
        "native checkpoint",
    )
    operation = checkpoint["operation"]
    operation_fields = {
        "operationId", "accountUuid", "state", "status", "txid", "message",
        "expiryHeight", "createdAtMs", "updatedAtMs", "requiresAck",
    }
    if not isinstance(operation, dict) or set(operation) != operation_fields:
        raise ContractError("native checkpoint operation shape changed")
    require_exact_int(checkpoint["roundIndex"], 0, "checkpoint round index")
    require_int(operation["expiryHeight"], 0, 0xFFFFFFFF, "checkpoint expiry height")
    require_int(operation["createdAtMs"], 0, (1 << 63) - 1, "checkpoint creation time")
    require_int(operation["updatedAtMs"], 0, (1 << 63) - 1, "checkpoint update time")
    if (
        checkpoint["ownerRequestId"] != native["owner"]
        or checkpoint["requestSha256"] != native["requestSha"]
        or checkpoint["preparedOperationId"] != native["owner"]
        or checkpoint["checkpointOperationId"] != native["owner"]
        or checkpoint["responseSha256"] != response_sha
        or checkpoint["nativeAcceptedReceiptSha256"] != sha256_bytes(accepted_raw)
        or operation["operationId"] != native["owner"]
        or operation["accountUuid"] != native["accountUuid"]
        or operation["state"] != "signed_pending_broadcast"
        or operation["txid"] is not None
        or operation["requiresAck"] is not False
    ):
        raise ContractError("native checkpoint is not the prepared signed owner")

    transport_fields = {
        "ownerRequestId", "roundIndex", "requestSha256", "responseSha256",
        "nativeReceiptSha256", "preparedOperationId", "checkpointOperationId",
        "companionNativeAccepted", "camera",
    }
    require_closed(
        transport,
        pins.companion_header("vizor.canonical-transport-ready.v1"),
        transport_fields,
        "transport ready receipt",
    )
    camera = transport["camera"]
    if not isinstance(camera, dict) or set(camera) != {
        "source", "startCalls", "stopCalls", "disposeCalls", "deliveredFrames", "running",
    }:
        raise ContractError("Companion camera evidence shape changed")
    require_exact_int(transport["roundIndex"], 0, "transport round index")
    require_exact_int(camera["startCalls"], 1, "camera start count")
    require_exact_int(camera["disposeCalls"], 1, "camera dispose count")
    if (
        transport["ownerRequestId"] != native["owner"]
        or transport["requestSha256"] != native["requestSha"]
        or transport["responseSha256"] != response_sha
        or transport["nativeReceiptSha256"] != sha256_bytes(checkpoint_raw)
        or transport["preparedOperationId"] != native["owner"]
        or transport["checkpointOperationId"] != native["owner"]
        or transport["companionNativeAccepted"] is not True
        or camera["source"] != "test-owned-current-shared-feed"
        or type(camera["stopCalls"]) is not int or camera["stopCalls"] <= 0
        or type(camera["deliveredFrames"]) is not int or camera["deliveredFrames"] <= 0
        or camera["running"] is not False
    ):
        raise ContractError("Companion transport evidence is not retired and owner-bound")


def validate_android_instrumentation(
    raw: bytes,
    pins: SourcePins,
    native: dict,
    pairing_sha: str,
    request_bytes: int,
    request_frames: list[str],
    response_frames: list[str],
    response_sha: str,
) -> dict:
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ContractError("Android instrumentation output is not UTF-8") from error
    codes = re.findall(r"^INSTRUMENTATION_CODE:\s*(-?[0-9]+)\s*$", text, re.MULTILINE)
    if codes != ["-1"]:
        raise ContractError("Android instrumentation did not finish with INSTRUMENTATION_CODE: -1")
    prefix = "INSTRUMENTATION_RESULT: canonicalPairedEvidence="
    matches = [line[len(prefix):] for line in text.splitlines() if line.startswith(prefix)]
    if len(matches) != 1:
        raise ContractError("Android instrumentation omitted unique canonical paired evidence")
    try:
        value = json.loads(matches[0])
    except json.JSONDecodeError as error:
        raise ContractError("Android canonical paired evidence is invalid JSON") from error
    fields = {
        "schema", "namespace", "network", "source", "pairingSha256", "runId",
        "ownerRequestId", "roundIndex", "nativeExportReceiptSha256", "requestSha256",
        "requestBytes", "requestFrameCount", "canonicalCoordinatorAccepted",
        "protectedReadDelta", "authenticationEventDelta", "responseFramesSha256",
        "responseSha256", "responseMatrices", "decodedResponseFrames",
        "displayedResponseFrames", "retainedOwnerPhase", "retainedResponsePresent",
        "returnedHome",
    }
    if not isinstance(value, dict) or set(value) != fields:
        raise ContractError("Android canonical paired evidence shape changed")
    require_exact_int(value["roundIndex"], 0, "instrumentation round index")
    require_exact_int(value["requestBytes"], request_bytes, "instrumentation request bytes")
    require_exact_int(value["requestFrameCount"], len(request_frames), "instrumentation request frames")
    require_exact_int(value["protectedReadDelta"], 1, "instrumentation protected reads")
    require_exact_int(value["authenticationEventDelta"], 2, "instrumentation authentication events")
    decoded = validate_cycle(value["decodedResponseFrames"])
    if (
        value["schema"] != "seal.android-canonical-paired-evidence.v1"
        or value["namespace"] != pins.namespace
        or value["network"] != pins.network
        or value["source"] != "companion-native-signing-round"
        or value["pairingSha256"] != pairing_sha
        or value["runId"] != pins.run_id
        or value["ownerRequestId"] != native["owner"]
        or value["nativeExportReceiptSha256"] != native["receiptSha"]
        or value["requestSha256"] != native["requestSha"]
        or value["canonicalCoordinatorAccepted"] is not True
        or value["responseFramesSha256"] != frame_cycle_sha(response_frames)
        or value["responseSha256"] != response_sha
        or decoded != response_frames
        or value["retainedOwnerPhase"] != "IDLE"
        or value["retainedResponsePresent"] is not True
        or value["returnedHome"] is not True
    ):
        raise ContractError("Android instrumentation evidence changed its canonical owner")
    validate_android_pixel_evidence(value["displayedResponseFrames"], response_frames)
    matrices = value["responseMatrices"]
    if not isinstance(matrices, dict):
        raise ContractError("Android instrumentation omitted native response matrices")
    require_exact_int(matrices.get("version"), 1, "response matrix version")
    if not isinstance(matrices.get("frames"), list) or len(matrices["frames"]) != len(response_frames):
        raise ContractError("Android instrumentation response matrix count changed")
    return value


class ProcessRunner:
    def __init__(self, output: Path):
        self.output = output
        self.children: list[tuple[str, subprocess.Popen, object, object]] = []

    def run(self, command: Sequence[object], *, input_bytes: bytes | None = None, timeout: float = 30) -> subprocess.CompletedProcess:
        result = subprocess.run(
            [str(item) for item in command], input=input_bytes,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout,
        )
        if result.returncode:
            raise ContractError(
                f"command failed ({result.returncode}): {' '.join(map(str, command))}; "
                f"stderr={result.stderr[:2048].decode(errors='replace')}"
            )
        return result

    def start(self, name: str, command: Sequence[object]) -> subprocess.Popen:
        stdout = (self.output / f"{name}.stdout.log").open("xb")
        stderr = (self.output / f"{name}.stderr.log").open("xb")
        process = subprocess.Popen([str(item) for item in command], stdout=stdout, stderr=stderr)
        self.children.append((name, process, stdout, stderr))
        return process

    def require_alive(self, name: str) -> None:
        for child_name, process, _, _ in self.children:
            if child_name == name and process.poll() is not None:
                raise ContractError(f"{name} exited before publishing its canonical artifact")

    def finish(self, timeout: float = 30) -> dict[str, bytes]:
        outputs: dict[str, bytes] = {}
        for name, process, stdout, stderr in self.children:
            try:
                code = process.wait(timeout=timeout)
            except subprocess.TimeoutExpired as error:
                raise ContractError(f"{name} did not exit after its completion receipt") from error
            finally:
                stdout.close()
                stderr.close()
            if code:
                raise ContractError(f"{name} exited with status {code}")
            output_path = self.output / f"{name}.stdout.log"
            outputs[name] = stable_read(output_path, 16 * 1024 * 1024)
        return outputs


class AndroidExchange:
    def __init__(self, runner: ProcessRunner, adb: Path, serial: str, namespace: str):
        self.runner, self.adb, self.serial = runner, adb, serial
        self.target = [adb, "-s", serial]
        self.root = f"files/seal-canonical-paired/{namespace}"

    def _read_once(self, remote: str, maximum: int, missing_ok: bool) -> bytes | None:
        result = subprocess.run(
            [str(item) for item in self.target]
            + ["shell", "-T", "run-as", VAULT_PACKAGE, "cat", "--", shlex.quote(remote)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10,
        )
        if result.returncode:
            missing_stderr = f"cat: {remote}: No such file or directory\n".encode()
            if (
                missing_ok
                and result.returncode == 1
                and not result.stdout
                and result.stderr == missing_stderr
            ):
                return None
            detail = result.stderr[:2048].decode(errors="replace").strip()
            raise ContractError(
                f"Android private read failed ({result.returncode}): {remote}; stderr={detail}"
            )
        if result.stderr or not 0 < len(result.stdout) <= maximum:
            raise ContractError(f"Android private artifact is invalid: {remote}")
        return result.stdout

    def read(self, name: str, maximum: int, missing_ok: bool = False) -> bytes | None:
        remote = name if name.startswith("/") else f"{self.root}/{name}"
        first = self._read_once(remote, maximum, missing_ok)
        if first is None:
            return None
        second = self._read_once(remote, maximum, False)
        if first != second:
            raise ContractError(f"Android artifact changed between stable reads: {name}")
        return first

    def json(self, name: str, missing_ok: bool = False) -> tuple[dict, bytes] | None:
        raw = self.read(name, MAX_JSON, missing_ok)
        if raw is None:
            return None
        try:
            value = json.loads(raw)
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise ContractError(f"invalid Android JSON artifact: {name}") from error
        if not isinstance(value, dict):
            raise ContractError(f"Android JSON artifact is not an object: {name}")
        return value, raw

    def exists(self, name: str) -> bool:
        return self.read(name, MAX_JSON, missing_ok=True) is not None

    def write(self, name: str, data: bytes) -> None:
        remote = f"{self.root}/{name}"
        pending = remote + ".pending"
        script = (
            "umask 077; "
            f"test ! -e {shlex.quote(remote)} && test ! -L {shlex.quote(remote)} && "
            f"test ! -e {shlex.quote(pending)} && test ! -L {shlex.quote(pending)} && "
            f"cat > {shlex.quote(pending)} && mv {shlex.quote(pending)} {shlex.quote(remote)}"
        )
        self.runner.run(
            self.target + ["shell", "-T", "run-as", VAULT_PACKAGE, "sh", "-c", shlex.quote(script)],
            input_bytes=data,
            timeout=15,
        )

    def write_json(self, name: str, value: dict) -> bytes:
        raw = canonical_json(value)
        self.write(name, raw)
        return raw


def wait_for(
    action: Callable[[], object | None], label: str, timeout: float,
    alive: Callable[[], None] | None = None,
) -> object:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = action()
        if value is not None:
            return value
        if alive:
            alive()
        time.sleep(0.05)
    raise ContractError(f"timed out waiting for {label}")


class PixelVerifier:
    def __init__(self, runner: ProcessRunner, decoder: Path, output: Path, pins: SourcePins):
        self.runner, self.decoder, self.output, self.pins = runner, decoder, output, pins

    def decode(self, screenshot: Path, stem: str) -> tuple[str, dict, bytes]:
        receipt = self.output / f"{stem}.vision.json"
        result = self.runner.run([self.decoder, screenshot, receipt], timeout=8)
        if result.stdout or result.stderr:
            raise ContractError("pixel decoder wrote unexpected console output")
        value, raw = stable_json(receipt, 32 * 1024)
        return validate_decoder_receipt(value), value, raw

    def capture_cycle(
        self,
        surface: str,
        capture: Callable[[Path], None],
        expected: Sequence[str] | None = None,
        timeout: float = PIXEL_SECONDS,
    ) -> tuple[list[str], bytes]:
        directory = self.output / f"{surface}-pixels"
        directory.mkdir(exist_ok=False)
        collector = CycleCollector(expected)
        attempts: list[dict] = []
        deadline = time.monotonic() + timeout
        index = 0
        screenshots: list[tuple[Path, dict]] = []

        # For a declared animated cycle, capture a burst before invoking Vision.
        # Decoding between screenshots can be slower than the 200 ms widget
        # cadence and would systematically skip ordinals.
        if expected is not None:
            maximum = min(512, len(expected) * 3 + 16)
            while time.monotonic() < deadline and index < maximum:
                index += 1
                screenshot = directory / f"attempt-{index:03d}.png"
                capture(screenshot)
                png = stable_read(screenshot, MAX_PNG)
                attempt = {
                    "attempt": index,
                    "png": str(screenshot.relative_to(self.output)),
                    "pngSha256": sha256_bytes(png),
                }
                attempts.append(attempt)
                screenshots.append((screenshot, attempt))
                time.sleep(0.03)
            completed = False
            for screenshot, attempt in screenshots:
                attempt_index = attempt["attempt"]
                try:
                    decoded, _, decoder_raw = self.decode(
                        screenshot,
                        f"{surface}-pixels/attempt-{attempt_index:03d}",
                    )
                except (ContractError, subprocess.SubprocessError) as error:
                    attempt["decodeError"] = type(error).__name__
                    continue
                ordinal, count = parse_frame(decoded)
                attempt.update({
                    "decoded": decoded,
                    "decodedSha256": sha256_bytes(decoded.encode()),
                    "ordinal": ordinal,
                    "count": count,
                    "decoderReceiptSha256": sha256_bytes(decoder_raw),
                })
                completed = collector.observe(decoded) or completed
            if not completed:
                failure = {
                    **self.pins.companion_header("vizor.canonical-pixel-cycle-failure.v1"),
                    "surface": surface,
                    "attempts": attempts,
                }
                atomic_json(self.output / f"{surface}-pixel-cycle-failure.json", failure)
                raise ContractError(f"did not observe one complete displayed {surface} QR cycle")
        else:
            completed = False
            while time.monotonic() < deadline and index < 256:
                index += 1
                screenshot = directory / f"attempt-{index:03d}.png"
                capture(screenshot)
                png = stable_read(screenshot, MAX_PNG)
                attempt = {
                    "attempt": index,
                    "png": str(screenshot.relative_to(self.output)),
                    "pngSha256": sha256_bytes(png),
                }
                try:
                    decoded, _, decoder_raw = self.decode(screenshot, f"{surface}-pixels/attempt-{index:03d}")
                except (ContractError, subprocess.SubprocessError) as error:
                    attempt["decodeError"] = type(error).__name__
                    attempts.append(attempt)
                    time.sleep(0.06)
                    continue
                ordinal, count = parse_frame(decoded)
                attempt.update({
                    "decoded": decoded,
                    "decodedSha256": sha256_bytes(decoded.encode()),
                    "ordinal": ordinal,
                    "count": count,
                    "decoderReceiptSha256": sha256_bytes(decoder_raw),
                })
                attempts.append(attempt)
                if collector.observe(decoded):
                    completed = True
                    break
                time.sleep(0.06)
            if not completed:
                failure = {
                    **self.pins.companion_header("vizor.canonical-pixel-cycle-failure.v1"),
                    "surface": surface,
                    "attempts": attempts,
                }
                atomic_json(self.output / f"{surface}-pixel-cycle-failure.json", failure)
                raise ContractError(f"did not observe one complete displayed {surface} QR cycle")
        frames = validate_cycle(collector.frames)
        receipt = {
            **self.pins.companion_header("vizor.canonical-pixel-cycle.v1"),
            "surface": surface,
            "source": "actual-app-screenshot-pixels",
            "frameCount": len(frames),
            "frames": frames,
            "framesSha256": frame_cycle_sha(frames),
            "attempts": attempts,
        }
        raw = atomic_json(self.output / f"{surface}-pixel-cycle.json", receipt)
        return frames, raw

    def verify_android_crops(
        self, android: AndroidExchange, records: list[dict], expected: list[str]
    ) -> tuple[list[str], bytes]:
        directory = self.output / "response-pixels"
        directory.mkdir(exist_ok=False)
        frames: list[str] = []
        evidence: list[dict] = []
        for index, (record, frame) in enumerate(zip(records, expected), 1):
            remote = record["sandboxPath"]
            normalized = posixpath.normpath(remote)
            required = f"/data/user/0/{VAULT_PACKAGE}/files/"
            if not normalized.startswith(required) or "/../" in remote:
                raise ContractError("Android response crop escaped the app sandbox")
            png = android.read(normalized, 8 * 1024 * 1024)
            assert png is not None
            if sha256_bytes(png) != record["pngSha256"]:
                raise ContractError("Android response crop changed after publication")
            local = directory / f"frame-{index:03d}.png"
            atomic_write(local, png)
            decoded, _, decoder_raw = self.decode(local, f"response-pixels/frame-{index:03d}")
            if decoded != frame:
                raise ContractError("independent decoder disagrees with Android displayed pixels")
            frames.append(decoded)
            evidence.append({
                "ordinal": index,
                "count": len(expected),
                "frameSha256": sha256_bytes(decoded.encode()),
                "png": str(local.relative_to(self.output)),
                "pngSha256": sha256_bytes(png),
                "decoderReceiptSha256": sha256_bytes(decoder_raw),
                "androidSandboxPath": remote,
            })
        validate_cycle(frames)
        receipt = {
            **self.pins.companion_header("vizor.canonical-pixel-cycle.v1"),
            "surface": "response",
            "source": "actual-vault-displayed-crop-pixels",
            "frameCount": len(frames),
            "frames": frames,
            "framesSha256": frame_cycle_sha(frames),
            "attempts": evidence,
        }
        raw = atomic_json(self.output / "response-pixel-cycle.json", receipt)
        return frames, raw


def transport_decode(
    runner: ProcessRunner,
    decoder: Path,
    output: Path,
    kind: str,
    frames: list[str],
    expected: bytes | None = None,
) -> tuple[bytes, bytes]:
    frames_path = output / f"{kind}.frames.json"
    atomic_write(frames_path, canonical_json(frames))
    cbor_path = output / f"{kind}.reassembled.cbor"
    result = runner.run([decoder, kind, frames_path, cbor_path], timeout=30)
    if result.stderr:
        raise ContractError("transport decoder wrote stderr")
    try:
        receipt = json.loads(result.stdout)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ContractError("transport decoder did not emit one JSON receipt") from error
    canonical = stable_read(cbor_path, MAX_CBOR if kind != "account" else MAX_PAIRING)
    validate_transport_receipt(receipt, kind, canonical, len(frames))
    if expected is not None and canonical != expected:
        raise ContractError(f"displayed {kind} pixels do not reconstruct the native bytes")
    raw = atomic_write(output / f"{kind}.transport.json", result.stdout)
    return canonical, raw


def verify_png_header(data: bytes) -> None:
    if len(data) < 24 or not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ContractError("screen capture is not a PNG")
    width = int.from_bytes(data[16:20], "big")
    height = int.from_bytes(data[20:24], "big")
    if not 0 < width <= 4096 or not 0 < height <= 4096:
        raise ContractError("screen capture dimensions are outside bounds")


class CanonicalRun:
    def __init__(self, args: argparse.Namespace):
        self.args = args
        self.pins = SourcePins(
            args.namespace, args.run_id, args.network,
            args.vault_commit, args.vault_tree,
            args.companion_commit, args.companion_tree,
        )
        self.output = args.output.absolute()
        self.output.mkdir(parents=True, exist_ok=False)
        self.runner = ProcessRunner(self.output)
        self.android = AndroidExchange(self.runner, args.adb, args.android_serial, args.namespace)
        self.pixel = PixelVerifier(self.runner, args.pixel_decoder, self.output, self.pins)
        self.companion = args.companion_exchange.resolve()
        self.input = self.companion / "input"
        self.companion_output = self.companion / "output"
        self.started_ns = 0
        self.report = {
            **self.pins.companion_header("vizor.canonical-paired-host-run.v1"),
            "status": "incomplete",
            "androidSerial": args.android_serial,
            "iosSimulator": args.ios_simulator,
            "artifacts": {},
            "receipts": {},
            "hostScriptSha256": sha256_path(Path(__file__).resolve()),
            "acceptanceScope": "canonical-app-handoff-native-checkpoint-adoption-ack",
            "externalFixtureBroadcastVerification": "required-caller-gate-not-consumed",
            "producerProofVerification": "required-caller-gate-not-consumed",
        }

    def command(self, values: Sequence[object], **kwargs) -> subprocess.CompletedProcess:
        return self.runner.run(values, **kwargs)

    def _local_wait(self, name: str, maximum: int = MAX_JSON) -> tuple[dict, bytes]:
        path = self.companion_output / name
        return wait_for(
            lambda: stable_json(path, maximum, minimum_mtime_ns=self.started_ns) if path.exists() else None,
            f"Companion {name}", 300,
        )

    def _android_wait(self, name: str) -> tuple[dict, bytes]:
        result = wait_for(
            lambda: self.android.json(name, missing_ok=True),
            f"Vault {name}", 300,
            lambda: self.runner.require_alive("vault-instrumentation"),
        )
        assert isinstance(result, tuple)
        return result

    def _capture_android(self, path: Path) -> None:
        result = self.command([self.args.adb, "-s", self.args.android_serial, "exec-out", "screencap", "-p"], timeout=10)
        verify_png_header(result.stdout)
        atomic_write(path, result.stdout)

    def _capture_ios(self, path: Path) -> None:
        self.command(["xcrun", "simctl", "io", self.args.ios_simulator, "screenshot", path], timeout=15)
        verify_png_header(stable_read(path, MAX_PNG))

    def preflight(self) -> bytes:
        if not ANDROID_SERIAL.fullmatch(self.args.android_serial):
            raise ContractError("Android serial is not an explicit emulator target")
        require_string(self.args.android_avd, 256, "Android AVD name")
        if not IOS_UDID.fullmatch(self.args.ios_simulator):
            raise ContractError("iOS simulator is not an explicit UDID")
        for path, label in (
            (self.args.vault_apk, "Vault APK"),
            (self.args.vault_test_apk, "Vault test APK"),
            (self.args.pixel_decoder, "pixel decoder"),
            (self.args.transport_decoder, "transport decoder"),
        ):
            if not path.is_file() or path.is_symlink():
                raise ContractError(f"{label} is not one prebuilt regular file")
        if not os.access(self.args.pixel_decoder, os.X_OK) or not os.access(self.args.transport_decoder, os.X_OK):
            raise ContractError("prebuilt decoder is not executable")
        if not self.args.companion_app.is_dir() or self.args.companion_app.is_symlink():
            raise ContractError("Companion app is not one prebuilt application directory")
        info = plistlib.loads((self.args.companion_app / "Info.plist").read_bytes())
        if info.get("CFBundleIdentifier") != COMPANION_BUNDLE:
            raise ContractError("prebuilt Companion bundle identifier changed")
        executable = require_string(info.get("CFBundleExecutable"), 256, "Companion executable")
        selected_executable = self.args.companion_app / executable
        if not selected_executable.is_file():
            raise ContractError("prebuilt Companion executable is missing")

        if self.command([self.args.adb, "-s", self.args.android_serial, "get-state"]).stdout.strip() != b"device":
            raise ContractError("selected Android emulator is not ready")
        validate_android_runtime(
            self.command([
                self.args.adb, "-s", self.args.android_serial, "shell", "getprop", "ro.kernel.qemu",
            ]).stdout.decode(),
            self.command([
                self.args.adb, "-s", self.args.android_serial, "emu", "avd", "name",
            ]).stdout.decode(),
            self.args.android_avd,
            self.command([
                self.args.adb, "-s", self.args.android_serial, "shell", "settings", "get", "global", "airplane_mode_on",
            ]).stdout.decode(),
        )
        devices = json.loads(self.command(["xcrun", "simctl", "list", "devices", "available", "--json"]).stdout)
        matches = [item for group in devices["devices"].values() for item in group if item.get("udid") == self.args.ios_simulator]
        if len(matches) != 1 or matches[0].get("state") != "Booted":
            raise ContractError("selected iOS simulator is not uniquely booted")
        installed_app = Path(self.command([
            "xcrun", "simctl", "get_app_container", self.args.ios_simulator, COMPANION_BUNDLE, "app",
        ]).stdout.decode().strip())
        installed_info = plistlib.loads((installed_app / "Info.plist").read_bytes())
        if installed_info.get("CFBundleIdentifier") != COMPANION_BUNDLE or installed_info.get("CFBundleExecutable") != executable:
            raise ContractError("installed Companion identity changed")
        selected_bundle = bundle_identity(self.args.companion_app)
        installed_bundle = bundle_identity(installed_app)
        if installed_bundle != selected_bundle:
            raise ContractError("installed Companion bundle differs from the complete prebuilt app")
        data_root = Path(self.command([
            "xcrun", "simctl", "get_app_container", self.args.ios_simulator, COMPANION_BUNDLE, "data",
        ]).stdout.decode().strip()).resolve()
        companion = self.companion.resolve()
        if companion.name != self.pins.namespace or not companion.is_relative_to(data_root):
            raise ContractError("prepared Companion exchange is outside the selected app container")
        if not self.input.is_dir() or not self.companion_output.is_dir():
            raise ContractError("prepared Companion exchange lacks input/output directories")
        pairing = stable_read(self.input / "pairing.cbor", MAX_PAIRING)
        stable_read(self.input / "funded-db-staged.json", MAX_JSON)

        for package, artifact in ((VAULT_PACKAGE, self.args.vault_apk), (VAULT_TEST_PACKAGE, self.args.vault_test_apk)):
            reply = self.command([self.args.adb, "-s", self.args.android_serial, "shell", "pm", "path", package]).stdout.decode()
            paths = [line.removeprefix("package:").strip() for line in reply.splitlines() if line.strip().endswith("/base.apk")]
            if len(paths) != 1:
                raise ContractError(f"installed package has no unique base APK: {package}")
            installed = self.command([self.args.adb, "-s", self.args.android_serial, "exec-out", "cat", paths[0]], timeout=30).stdout
            if sha256_bytes(installed) != sha256_path(artifact):
                raise ContractError(f"installed APK differs from the prebuilt artifact: {package}")

        local_names = [
            "request-confirmed.json", "request-reassembled.cbor", "response-input.json",
            "response.cbor", "response-consumed-staged.json",
        ]
        output_names = [
            "native-export-r0.json", "native-request-r0.cbor", "request-export.json",
            "native-accepted-r0.json", "native-checkpoint.json", "transport-ready.json",
            "send-complete.json",
        ]
        if any((self.input / name).exists() for name in local_names) or any((self.companion_output / name).exists() for name in output_names):
            raise ContractError("prepared Companion exchange contains stale canonical send artifacts")
        if any(self.android.exists(name) for name in (
            "pairing.cbor", "pairing-ready.json", "pairing-consumed.json", "request.cbor",
            "request.json", "response-ready.json", "response-consumed.json", "complete.json",
        )):
            raise ContractError("Vault exchange contains stale canonical artifacts")

        self.report["artifacts"] = {
            "companionBundle": selected_bundle,
            "companionExecutableSha256": sha256_path(selected_executable),
            "vaultApkSha256": sha256_path(self.args.vault_apk),
            "vaultTestApkSha256": sha256_path(self.args.vault_test_apk),
            "pixelDecoderSha256": sha256_path(self.args.pixel_decoder),
            "transportDecoderSha256": sha256_path(self.args.transport_decoder),
            "preparedPairingSha256": sha256_bytes(pairing),
            "fundedDbStagedSha256": sha256_path(self.input / "funded-db-staged.json"),
        }
        return pairing

    def start_apps(self) -> None:
        self.started_ns = time.time_ns()
        launch = self.runner.run([
            "xcrun", "simctl", "launch", self.args.ios_simulator, COMPANION_BUNDLE,
        ], timeout=30)
        atomic_json(self.output / "companion-launch.json", {
            "schema": "vizor.canonical-companion-launch.v1",
            "simulator": self.args.ios_simulator,
            "bundle": COMPANION_BUNDLE,
            "stdoutSha256": sha256_bytes(launch.stdout),
            "stderrSha256": sha256_bytes(launch.stderr),
            "consoleAttached": False,
            "leftResidentForEvidenceReview": True,
        })
        self.runner.start("vault-instrumentation", [
            self.args.adb, "-s", self.args.android_serial, "shell", "am", "instrument", "-w", "-r",
            "-e", "lane", "canonical-paired",
            "-e", "namespace", self.pins.namespace,
            "-e", "network", self.pins.network,
            "-e", "vaultCommit", self.pins.vault_commit,
            "-e", "vaultTree", self.pins.vault_tree,
            "-e", "companionCommit", self.pins.companion_commit,
            "-e", "companionTree", self.pins.companion_tree,
            VAULT_INSTRUMENTATION,
        ])

    def run(self) -> None:
        prepared_pairing = self.preflight()
        self.start_apps()

        pairing_ready, pairing_ready_raw = self._android_wait("pairing-ready.json")
        pairing = self.android.read("pairing.cbor", MAX_PAIRING)
        assert pairing is not None
        validate_pairing_ready(pairing_ready, pairing, self.pins)
        if pairing != prepared_pairing:
            raise ContractError("fresh Vault account pairing differs from the prepared Companion account")
        account_frames, account_pixels_raw = self.pixel.capture_cycle(
            "account", self._capture_android,
        )
        _, account_transport_raw = transport_decode(
            self.runner, self.args.transport_decoder, self.output,
            "account", account_frames, pairing,
        )
        pairing_consumed = {
            **self.pins.vault_header("seal.canonical-paired-android-pairing-consumed.v1"),
            "pairingSha256": sha256_bytes(pairing),
            "pairingBytes": len(pairing),
            "accountFrameCount": len(account_frames),
            "accountTransportReceiptSha256": sha256_bytes(account_transport_raw),
            "captureReceiptSha256": sha256_bytes(account_pixels_raw),
        }
        self.android.write_json("pairing-consumed.json", pairing_consumed)

        native_export, native_export_raw = self._local_wait("native-export-r0.json")
        native_request = stable_read(
            self.companion_output / "native-request-r0.cbor", MAX_CBOR,
            minimum_mtime_ns=self.started_ns,
        )
        native = validate_native_export(native_export, native_request, native_export_raw, self.pins)
        expected_artifact = str((self.companion_output / "native-request-r0.cbor").absolute())
        if native_export["requestArtifactPath"] != expected_artifact:
            raise ContractError("native request artifact path escaped the prepared exchange")
        request_export, request_export_raw = self._local_wait("request-export.json")
        request_frames = validate_request_export(
            request_export, native_request, request_export_raw, native,
            sha256_bytes(pairing), self.pins,
        )
        if request_export["companionRequestArtifactPath"] != expected_artifact:
            raise ContractError("request export points at a different native artifact")
        pixel_request_frames, request_pixels_raw = self.pixel.capture_cycle(
            "request", self._capture_ios, request_frames,
            timeout=request_pixel_budget(len(request_frames)),
        )
        reassembled_request, request_transport_raw = transport_decode(
            self.runner, self.args.transport_decoder, self.output,
            "request", pixel_request_frames, native_request,
        )
        request_confirmed = {
            **self.pins.companion_header("vizor.canonical-request-confirmed.v1"),
            "ownerRequestId": native["owner"],
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "requestBytes": len(native_request),
            "nativeExportReceiptSha256": native["receiptSha"],
            "requestExportSha256": sha256_bytes(request_export_raw),
            "requestTransportReceiptSha256": sha256_bytes(request_transport_raw),
        }
        atomic_write(self.input / "request-reassembled.cbor", reassembled_request)
        atomic_json(self.input / "request-confirmed.json", request_confirmed)

        vault_request = {
            **self.pins.vault_header("seal.canonical-paired-android-request.v1", include_run=True),
            "source": "companion-native-signing-round",
            "ownerRequestId": native["owner"],
            "roundIndex": 0,
            "nativeExportReceiptSha256": native["receiptSha"],
            "companionRequestArtifactPath": expected_artifact,
            "pairingSha256": sha256_bytes(pairing),
            "requestSha256": native["requestSha"],
            "requestBytes": len(native_request),
            "requestFrameCount": len(request_frames),
            "fragmentDataBytes": 200,
            "requestTransportReceiptSha256": sha256_bytes(request_transport_raw),
            "frames": request_frames,
        }
        self.android.write("request.cbor", native_request)
        self.android.write_json("request.json", vault_request)

        response_ready, response_ready_raw = self._android_wait("response-ready.json")
        response_frames = validate_response_ready(response_ready, native, request_frames, self.pins)
        records = validate_android_pixel_evidence(response_ready["pixelEvidence"], response_frames)
        pixel_response_frames, response_pixels_raw = self.pixel.verify_android_crops(
            self.android, records, response_frames,
        )
        response_receipts = persist_response_receipts(
            self.output, response_ready_raw, response_pixels_raw,
        )
        response, response_transport_raw = transport_decode(
            self.runner, self.args.transport_decoder, self.output,
            "response", pixel_response_frames,
        )
        response_input = {
            **self.pins.companion_header("vizor.canonical-response-input.v1"),
            "ownerRequestId": native["owner"],
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "nativeExportReceiptSha256": native["receiptSha"],
            "responseSha256": sha256_bytes(response),
            "responseBytes": len(response),
            "responseFrameCount": len(response_frames),
            "frames": response_frames,
            "source": "vault-app-pixel-frames",
            "captureReceiptSha256": response_receipts["captureReceiptSha256"],
            "responseTransportReceiptSha256": sha256_bytes(response_transport_raw),
        }
        atomic_write(self.input / "response.cbor", response)
        atomic_json(self.input / "response-input.json", response_input)

        accepted, accepted_raw = self._local_wait("native-accepted-r0.json")
        checkpoint, checkpoint_raw = self._local_wait("native-checkpoint.json")
        transport, transport_raw = self._local_wait("transport-ready.json")
        validate_native_completion(
            accepted, checkpoint, transport, native, response,
            accepted_raw, checkpoint_raw, self.pins,
        )
        response_consumed = {
            **self.pins.vault_header("seal.canonical-paired-android-response-consumed.v1", include_run=True),
            "ownerRequestId": native["owner"],
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "responseFramesSha256": frame_cycle_sha(response_frames),
            "responseFrameCount": len(response_frames),
            "responseSha256": sha256_bytes(response),
            "responseBytes": len(response),
            "responseTransportReceiptSha256": sha256_bytes(response_transport_raw),
            "companionNativeAccepted": True,
            "preparedOperationId": native["owner"],
            "checkpointOperationId": native["owner"],
            "nativeReceiptSha256": sha256_bytes(checkpoint_raw),
        }
        consumed_raw = self.android.write_json("response-consumed.json", response_consumed)
        consumed_staged = {
            **self.pins.companion_header("vizor.canonical-response-consumed-staged.v1"),
            "ownerRequestId": native["owner"],
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "responseSha256": sha256_bytes(response),
            "nativeReceiptSha256": sha256_bytes(checkpoint_raw),
            "consumedReceiptSha256": sha256_bytes(consumed_raw),
        }
        atomic_json(self.input / "response-consumed-staged.json", consumed_staged)

        complete, complete_raw = self._android_wait("complete.json")
        require_closed(
            complete,
            self.pins.vault_header("seal.canonical-paired-android-complete.v1", include_run=True),
            {"ownerRequestId", "roundIndex", "requestSha256", "responseSha256", "returnedHome"},
            "Vault completion",
        )
        require_exact_int(complete["roundIndex"], 0, "Vault completion round index")
        if (
            complete["ownerRequestId"] != native["owner"]
            or complete["requestSha256"] != native["requestSha"]
            or complete["responseSha256"] != sha256_bytes(response)
            or complete["returnedHome"] is not True
        ):
            raise ContractError("Vault completion changed its retained owner binding")
        send, send_raw = self._local_wait("send-complete.json")
        send_fields = {
            "ownerRequestId", "roundIndex", "accountUuid", "txid", "requestSha256",
            "responseSha256", "nativeReceiptSha256", "nativeHistoryObserved",
            "outboxAbsentAfterAck", "doneClearedSendStack", "adoptedOperationId",
            "completionEvents", "checkpointState", "ack",
        }
        require_closed(
            send,
            self.pins.companion_header("vizor.canonical-send-complete.v1"),
            send_fields,
            "Companion send completion",
        )
        require_exact_int(send["roundIndex"], 0, "send completion round index")
        if (
            send["ownerRequestId"] != native["owner"]
            or send["accountUuid"] != native["accountUuid"]
            or not isinstance(send["txid"], str) or not send["txid"]
            or send["requestSha256"] != native["requestSha"]
            or send["responseSha256"] != sha256_bytes(response)
            or send["nativeReceiptSha256"] != sha256_bytes(checkpoint_raw)
            or any(send[key] is not True for key in (
                "nativeHistoryObserved", "outboxAbsentAfterAck", "doneClearedSendStack",
            ))
            or send["adoptedOperationId"] != native["owner"]
            or send["completionEvents"] != ["submit", "adopt", "ack"]
            or send["checkpointState"] != "signed_pending_broadcast"
            or send["ack"] != "acknowledged"
        ):
            raise ContractError("Companion completion is not the accepted native owner")

        process_outputs = self.runner.finish()
        instrumentation = validate_android_instrumentation(
            process_outputs["vault-instrumentation"], self.pins, native,
            sha256_bytes(pairing), len(native_request), request_frames,
            response_frames, sha256_bytes(response),
        )
        self.report["status"] = "passed"
        self.report["ownerRequestId"] = native["owner"]
        self.report["requestSha256"] = native["requestSha"]
        self.report["responseSha256"] = sha256_bytes(response)
        self.report["txid"] = send["txid"]
        self.report["lifecycle"] = {
            "companionConsoleAttached": False,
            "companionLeftResidentAfterTerminalReceipt": True,
            "vaultInstrumentationFinished": True,
            "vaultInstrumentationCode": -1,
            "vaultRetainedOwnerPhase": instrumentation["retainedOwnerPhase"],
        }
        self.report["receipts"] = {
            "pairingReadySha256": sha256_bytes(pairing_ready_raw),
            "accountPixelSha256": sha256_bytes(account_pixels_raw),
            "nativeExportSha256": native["receiptSha"],
            "requestExportSha256": sha256_bytes(request_export_raw),
            "requestPixelSha256": sha256_bytes(request_pixels_raw),
            "responseReadySha256": response_receipts["responseReadySha256"],
            "responsePixelSha256": response_receipts["responsePixelSha256"],
            "nativeAcceptedSha256": sha256_bytes(accepted_raw),
            "nativeCheckpointSha256": sha256_bytes(checkpoint_raw),
            "transportReadySha256": sha256_bytes(transport_raw),
            "vaultCompleteSha256": sha256_bytes(complete_raw),
            "sendCompleteSha256": sha256_bytes(send_raw),
        }

    def persist_report(self) -> None:
        atomic_json(self.output / "canonical-paired-host-report.json", self.report)


def parser() -> argparse.ArgumentParser:
    value = argparse.ArgumentParser(description=__doc__)
    value.add_argument("--android-serial", required=True)
    value.add_argument("--android-avd", required=True)
    value.add_argument("--ios-simulator", required=True)
    value.add_argument("--companion-app", required=True, type=Path)
    value.add_argument("--vault-apk", required=True, type=Path)
    value.add_argument("--vault-test-apk", required=True, type=Path)
    value.add_argument("--companion-exchange", required=True, type=Path)
    value.add_argument("--output", required=True, type=Path)
    value.add_argument("--namespace", required=True)
    value.add_argument("--run-id", required=True)
    value.add_argument("--network", required=True, choices=("mainnet", "testnet"))
    value.add_argument("--vault-commit", required=True)
    value.add_argument("--vault-tree", required=True)
    value.add_argument("--companion-commit", required=True)
    value.add_argument("--companion-tree", required=True)
    value.add_argument("--adb", required=True, type=Path)
    value.add_argument("--pixel-decoder", required=True, type=Path)
    value.add_argument("--transport-decoder", required=True, type=Path)
    return value


def main(argv: Sequence[str] | None = None) -> int:
    args = parser().parse_args(argv)
    run: CanonicalRun | None = None
    try:
        run = CanonicalRun(args)
        run.run()
        run.persist_report()
        print(run.output / "canonical-paired-host-report.json")
        return 0
    except Exception as error:
        if run is not None:
            run.report["status"] = "failed"
            run.report["errorType"] = type(error).__name__
            run.report["error"] = str(error)[:4096]
            try:
                run.persist_report()
            except Exception:
                pass
        print(f"canonical paired host failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
