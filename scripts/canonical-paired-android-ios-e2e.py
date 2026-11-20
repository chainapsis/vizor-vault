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
import math
import os
from pathlib import Path
import plistlib
import posixpath
import re
import secrets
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
VAULT_PACKAGE = "com.keplr.vizor.vault.e2e"
VAULT_TEST_PACKAGE = VAULT_PACKAGE + ".test"
VAULT_INSTRUMENTATION = (
    VAULT_TEST_PACKAGE + "/com.keplr.vizor.vault.RecoveryInstrumentation"
)
COMPANION_BUNDLE = "com.keplr.vizor"
MAX_JSON = 512 * 1024
MAX_CBOR = 64 * 1024
MAX_PAIRING = 2048
MAX_PNG = 16 * 1024 * 1024
MAX_DB = 128 * 1024 * 1024
MAX_ORIGINAL = MAX_CBOR  # Current vault_protocol::MAX_PCZT_BYTES.
PIXEL_SECONDS = 20.0
VOTING_BURST_START = "vizor.canonical-voting-request-pixel-burst-start.v1"
VOTING_BURST_COMPLETE = "vizor.canonical-voting-request-pixel-burst.v1"
UIKIT_CAPTURE_METHOD = "native UIKit after a settled route and later rasterized frame"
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

    def fixture_header(self, schema: str, profile: str) -> dict:
        return {
            "schema": schema, "syntheticOnly": True, "namespace": self.namespace,
            "runId": self.run_id, "network": self.network, "profile": profile,
            "pocCommit": self.vault_commit, "pocTree": self.vault_tree,
            "companionCommit": self.companion_commit, "companionTree": self.companion_tree,
        }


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


def stable_read(
    path: Path, maximum: int, *, minimum_mtime_ns: int | None = None,
    allow_empty: bool = False,
) -> bytes:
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
                or not (0 if allow_empty else 1) <= before.st_size <= maximum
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


def validate_voting_plan(value: dict, pins: SourcePins, profile: str, pairing_sha: str) -> dict:
    count = {"voting-single": 1, "voting-multi": 2}.get(profile)
    if count is None:
        raise ContractError("unsupported voting plan profile")
    require_closed(value, pins.fixture_header("vizor.current-paired-fixture-plan.v1", profile), {
        "birthdayHeight", "chainTipHeight", "expectedPairingSha256", "endpoint", "funding", "voting",
    }, "voting fixture plan")
    birthday = require_int(value["birthdayHeight"], 1, 0xFFFFFFFF, "voting birthday")
    require_int(value["chainTipHeight"], birthday, 0xFFFFFFFF, "voting tip")
    if (value["expectedPairingSha256"] != pairing_sha
            or not isinstance(value["endpoint"], str)
            or not re.fullmatch(r"http://127\.0\.0\.1:[1-9][0-9]{0,4}", value["endpoint"])
            or not 1 <= int(value["endpoint"].rsplit(":", 1)[1]) <= 65535):
        raise ContractError("voting fixture changed pairing or loopback endpoint")
    funding = value["funding"]
    notes = [13000000] * (1 if count == 1 else 6)
    if (not isinstance(funding, dict) or set(funding) != {"orchardNoteValues", "ironwoodNoteValues"}
            or funding["orchardNoteValues"] != []
            or funding["ironwoodNoteValues"] != notes
            or any(type(item) is not int for item in funding["ironwoodNoteValues"])):
        raise ContractError("voting fixture funding changed")
    voting = value["voting"]
    if not isinstance(voting, dict) or set(voting) != {
        "roundId", "snapshotHeight", "eaPk", "ncRoot", "nullifierImtRoot", "roundName",
        "bundleIndices", "treeStateSha256",
    }:
        raise ContractError("voting plan round fields changed")
    for key in ("roundId", "eaPk", "ncRoot", "nullifierImtRoot", "treeStateSha256"):
        require_sha(voting[key], key)
    require_exact_int(voting["snapshotHeight"], value["chainTipHeight"], "voting snapshot height")
    if (voting["roundName"] != "Public paired voting round"
            or not isinstance(voting["bundleIndices"], list)
            or voting["bundleIndices"] != list(range(count))
            or any(type(index) is not int for index in voting["bundleIndices"])):
        raise ContractError("voting plan name or ordered bundle set changed")
    return voting


@dataclass(frozen=True)
class VotingProducerOriginal:
    bundle_index: int
    ordinal: int
    message_id: str
    path: Path
    data: bytes
    sighash: str
    rk: str


def validate_voting_originals(
    value: dict, native: VotingNativeExport, pins: SourcePins, profile: str, root: Path,
) -> tuple[VotingProducerOriginal, ...]:
    prepared = _voting_receipt_context(value, native.prepared.context, profile,
        "vizor.current-paired-voting-originals.v1", {
            "nativeExportReceiptSha256", "requestSha256", "sidecarSnapshotSha256",
            "signaturesBefore", "originals",
        }, pins)
    if (prepared != native.prepared or value["nativeExportReceiptSha256"] != native.receipt_sha
            or value["requestSha256"] != native.request_sha
            or type(value["signaturesBefore"]) is not list or value["signaturesBefore"]):
        raise ContractError("producer originals changed owner, raw export or unsigned boundary")
    snapshot = stable_read(root / "producer-sidecar-snapshot.db", MAX_DB)
    if value["sidecarSnapshotSha256"] != sha256_bytes(snapshot):
        raise ContractError("producer originals changed their coherent source snapshot")
    rows = value["originals"]
    if not isinstance(rows, list) or len(rows) != len(prepared.context.bundle_indices):
        raise ContractError("producer originals omitted an ordered member")
    originals = []
    for ordinal, (index, message, row) in enumerate(zip(
            prepared.context.bundle_indices, prepared.message_ids, rows)):
        if not isinstance(row, dict) or set(row) != {
            "bundleIndex", "globalOrdinal", "messageId", "path", "bytes", "sha256",
            "sighash", "rk", "actionIndex",
        }:
            raise ContractError("producer original row fields changed")
        require_exact_int(row["bundleIndex"], index, "original bundle index")
        require_exact_int(row["globalOrdinal"], ordinal, "original global ordinal")
        require_exact_int(row["actionIndex"], 0, "original action index")
        path = root / f"producer-original-{ordinal}.pczt"
        if row["messageId"] != message or row["path"] != str(path):
            raise ContractError("producer original changed ordered message or fixed path")
        data = stable_read(path, MAX_ORIGINAL)
        require_exact_int(row["bytes"], len(data), "original byte size")
        if row["sha256"] != sha256_bytes(data):
            raise ContractError("producer original bytes differ from the source snapshot receipt")
        require_sha(row["sighash"], "original sighash")
        require_sha(row["rk"], "original randomized key")
        originals.append(VotingProducerOriginal(index, ordinal, message, path, data,
                                                row["sighash"], row["rk"]))
    return tuple(originals)


def validate_voting_stored(
    value: dict, native: VotingNativeExport, response: bytes, completion_raw: bytes,
    originals_raw: bytes, rows: tuple[tuple[int, str, str, str], ...],
    pins: SourcePins, profile: str, snapshot: bytes,
) -> None:
    prepared = _voting_receipt_context(value, native.prepared.context, profile,
        "vizor.current-paired-voting-stored.v1", {
            "nativeExportReceiptSha256", "requestSha256", "responseSha256",
            "nativeCompletionReceiptSha256", "producerOriginalsReceiptSha256",
            "sidecarSnapshotSha256", "storedSignatures", "storedContinuationTreeStateCalls",
        }, pins)
    expected_rows = [{"bundleIndex": index, "sig": sig, "sighash": sighash, "rk": rk}
                     for index, sig, sighash, rk in rows]
    if (prepared != native.prepared or value["nativeExportReceiptSha256"] != native.receipt_sha
            or value["requestSha256"] != native.request_sha
            or value["responseSha256"] != sha256_bytes(response)
            or value["nativeCompletionReceiptSha256"] != sha256_bytes(completion_raw)
            or value["producerOriginalsReceiptSha256"] != sha256_bytes(originals_raw)
            or value["sidecarSnapshotSha256"] != sha256_bytes(snapshot)
            or canonical_json(value["storedSignatures"]) != canonical_json(expected_rows)):
        raise ContractError("independent stored check changed source, response, snapshot or signatures")
    require_exact_int(value["storedContinuationTreeStateCalls"], 1, "fresh Stored TreeState calls")


def validate_voting_flow_completion(
    value: dict, native: VotingNativeExport, completion_raw: bytes,
    stored_raw: bytes, pins: SourcePins,
) -> None:
    require_closed(value, pins.companion_header("vizor.current-paired-voting-complete.v1"), {
        "accountUuid", "ownerRequestId", "roundId", "nativeCompletionReceiptSha256",
        "storedCheckReceiptSha256", "persistedBundleIndices", "doneReturnedHome",
    }, "voting flow completion")
    expected = native.prepared
    if (value["accountUuid"] != expected.context.account_uuid
            or value["ownerRequestId"] != expected.owner
            or value["roundId"] != expected.context.round_id
            or value["nativeCompletionReceiptSha256"] != sha256_bytes(completion_raw)
            or value["storedCheckReceiptSha256"] != sha256_bytes(stored_raw)
            or value["doneReturnedHome"] is not True):
        raise ContractError("voting flow did not finish the exact native persisted owner")
    indices = value["persistedBundleIndices"]
    if (not isinstance(indices, list) or any(type(index) is not int for index in indices)
            or tuple(indices) != expected.context.bundle_indices):
        raise ContractError("voting flow omitted or reordered persisted members")


def capture_idle_sidecar(source: Path) -> tuple[bytes, bytes | None]:
    """Read the actual DB and optional WAL twice; never open or mutate the live SQLite files."""
    wal = Path(str(source) + "-wal")
    def capture():
        before = _snapshot(source.lstat())
        try:
            wal_before = _snapshot(wal.lstat())
        except FileNotFoundError:
            wal_before = None
        db = stable_read(source, MAX_DB)
        wal_bytes = None if wal_before is None else stable_read(wal, MAX_DB, allow_empty=True)
        try:
            wal_after = _snapshot(wal.lstat())
        except FileNotFoundError:
            wal_after = None
        if _snapshot(source.lstat()) != before or wal_after != wal_before:
            raise ContractError("actual idle DB/WAL identity changed across capture")
        return db, wal_bytes, before, wal_before
    first, second = capture(), capture()
    if first != second:
        raise ContractError("actual idle DB/WAL changed between captures")
    return first[0], first[1]


def stage_voting_sidecar(
    source: Path, fixture_root: Path, phase: str, pins: SourcePins, profile: str,
    native: VotingNativeExport, ready_raw: bytes, completion_raw: bytes | None = None,
) -> bytes:
    if phase not in ("prepared", "completed") or (phase == "completed") != (completion_raw is not None):
        raise ContractError("invalid voting sidecar observation phase")
    captured = capture_idle_sidecar(source)
    atomic_write(fixture_root / f"{phase}-sidecar.db", captured[0])
    if captured[1] is not None:
        atomic_write(fixture_root / f"{phase}-sidecar.db-wal", captured[1])
    if capture_idle_sidecar(source) != captured:
        raise ContractError("actual sidecar changed while staging its owned copy")
    value = {
        **pins.fixture_header(f"vizor.current-paired-voting-{phase}-sidecar-staged.v1", profile),
        "accountUuid": native.prepared.context.account_uuid, "ownerRequestId": native.prepared.owner,
        "nativeExportReceiptSha256": native.receipt_sha,
        "sourceReceiptSha256": sha256_bytes(ready_raw), "sidecarDbSha256": sha256_bytes(captured[0]),
        "sidecarWalSha256": None if captured[1] is None else sha256_bytes(captured[1]),
    }
    if completion_raw is not None:
        value["nativeCompletionReceiptSha256"] = sha256_bytes(completion_raw)
    return atomic_json(fixture_root / f"{phase}-sidecar-staged.json", value)


def validate_voting_verification(
    value: dict, native: VotingNativeExport, pairing: bytes, response: bytes,
    originals: tuple[VotingProducerOriginal, ...], pins: SourcePins, plan: dict,
    account_commitment: str,
) -> None:
    require_closed(value, {"schema": "vault.dynamic-voting-response-verification.v1"}, {
        "network", "accountCommitment", "pairingSha256", "requestSha256", "responseSha256",
        "originalPcztSha256", "roundId", "roundName", "snapshotHeight", "hotkeyAddress",
        "rawAmountZat", "delegatedAmountZat", "memberDelegatedAmountsZat", "feeZat",
        "totalLeavingZat", "memberRequestDigests", "memberCount", "signatureCount", "signatureMapping",
    }, "dynamic voting verification")
    count = len(originals)
    for key in ("memberCount", "signatureCount"):
        require_exact_int(value[key], count, key)
    for key in ("feeZat", "totalLeavingZat"):
        require_exact_int(value[key], 0, key)
    require_exact_int(value["snapshotHeight"], plan["snapshotHeight"], "verified voting snapshot")
    require_string(value["hotkeyAddress"], 4096, "verified voting recipient")
    require_int(value["rawAmountZat"], 0, 2100000000000000, "verified voting raw amount")
    require_int(value["delegatedAmountZat"], 0, value["rawAmountZat"], "verified voting power")
    hashes = [sha256_bytes(original.data) for original in originals]
    if (value["network"] != pins.network or value["accountCommitment"] != account_commitment
            or value["pairingSha256"] != sha256_bytes(pairing)
            or value["requestSha256"] != native.request_sha
            or value["responseSha256"] != sha256_bytes(response)
            or value["originalPcztSha256"] != hashes
            or value["roundId"] != native.prepared.context.round_id
            or value["roundName"] != plan["roundName"]):
        raise ContractError("dynamic verifier changed actual input/source/round binding")
    mapping = [{"ordinal": original.ordinal, "pool": "ironwood", "actionIndex": 0,
                "originalPcztSha256": digest} for original, digest in zip(originals, hashes)]
    if canonical_json(value["signatureMapping"]) != canonical_json(mapping):
        raise ContractError("dynamic verifier changed positional original signature mapping")
    amounts, digests = value["memberDelegatedAmountsZat"], value["memberRequestDigests"]
    if (not isinstance(amounts, list) or len(amounts) != count
            or any(type(amount) is not int or amount < 0 for amount in amounts)
            or sum(amounts) != value["delegatedAmountZat"]
            or not isinstance(digests, list) or len(digests) != count):
        raise ContractError("dynamic verifier changed ordered voting review members")
    for digest in digests:
        require_sha(digest, "verified member request digest")
    if len(set(digests)) != count:
        raise ContractError("dynamic verifier repeated a voting review member")


def validate_voting_ui_evidence(raw: bytes, verified: dict, profile: str) -> dict:
    if profile not in {"voting-single", "voting-multi"}:
        raise ContractError("unsupported voting UI profile")
    prefix = "INSTRUMENTATION_RESULT: canonicalPairedVotingEvidence="
    matches = [line[len(prefix):] for line in raw.decode("utf-8").splitlines() if line.startswith(prefix)]
    if len(matches) != 1:
        raise ContractError("missing unique native voting UI evidence")
    try:
        value = json.loads(matches[0])
    except json.JSONDecodeError as error:
        raise ContractError("invalid native voting UI evidence") from error
    fields = {"profile", "roundId", "roundName", "snapshotHeight", "hotkeyAddress",
        "delegatedAmountZat", "rawAmountZat", "memberRequestDigests", "memberDelegatedAmountsZat",
        "protectedReadDelta", "authenticationEventDelta", "finishCalls"}
    expected = {key: verified[key] for key in fields if key in verified}
    expected.update(profile=profile, protectedReadDelta=1, authenticationEventDelta=2, finishCalls=1)
    require_closed(value, expected, (), "native voting UI")
    if canonical_json(value) != canonical_json(expected):
        raise ContractError("native voting UI differs from independently verified actual request")
    return value


LINKED_TEX_CASES = ("linked-tex", "linked-tex-recovery")
LINKED_TEX_PHASES = ("original-send", "recovery-prepared", "recovery-resumed")


def linked_signed_phases(case: str) -> tuple[str, ...]:
    if case not in LINKED_TEX_CASES:
        raise ContractError("unsupported linked TEX case")
    return ("original-send",) if case == "linked-tex" else ("original-send", "recovery-resumed")


def linked_phase_root(root: Path, phase: str) -> Path:
    if phase not in LINKED_TEX_PHASES:
        raise ContractError("unsupported linked TEX phase path")
    return root if phase == "original-send" else root / phase


def _linked_identity(value: dict, pins: SourcePins, case: str, phase: str,
                     schema: str, fields: set[str]) -> None:
    if (case not in LINKED_TEX_CASES or pins.network != "testnet"
            or phase not in LINKED_TEX_PHASES
            or (case == "linked-tex" and phase != "original-send")):
        raise ContractError("unsupported linked TEX case, phase or network")
    require_closed(value, pins.companion_header(schema), fields | {"case", "phase"}, schema)
    if value["case"] != case or value["phase"] != phase:
        raise ContractError("linked TEX case or phase changed")


def validate_linked_tex_facts(
    value: dict, raw_receipt: bytes, request: bytes, pins: SourcePins,
    case: str, phase: str, *, original: dict | None = None,
) -> dict:
    """Check compact-child observations, not full-original bytes or cryptography."""
    fields = {"accountUuid", "ownerRequestId", "requestSha256", "requestBytes",
              "requestPrimaryParts", "members", "dependency", "recovery"}
    _linked_identity(value, pins, case, phase, "vizor.canonical-linked-tex-facts.v1", fields)
    owner = require_string(value["ownerRequestId"], 256, "linked owner")
    account = require_string(value["accountUuid"], 256, "linked account")
    if type(request) is not bytes or not 1 <= len(request) <= MAX_CBOR:
        raise ContractError("linked request is not bounded native bytes")
    require_exact_int(value["requestBytes"], len(request), "linked request bytes")
    if value["requestSha256"] != sha256_bytes(request):
        raise ContractError("linked facts do not bind the native request")
    parts = require_int(value["requestPrimaryParts"], 1, 128, "linked primary parts")
    members = value["members"]
    count = 2 if phase == "original-send" else 1
    if not isinstance(members, list) or len(members) != count:
        raise ContractError("linked member count changed")
    rows = []
    for member in members:
        if not isinstance(member, dict) or set(member) != {
            "ordinal", "messageId", "transactionId", "pcztSha256", "pcztBytes",
            "requiredSignatures", "actions",
        }:
            raise ContractError("linked member fields changed")
        ordinal = require_int(member["ordinal"], 0, 0xFFFFFFFF, "linked ordinal")
        message = require_string(member["messageId"], 256, "linked message")
        txid = require_sha(member["transactionId"], "linked effect ID")
        require_sha(member["pcztSha256"], "compact linked PCZT digest")
        require_int(member["pcztBytes"], 1, MAX_ORIGINAL, "compact linked PCZT bytes")
        signatures = require_int(member["requiredSignatures"], 0, 64, "linked signatures")
        actions = member["actions"]
        if not isinstance(actions, dict) or set(actions) != {
            "orchard", "ironwood", "sapling", "transparentInputs", "transparentOutputs",
        }:
            raise ContractError("linked action fields changed")
        for name, amount in actions.items():
            require_int(amount, 0, 64, "linked " + name)
        require_exact_int(actions["sapling"], 0, "linked Sapling actions")
        rows.append((ordinal, message, txid, signatures))
    if (len({row[0] for row in rows}) != count
            or [row[0] for row in rows] != sorted(row[0] for row in rows)
            or len({row[1] for row in rows}) != count
            or len({row[2] for row in rows}) != count
            or sum(row[3] for row in rows) > 64):
        raise ContractError("linked member order or identity changed")
    dependency = value["dependency"]
    if not isinstance(dependency, dict) or set(dependency) != {
        "parentTransactionId", "parentOutputIndex", "childTransactionId", "childInputIndex",
    }:
        raise ContractError("linked dependency fields changed")
    parent = require_sha(dependency["parentTransactionId"], "linked parent")
    child = require_sha(dependency["childTransactionId"], "linked child")
    output_index = require_int(dependency["parentOutputIndex"], 0, 0xFFFFFFFF, "linked parent output")
    input_index = require_int(dependency["childInputIndex"], 0, 0xFFFFFFFF, "linked child input")
    member_by_id = {row[2]: member for row, member in zip(rows, members)}
    if parent == child or child not in member_by_id:
        raise ContractError("linked payment child is not a distinct current member")
    if input_index >= member_by_id[child]["actions"]["transparentInputs"]:
        raise ContractError("linked child input is outside observed inputs")
    recovery = value["recovery"]
    if phase == "original-send":
        if original is not None or recovery is not None or parent not in member_by_id:
            raise ContractError("original linked facts carry recovery or omit their parent")
        if output_index >= member_by_id[parent]["actions"]["transparentOutputs"]:
            raise ContractError("linked parent output is outside observed outputs")
        if member_by_id[parent]["ordinal"] >= member_by_id[child]["ordinal"]:
            raise ContractError("linked parent must precede its child")
    else:
        if (original is None or original.get("pins") != pins or original["case"] != case
                or original["phase"] != "original-send"
                or owner != original["owner"] or account != original["accountUuid"]
                or parent != original["dependency"]["parentTransactionId"]
                or output_index != original["dependency"]["parentOutputIndex"]):
            raise ContractError("saved linked facts changed their original operation")
        if not isinstance(recovery, dict) or set(recovery) != {
            "originalOwnerRequestId", "originalPendingReceiptSha256", "originalChildTransactionId",
            "preparedRequestSha256", "preparedExpiryHeight",
        }:
            raise ContractError("linked recovery fields changed")
        require_sha(recovery["originalPendingReceiptSha256"], "linked pending receipt")
        require_int(recovery["preparedExpiryHeight"], 1, 0xFFFFFFFF, "Prepared expiry")
        if (recovery["originalOwnerRequestId"] != owner
                or recovery["originalChildTransactionId"] != original["dependency"]["childTransactionId"]
                or child == original["dependency"]["childTransactionId"]
                or recovery["preparedRequestSha256"] != sha256_bytes(request)):
            raise ContractError("linked recovery request or original child changed")
    return {"pins": pins, "case": case, "phase": phase, "owner": owner, "accountUuid": account,
            "requestSha": sha256_bytes(request), "requestBytes": len(request),
            "receiptSha": sha256_bytes(raw_receipt), "requestPrimaryParts": parts,
            "members": tuple(rows), "dependency": dict(dependency),
            "recovery": dict(recovery) if recovery is not None else None}


def validate_linked_tex_export(
    value: dict, raw_request: bytes, raw_receipt: bytes, facts: dict, pins: SourcePins,
) -> dict:
    if facts["pins"] != pins:
        raise ContractError("linked export source changed")
    recovery = facts["phase"] != "original-send"
    fields = {"ownerRequestId", "roundIndex", "requestSha256", "source", "accountUuid",
              "nativeNetwork", "messageIds", "expectedSignatureCounts", "transactionIds",
              "expiryHeight", "requestArtifactPath", "requestBytes"}
    if recovery:
        _linked_identity(value, pins, facts["case"], facts["phase"],
                         "vizor.canonical-recovery-native-export.v1", fields)
    else:
        require_closed(value, pins.companion_header("vizor.canonical-native-export.v1"),
                       fields | {"proposalId"}, "linked original export")
        require_int(value["proposalId"], 0, (1 << 63) - 1, "linked proposal ID")
    require_exact_int(value["roundIndex"], 0, "linked round index")
    require_exact_int(value["requestBytes"], len(raw_request), "linked exported request bytes")
    expiry = require_int(value["expiryHeight"], 1, 0xFFFFFFFF, "linked expiry")
    expected_source = ("saved-signing-round" if recovery
                       else "companion-native-signing-round")
    path = require_string(value["requestArtifactPath"], 4096, "linked request path")
    if (type(raw_request) is not bytes or not 1 <= len(raw_request) <= MAX_CBOR
            or value["source"] != expected_source or value["nativeNetwork"] != "test"
            or value["ownerRequestId"] != facts["owner"]
            or value["accountUuid"] != facts["accountUuid"]
            or value["requestSha256"] != facts["requestSha"]
            or sha256_bytes(raw_request) != facts["requestSha"]
            or len(raw_request) != facts["requestBytes"] or not Path(path).is_absolute()):
        raise ContractError("linked native export changed its context or request")
    for key, expected in (
        ("messageIds", [row[1] for row in facts["members"]]),
        ("transactionIds", [row[2] for row in facts["members"]]),
        ("expectedSignatureCounts", [row[3] for row in facts["members"]]),
    ):
        if (type(value[key]) is not list or value[key] != expected
                or (key == "expectedSignatureCounts" and any(type(n) is not int for n in value[key]))):
            raise ContractError("linked exported ordered members changed")
    if recovery and expiry != facts["recovery"]["preparedExpiryHeight"]:
        raise ContractError("linked native export renewed the Prepared request")
    return {"owner": facts["owner"], "accountUuid": facts["accountUuid"],
            "requestSha": facts["requestSha"], "receiptSha": sha256_bytes(raw_receipt),
            "expiryHeight": expiry}


def _linked_operation(value: object, facts: dict, *, final: bool) -> None:
    if not isinstance(value, dict) or set(value) != {
        "operationId", "accountUuid", "state", "status", "txid", "message",
        "expiryHeight", "createdAtMs", "updatedAtMs", "requiresAck",
    }:
        raise ContractError("linked native operation fields changed")
    require_string(value["state"], 64, "linked native state")
    for name in ("status", "message"):
        if value[name] is not None:
            require_string(value[name], 4096, "linked native " + name)
    require_int(value["expiryHeight"], 0, 0xFFFFFFFF, "linked native expiry")
    for name in ("createdAtMs", "updatedAtMs"):
        require_int(value[name], 0, (1 << 63) - 1, "linked native " + name)
    if (value["operationId"] != facts["owner"] or value["accountUuid"] != facts["accountUuid"]
            or type(value["requiresAck"]) is not bool
            or value["updatedAtMs"] < value["createdAtMs"]):
        raise ContractError("linked native operation context changed")
    if final:
        if (value["status"] != "broadcasted" or value["requiresAck"] is not True
                or value["txid"] != facts["dependency"]["childTransactionId"]):
            raise ContractError("linked result is not the checked payment child")
    elif value["requiresAck"] or value["txid"] is not None or value["status"] == "broadcasted":
        raise ContractError("unpaid linked operation cannot supply a final result")


def validate_linked_tex_pending(
    value: dict, raw_receipt: bytes, facts: dict, response: bytes,
    accepted_raw: bytes, checkpoint_raw: bytes, pins: SourcePins, *, native: dict,
) -> dict:
    fields = {"accountUuid", "ownerRequestId", "requestSha256", "responseSha256",
              "nativeAcceptedReceiptSha256", "nativeCheckpointReceiptSha256", "savedOperation",
              "completionEvents", "custodyRetained", "sentShown", "adoptionCount", "ackCount"}
    _linked_identity(value, pins, "linked-tex-recovery", "original-send",
                     "vizor.canonical-linked-pending.v1", fields)
    if (facts["pins"] != pins or facts["case"] != "linked-tex-recovery"
            or facts["phase"] != "original-send"):
        raise ContractError("pending result is not an original recovery case")
    for key in ("adoptionCount", "ackCount"):
        require_exact_int(value[key], 0, "pending " + key)
    events = value["completionEvents"]
    if (not isinstance(events, list) or not 1 <= len(events) <= 64
            or any(event not in ("submit", "reconcile") for event in events)
            or value["ownerRequestId"] != facts["owner"]
            or value["accountUuid"] != facts["accountUuid"]
            or value["requestSha256"] != facts["requestSha"]
            or value["responseSha256"] != sha256_bytes(response)
            or value["nativeAcceptedReceiptSha256"] != sha256_bytes(accepted_raw)
            or value["nativeCheckpointReceiptSha256"] != sha256_bytes(checkpoint_raw)
            or value["custodyRetained"] is not True or value["sentShown"] is not False):
        raise ContractError("pending linked facts manufacture success or change their owner")
    _linked_operation(value["savedOperation"], facts, final=False)
    if value["savedOperation"]["expiryHeight"] != native["expiryHeight"]:
        raise ContractError("pending operation changed the native request expiry")
    return {"pins": pins, "owner": facts["owner"], "accountUuid": facts["accountUuid"],
            "receiptSha": sha256_bytes(raw_receipt), "operation": dict(value["savedOperation"])}


def validate_linked_tex_prepared(
    value: dict, raw_receipt: bytes, facts: dict, native: dict, pending: dict, pins: SourcePins,
) -> dict:
    fields = {"accountUuid", "ownerRequestId", "nativeExportReceiptSha256", "requestSha256",
              "requestBytes", "expiryHeight", "nativeCloseState", "returnedHome", "savedOperation",
              "acceptCount", "broadcastCount", "adoptionCount", "ackCount"}
    _linked_identity(value, pins, "linked-tex-recovery", "recovery-prepared",
                     "vizor.canonical-linked-prepared.v1", fields)
    if facts["pins"] != pins or facts["phase"] != "recovery-prepared" or pending["pins"] != pins:
        raise ContractError("Prepared evidence changed source or phase")
    for key in ("acceptCount", "broadcastCount", "adoptionCount", "ackCount"):
        require_exact_int(value[key], 0, "Prepared " + key)
    require_exact_int(value["requestBytes"], facts["requestBytes"], "Prepared request bytes")
    require_exact_int(value["expiryHeight"], native["expiryHeight"], "Prepared expiry")
    if (value["ownerRequestId"] != facts["owner"] or value["ownerRequestId"] != pending["owner"]
            or value["accountUuid"] != facts["accountUuid"] or value["accountUuid"] != pending["accountUuid"]
            or value["nativeExportReceiptSha256"] != native["receiptSha"]
            or value["requestSha256"] != facts["requestSha"]
            or facts["recovery"]["originalPendingReceiptSha256"] != pending["receiptSha"]
            or value["nativeCloseState"] != "closed" or value["returnedHome"] is not True):
        raise ContractError("Prepared evidence changed the saved request or signed it")
    _linked_operation(value["savedOperation"], facts, final=False)
    operation = value["savedOperation"]
    # Historical operation metadata and its newly prepared child have distinct
    # expiries; each stays bound to its own native authority.
    if (operation["expiryHeight"] != pending["operation"]["expiryHeight"]
            or value["expiryHeight"] != facts["recovery"]["preparedExpiryHeight"]
            or operation["createdAtMs"] != pending["operation"]["createdAtMs"]
            or operation["updatedAtMs"] < pending["operation"]["updatedAtMs"]):
        raise ContractError("Prepared native operation changed persisted identity or expiry")
    return {"pins": pins, "owner": facts["owner"], "accountUuid": facts["accountUuid"],
            "requestSha": facts["requestSha"], "expiryHeight": native["expiryHeight"],
            "receiptSha": sha256_bytes(raw_receipt), "operation": dict(operation)}


def validate_linked_tex_resume(
    facts: dict, native: dict, request: bytes, prepared_facts: dict,
    prepared_native: dict, prepared_request: bytes, prepared: dict, pending: dict,
) -> None:
    if (facts["case"] != "linked-tex-recovery" or facts["phase"] != "recovery-resumed"
            or prepared_facts["phase"] != "recovery-prepared"
            or any(item["pins"] != facts["pins"] for item in (prepared_facts, prepared, pending))
            or facts["owner"] != prepared["owner"] or facts["owner"] != pending["owner"]
            or facts["accountUuid"] != prepared["accountUuid"]
            or facts["accountUuid"] != pending["accountUuid"]
            or request != prepared_request or facts["requestSha"] != prepared["requestSha"]
            or facts["members"] != prepared_facts["members"]
            or facts["dependency"] != prepared_facts["dependency"]
            or facts["recovery"] != prepared_facts["recovery"]
            or facts["recovery"]["originalPendingReceiptSha256"] != pending["receiptSha"]
            or native["expiryHeight"] != prepared["expiryHeight"]
            or prepared_native["expiryHeight"] != prepared["expiryHeight"]):
        raise ContractError("resumed request changed persisted Prepared identity, bytes or expiry")


def _linked_camera(camera: object) -> None:
    if not isinstance(camera, dict) or set(camera) != {
        "source", "startCalls", "stopCalls", "disposeCalls", "deliveredFrames", "running",
    }:
        raise ContractError("linked recovery camera fields changed")
    require_exact_int(camera["startCalls"], 1, "recovery camera start")
    require_exact_int(camera["disposeCalls"], 1, "recovery camera disposal")
    require_int(camera["stopCalls"], 1, 0xFFFFFFFF, "recovery camera stop")
    require_int(camera["deliveredFrames"], 1, 0xFFFFFFFF, "recovery delivered frames")
    if camera["source"] != "test-owned-current-shared-feed" or camera["running"] is not False:
        raise ContractError("linked recovery camera was not retired")


def validate_linked_tex_recovery_complete(
    accepted: dict, completed: dict, transport: dict, accepted_raw: bytes,
    completed_raw: bytes, facts: dict, native: dict, response: bytes, pins: SourcePins,
) -> None:
    if facts["pins"] != pins or facts["phase"] != "recovery-resumed":
        raise ContractError("native recovery completion changed phase or source")
    accepted_fields = {"ownerRequestId", "roundIndex", "requestSha256", "nativeExportReceiptSha256",
                       "responseSha256", "responseBytes", "companionNativeAccepted"}
    _linked_identity(accepted, pins, facts["case"], "recovery-resumed",
                     "vizor.canonical-recovery-native-accepted.v1", accepted_fields)
    require_exact_int(accepted["responseBytes"], len(response), "recovery accepted bytes")
    if not 1 <= len(response) <= MAX_CBOR or accepted["companionNativeAccepted"] is not True:
        raise ContractError("recovery response was not actually accepted")
    completed_fields = {"accountUuid", "ownerRequestId", "roundIndex", "requestSha256",
                        "responseSha256", "nativeExportReceiptSha256", "nativeAcceptedReceiptSha256",
                        "nativeCloseState", "camera"}
    _linked_identity(completed, pins, facts["case"], "recovery-resumed",
                     "vizor.canonical-recovery-native-complete.v1", completed_fields)
    transport_fields = {"ownerRequestId", "roundIndex", "requestSha256", "responseSha256",
                        "nativeReceiptSha256", "companionNativeAccepted", "camera"}
    _linked_identity(transport, pins, facts["case"], "recovery-resumed",
                     "vizor.canonical-recovery-transport-ready.v1", transport_fields)
    for record in (accepted, completed, transport):
        require_exact_int(record["roundIndex"], 0, "recovery complete round")
        if (record["ownerRequestId"] != facts["owner"]
                or record["requestSha256"] != facts["requestSha"]
                or record["responseSha256"] != sha256_bytes(response)):
            raise ContractError("recovery complete changed its native request or response")
    if (accepted["nativeExportReceiptSha256"] != native["receiptSha"]
            or completed["nativeExportReceiptSha256"] != native["receiptSha"]
            or completed["accountUuid"] != facts["accountUuid"]
            or completed["nativeAcceptedReceiptSha256"] != sha256_bytes(accepted_raw)
            or completed["nativeCloseState"] != "closed"
            or transport["nativeReceiptSha256"] != sha256_bytes(completed_raw)
            or transport["companionNativeAccepted"] is not True
            or transport["camera"] != completed["camera"]):
        raise ContractError("recovery complete substituted a checkpoint or omitted cleanup")
    _linked_camera(completed["camera"])
    _linked_camera(transport["camera"])


def validate_linked_tex_result(
    value: dict, facts: dict, response: bytes, accepted_raw: bytes, native_receipt_raw: bytes,
    pins: SourcePins, *, native: dict, prepared: dict | None = None,
) -> None:
    fields = {"accountUuid", "ownerRequestId", "requestSha256", "responseSha256",
              "nativeAcceptedReceiptSha256", "nativeReceiptSha256", "result", "adoptedOperationId",
              "completionEvents", "ack", "outboxAbsentAfterAck", "nativeHistoryObserved",
              "doneClearedSendStack"}
    phase = facts["phase"]
    if (facts["pins"] != pins or phase not in ("original-send", "recovery-resumed")
            or (facts["case"] == "linked-tex-recovery" and phase != "recovery-resumed")):
        raise ContractError("request-only Prepared phase cannot finish a payment")
    _linked_identity(value, pins, facts["case"], phase, "vizor.canonical-linked-tex-complete.v1", fields)
    events = value["completionEvents"]
    if (not isinstance(events, list) or not 2 <= len(events) <= 64
            or events[-2:] != ["adopt", "ack"]
            or any(event not in ("submit", "reconcile") for event in events[:-2])
            or value["accountUuid"] != facts["accountUuid"]
            or value["ownerRequestId"] != facts["owner"]
            or value["adoptedOperationId"] != facts["owner"]
            or value["requestSha256"] != facts["requestSha"]
            or value["responseSha256"] != sha256_bytes(response)
            or value["nativeAcceptedReceiptSha256"] != sha256_bytes(accepted_raw)
            or value["nativeReceiptSha256"] != sha256_bytes(native_receipt_raw)
            or value["ack"] != "acknowledged"
            or any(value[name] is not True for name in
                   ("outboxAbsentAfterAck", "nativeHistoryObserved", "doneClearedSendStack"))):
        raise ContractError("linked completion changed native facts or adoption-before-ACK")
    _linked_operation(value["result"], facts, final=True)
    if facts["case"] == "linked-tex-recovery" and prepared is None:
        raise ContractError("final recovery omitted the persisted Prepared context")
    if facts["case"] != "linked-tex-recovery" and value["result"]["expiryHeight"] != native["expiryHeight"]:
        raise ContractError("terminal operation changed the native request expiry")
    if prepared is not None:
        operation = value["result"]
        if (prepared["pins"] != pins or prepared["owner"] != facts["owner"]
                or prepared["requestSha"] != facts["requestSha"]
                or operation["expiryHeight"] != prepared["operation"]["expiryHeight"]
                or native["expiryHeight"] != prepared["expiryHeight"]
                or operation["createdAtMs"] != prepared["operation"]["createdAtMs"]
                or operation["updatedAtMs"] < prepared["operation"]["updatedAtMs"]):
            raise ContractError("final recovery replaced the persisted operation")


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
        pins.vault_header("vault.canonical-paired-android-pairing-ready.v1"),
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
        pins.vault_header("vault.canonical-paired-android-response-ready.v1", include_run=True),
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
        or value["pixelDecode"] != "ZXing QR detector from displayed response screenshot crop"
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
    *, profile: str = "ordinary",
) -> dict:
    if profile not in {"ordinary", "voting-single", "voting-multi"}:
        raise ContractError("unsupported instrumentation profile")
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
    return _validate_android_evidence_value(
        value, pins, native, pairing_sha, request_bytes, request_frames, response_frames,
        response_sha, profile=profile,
    )


def _validate_android_evidence_value(
    value: dict, pins: SourcePins, native: dict, pairing_sha: str, request_bytes: int,
    request_frames: list[str], response_frames: list[str], response_sha: str,
    *, profile: str,
) -> dict:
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
        value["schema"] != "vault.android-canonical-paired-evidence.v1"
        or value["namespace"] != pins.namespace
        or value["network"] != pins.network
        or value["source"] != ("companion-native-signing-round" if profile == "ordinary"
                               else "companion-native-voting-signing-round")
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


def validate_linked_loopback(value: dict, pins: SourcePins, case: str, paid_child: str) -> None:
    linked_signed_phases(case)
    require_closed(value, pins.fixture_header("vizor.current-paired-loopback-complete.v1", case),
                   {"txid", "rawSha256", "broadcasts", "requests"}, "linked actual loopback completion")
    require_exact_int(value["broadcasts"], 3 if case == "linked-tex-recovery" else 2, "linked loopback submission attempt count")
    require_sha(value["rawSha256"], "linked paid child bytes")
    if (pins.network != "testnet" or value["txid"] != paid_child
            or not isinstance(value["requests"], list) or not 1 <= len(value["requests"]) <= 16_384
            or any(not isinstance(v, str) or not 1 <= len(v) <= 4096 for v in value["requests"])):
        raise ContractError("linked actual loopback changed case, payment or submission witness")


def validate_linked_phase_complete(
    value: dict, pins: SourcePins, case: str, phase: str, index: int,
    native: dict, response_sha: str,
) -> None:
    _linked_identity(value, pins, case, phase,
                     "vault.canonical-paired-android-linked-phase-complete.v1", {
                         "phaseIndex", "ownerRequestId", "roundIndex", "requestSha256",
                         "nativeExportReceiptSha256", "responseSha256", "returnedHome",
                         "retainedOwnerPhase", "retainedResponsePresent",
                     })
    if index not in range(len(linked_signed_phases(case))) or linked_signed_phases(case)[index] != phase:
        raise ContractError("linked completion phase is out of order")
    require_exact_int(value["phaseIndex"], index, "linked completion index")
    require_exact_int(value["roundIndex"], 0, "linked completion round")
    if (value["ownerRequestId"] != native["owner"]
            or value["requestSha256"] != native["requestSha"]
            or value["nativeExportReceiptSha256"] != native["receiptSha"]
            or value["responseSha256"] != response_sha or value["returnedHome"] is not True
            or value["retainedOwnerPhase"] != "IDLE" or value["retainedResponsePresent"] is not True):
        raise ContractError("linked phase has not returned Home with the exact response")


def validate_linked_global_complete(value: dict, pins: SourcePins, case: str, completed_raw: list[bytes]) -> None:
    phases = linked_signed_phases(case)
    require_closed(value, pins.vault_header("vault.canonical-paired-android-linked-complete.v1", include_run=True),
                   {"case", "signedPhases", "phaseCompleteReceiptSha256"}, "linked global completion")
    if (pins.network != "testnet" or value["case"] != case or value["signedPhases"] != list(phases)
            or len(completed_raw) != len(phases)
            or value["phaseCompleteReceiptSha256"] != [sha256_bytes(raw) for raw in completed_raw]):
        raise ContractError("linked global completion omitted, repeated or changed a phase")


def validate_linked_android_instrumentation(
    raw: bytes, pins: SourcePins, case: str, pairing_sha: str, exchanges: list[dict],
    complete_raw: bytes,
) -> dict:
    phases = linked_signed_phases(case)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ContractError("linked instrumentation is not UTF-8") from error
    if re.findall(r"^INSTRUMENTATION_CODE:\s*(-?[0-9]+)\s*$", text, re.MULTILINE) != ["-1"]:
        raise ContractError("linked instrumentation did not finish successfully")
    prefix = "INSTRUMENTATION_RESULT: canonicalPairedLinkedEvidence="
    records = [line[len(prefix):] for line in text.splitlines() if line.startswith(prefix)]
    if len(records) != 1:
        raise ContractError("linked instrumentation omitted unique aggregate evidence")
    try:
        value = json.loads(records[0])
    except json.JSONDecodeError as error:
        raise ContractError("linked instrumentation JSON changed") from error
    require_closed(value, pins.vault_header("vault.android-canonical-linked-tex-evidence.v1", include_run=True),
                   {"case", "signedPhases", "phases", "globalCompleteSha256"}, "linked instrumentation")
    if (pins.network != "testnet" or value["case"] != case or value["signedPhases"] != list(phases)
            or value["globalCompleteSha256"] != sha256_bytes(complete_raw)
            or len(exchanges) != len(phases) or not isinstance(value["phases"], list)
            or len(value["phases"]) != len(phases)):
        raise ContractError("linked instrumentation omitted or changed a signed phase")
    for phase, row, exchange in zip(phases, value["phases"], exchanges):
        if not isinstance(row, dict) or set(row) != {"phase", "evidence"} or row["phase"] != phase:
            raise ContractError("linked instrumentation phase is duplicated or reordered")
        if exchange["phase"] != phase:
            raise ContractError("linked exchange evidence changed phase")
        _validate_android_evidence_value(
            row["evidence"], pins, exchange["native"], pairing_sha, len(exchange["request"]),
            exchange["requestFrames"], exchange["responseFrames"], exchange["responseSha"], profile="ordinary",
        )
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
        self.root = f"files/vault-canonical-paired/{namespace}"

    def prepare_linked(self, case: str, pins: SourcePins) -> None:
        if pins.network != "testnet":
            raise ContractError("linked TEX is Testnet only")
        phases = linked_signed_phases(case)
        script = ("umask 077; "
                  f"test ! -e {shlex.quote(self.root)} && test ! -L {shlex.quote(self.root)} && "
                  f"mkdir -p -- {shlex.quote(self.root)}")
        self.runner.run(self.target + ["shell", "-T", "run-as", VAULT_PACKAGE, "sh", "-c", shlex.quote(script)],
                        timeout=15)
        self.write_json("linked-run.json", {
            **pins.vault_header("vault.canonical-paired-android-linked-run.v1", include_run=True),
            "case": case, "signedPhases": list(phases),
        })

    def linked_phase(self, phase: str) -> "AndroidExchange":
        if phase not in ("original-send", "recovery-resumed"):
            raise ContractError("Android has no request-only Prepared signing phase")
        if phase == "original-send":
            return self
        child = object.__new__(AndroidExchange)
        child.runner, child.adb, child.serial = self.runner, self.adb, self.serial
        child.target = list(self.target)
        child.root = self.root + "/recovery-resumed"
        script = ("umask 077; "
                  f"test ! -e {shlex.quote(child.root)} && test ! -L {shlex.quote(child.root)} && "
                  f"mkdir -- {shlex.quote(child.root)}")
        self.runner.run(self.target + ["shell", "-T", "run-as", VAULT_PACKAGE, "sh", "-c", shlex.quote(script)],
                        timeout=15)
        return child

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


def voting_burst_limits(count: int) -> dict:
    require_int(count, 1, 128, "burst primary frame count")
    return {
        "windowUs": 20_000_000, "producerWindowUs": 18_000_000,
        "publicationReserveUs": 2_000_000, "maximumAttempts": min(512, 3 * count + 16),
        "maxPngBytes": MAX_PNG, "maxTotalPngBytes": 64 * 1024 * 1024,
        "maxMetadataBytes": 32 * 1024, "maxReceiptBytes": MAX_JSON,
    }


def voting_burst_trigger(
    native: VotingNativeExport, request: bytes, export_raw: bytes, frames: list[str],
    pins: SourcePins, profile: str, nonce: str,
) -> dict:
    validate_cycle(frames)
    require_sha(nonce, "capture nonce")
    if (profile not in {"voting-single", "voting-multi"}
            or len(native.prepared.context.bundle_indices) != (1 if profile == "voting-single" else 2)
            or not 0 < len(request) <= MAX_CBOR or sha256_bytes(request) != native.request_sha):
        raise ContractError("capture trigger changed the validated voting request")
    context = native.prepared.context
    if context.network != ("main" if pins.network == "mainnet" else "test"):
        raise ContractError("capture trigger changed the validated native network")
    return {
        **pins.companion_header(VOTING_BURST_START),
        "profile": profile, "source": "companion-native-voting-signing-round",
        "accountUuid": context.account_uuid, "signingSessionId": context.signing_session_id,
        "roundId": context.round_id, "ownerRequestId": native.prepared.owner, "roundIndex": 0,
        "requestSha256": native.request_sha, "requestBytes": len(request),
        "requestFrameCount": len(frames), "nativeExportReceiptSha256": native.receipt_sha,
        "requestExportReceiptSha256": sha256_bytes(export_raw), "captureNonce": nonce,
    }


def validate_voting_burst(raw: bytes, trigger: dict, trigger_raw: bytes) -> dict:
    if (type(raw) is not bytes or not 0 < len(raw) <= MAX_JSON
            or canonical_json(trigger) != trigger_raw):
        raise ContractError("capture receipt or original trigger is outside bounds")
    try:
        value = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ContractError("capture receipt is not JSON") from error
    if not isinstance(value, dict):
        raise ContractError("capture receipt is not an object")
    require_closed(value, {**trigger, "schema": VOTING_BURST_COMPLETE}, {
        "captureTriggerSha256", "captureMethod", "limits", "elapsedUs", "attemptCount",
        "totalPngBytes", "acquisitionComplete", "deadlineExceeded", "stopReason", "attempts",
    }, "UIKit burst receipt")
    for name in ("roundIndex", "requestBytes", "requestFrameCount"):
        require_exact_int(value[name], trigger[name], "capture " + name)
    limits = voting_burst_limits(trigger["requestFrameCount"])
    if not isinstance(value["limits"], dict) or set(value["limits"]) != set(limits):
        raise ContractError("capture limits changed shape")
    for name, expected in limits.items():
        require_exact_int(value["limits"][name], expected, "capture limit " + name)
    if (value["captureTriggerSha256"] != sha256_bytes(trigger_raw)
            or value["captureMethod"] != UIKIT_CAPTURE_METHOD
            or value["acquisitionComplete"] is not True or value["deadlineExceeded"] is not False
            or not isinstance(value["stopReason"], str)
            or value["stopReason"] not in {"attempt-limit", "producer-budget"}):
        raise ContractError("capture did not publish a complete in-window UIKit burst")
    elapsed = require_int(value["elapsedUs"], 1, limits["producerWindowUs"], "capture elapsed time")
    count = require_int(value["attemptCount"], 1, limits["maximumAttempts"], "capture attempt count")
    total = require_int(value["totalPngBytes"], 1, limits["maxTotalPngBytes"], "capture total PNG bytes")
    if not isinstance(value["attempts"], list) or len(value["attempts"]) != count:
        raise ContractError("capture entries are incomplete")
    summed, previous = 0, 0
    for index, entry in enumerate(value["attempts"], 1):
        fields = {
            "attempt", "png", "pngBytes", "pngSha256", "metadata", "metadataBytes", "metadataSha256",
            "captureStartUs", "captureEndUs", "captureReadEndUs", "withinCaptureWindow",
        }
        if not isinstance(entry, dict) or set(entry) != fields:
            raise ContractError("capture entry changed shape")
        require_exact_int(entry["attempt"], index, "capture entry index")
        if (entry["png"] != f"voting-request-burst-{index:03d}.png"
                or entry["metadata"] != f"voting-request-burst-{index:03d}.json"
                or entry["withinCaptureWindow"] is not True):
            raise ContractError("capture entry changed its fixed name or window")
        summed += require_int(entry["pngBytes"], 1, limits["maxPngBytes"], "capture PNG bytes")
        require_int(entry["metadataBytes"], 1, limits["maxMetadataBytes"], "capture metadata bytes")
        require_sha(entry["pngSha256"], "capture PNG hash")
        require_sha(entry["metadataSha256"], "capture metadata hash")
        start = require_int(entry["captureStartUs"], previous, elapsed, "capture start")
        end = require_int(entry["captureEndUs"], start, elapsed, "capture end")
        previous = require_int(entry["captureReadEndUs"], end, elapsed, "capture read end")
        if summed > limits["maxTotalPngBytes"]:
            raise ContractError("capture PNG aggregate exceeds its bound")
    if summed != total:
        raise ContractError("capture PNG aggregate does not match its entries")
    return value


def read_burst_file(
    directory_fd: int, name: str, maximum: int, minimum_mtime_ns: int,
) -> tuple[bytes, tuple]:
    """Read one sealed fixture file twice relative to its no-follow directory."""
    if Path(name).name != name or name in {".", ".."}:
        raise ContractError("capture filename escaped its fixed directory")

    def once():
        try:
            descriptor = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                 dir_fd=directory_fd)
        except OSError as error:
            raise ContractError("capture file is unavailable: " + name) from error
        try:
            before = os.fstat(descriptor)
            if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
                    or not 0 < before.st_size <= maximum or before.st_mtime_ns < minimum_mtime_ns):
                raise ContractError("capture file is stale, linked or outside bounds: " + name)
            chunks, length = [], 0
            while length <= maximum:
                data = os.read(descriptor, min(65536, maximum + 1 - length))
                if not data:
                    break
                chunks.append(data)
                length += len(data)
            data = b"".join(chunks)
            after = os.fstat(descriptor)
            current = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
            if (len(data) != before.st_size or _snapshot(before) != _snapshot(after)
                    or _snapshot(after) != _snapshot(current)):
                raise ContractError("capture file changed while read: " + name)
            return data, _snapshot(after)
        finally:
            os.close(descriptor)

    first, identity = once()
    second, current = once()
    if first != second or identity != current:
        raise ContractError("capture file changed between reads: " + name)
    return first, identity


def validate_burst_metadata(raw: bytes, png: bytes) -> dict:
    verify_png_header(png)
    if png[12:16] != b"IHDR" or int.from_bytes(png[8:12], "big") != 13:
        raise ContractError("capture PNG has no canonical IHDR")
    try:
        value = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ContractError("capture metadata is not JSON") from error
    fields = {"syntheticOnly", "renderer", "formFactor", "theme", "logicalViewport",
              "devicePixelRatio", "nativeInsets", "textScale"}
    if (not isinstance(value, dict) or set(value) != fields or value["syntheticOnly"] is not True
            or value["renderer"] != UIKIT_CAPTURE_METHOD or value["formFactor"] != "mobile"
            or value["theme"] != "dark"):
        raise ContractError("capture metadata is not the native UIKit helper result")

    def number(item, *, positive=False):
        try:
            valid = (type(item) in (int, float) and math.isfinite(item)
                     and item >= 0 and (not positive or item > 0))
        except OverflowError:
            valid = False
        if not valid:
            raise ContractError("capture metadata metric is invalid")
        return item

    viewport, insets = value["logicalViewport"], value["nativeInsets"]
    if not isinstance(viewport, list) or len(viewport) != 2 or not isinstance(insets, list) or len(insets) != 4:
        raise ContractError("capture viewport/insets changed shape")
    ratio = number(value["devicePixelRatio"], positive=True)
    number(value["textScale"], positive=True)
    for inset in insets:
        number(inset)
    for metric, offset in zip(viewport, (16, 20)):
        pixels = number(metric, positive=True) * ratio
        if not math.isfinite(pixels) or round(pixels) != int.from_bytes(png[offset:offset + 4], "big"):
            raise ContractError("capture viewport differs from PNG dimensions")
    return value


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

    def verify_uikit_burst(
        self, parent: Path, raw: bytes, trigger: dict, trigger_raw: bytes,
        receipt_identity: tuple, minimum_mtime_ns: int, host_timing: dict,
        expected: list[str],
    ) -> tuple[list[str], bytes]:
        value = validate_voting_burst(raw, trigger, trigger_raw)
        collector = CycleCollector(expected)
        if len(expected) != trigger["requestFrameCount"]:
            raise ContractError("capture reference cycle changed")
        directory = self.output / "request-pixels"
        directory.mkdir(exist_ok=False)
        parent_fd = burst_fd = None
        evidence, observed, actual_total = [], {}, 0
        try:
            parent_fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            parent_identity = _snapshot(os.fstat(parent_fd))[:3]
            burst_fd = os.open("request-pixels-burst", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                               dir_fd=parent_fd)
            directory_identity = _snapshot(os.fstat(burst_fd))
            names = {entry[key] for entry in value["attempts"] for key in ("png", "metadata")}
            if set(os.listdir(burst_fd)) != names:
                raise ContractError("sealed capture directory differs from its manifest")
            current_raw, identity = read_burst_file(
                parent_fd, "request-pixels-capture-complete.json", MAX_JSON, minimum_mtime_ns,
            )
            if current_raw != raw or identity != receipt_identity:
                raise ContractError("capture manifest changed after arrival")
            for entry in value["attempts"]:
                png, png_identity = read_burst_file(burst_fd, entry["png"], MAX_PNG, minimum_mtime_ns)
                metadata, metadata_identity = read_burst_file(
                    burst_fd, entry["metadata"], 32 * 1024, minimum_mtime_ns,
                )
                for key, data, snapshot in (("png", png, png_identity),
                                            ("metadata", metadata, metadata_identity)):
                    if snapshot[5] > receipt_identity[5] or snapshot[6] > receipt_identity[6]:
                        raise ContractError("capture file was written after its final manifest")
                    if len(data) != entry[key + "Bytes"] or sha256_bytes(data) != entry[key + "Sha256"]:
                        raise ContractError("capture file differs from the sealed entry: " + entry[key])
                    observed[entry[key]] = (snapshot, entry[key + "Sha256"], len(data))
                actual_total += len(png)
                if actual_total > value["limits"]["maxTotalPngBytes"]:
                    raise ContractError("actual capture bytes exceed their aggregate bound")
                validate_burst_metadata(metadata, png)
                index = entry["attempt"]
                local = directory / f"attempt-{index:03d}.png"
                native_metadata = directory / f"attempt-{index:03d}.native.json"
                atomic_write(local, png)
                atomic_write(native_metadata, metadata)
                decoded, vision, decoder_raw = self.decode(local, f"request-pixels/attempt-{index:03d}")
                if (stable_read(local, MAX_PNG) != png
                        or stable_read(native_metadata, 32 * 1024) != metadata):
                    raise ContractError("copied capture changed during decoding")
                if (vision["width"] != int.from_bytes(png[16:20], "big")
                        or vision["height"] != int.from_bytes(png[20:24], "big")):
                    raise ContractError("Vision dimensions disagree with captured PNG")
                collector.observe(decoded)
                ordinal, count = parse_frame(decoded)
                evidence.append({
                    "attempt": index, "png": str(local.relative_to(self.output)),
                    "pngSha256": entry["pngSha256"], "nativeMetadata": str(native_metadata.relative_to(self.output)),
                    "metadataSha256": entry["metadataSha256"], "ordinal": ordinal, "count": count,
                    "decodedSha256": sha256_bytes(decoded.encode()),
                    "decoderReceiptSha256": sha256_bytes(decoder_raw),
                })
                del png, metadata
            if actual_total != value["totalPngBytes"]:
                raise ContractError("actual capture total differs from the manifest")
            # Check every source again after all decodes, including an early
            # file changed while a later image was being decoded.
            for name, (snapshot, digest, length) in observed.items():
                maximum = MAX_PNG if name.endswith(".png") else 32 * 1024
                data, current = read_burst_file(burst_fd, name, maximum, minimum_mtime_ns)
                if current != snapshot or len(data) != length or sha256_bytes(data) != digest:
                    raise ContractError("capture source changed after decoding: " + name)
                del data
            current_raw, current = read_burst_file(
                parent_fd, "request-pixels-capture-complete.json", MAX_JSON, minimum_mtime_ns,
            )
            if current_raw != raw or current != receipt_identity:
                raise ContractError("capture manifest changed during verification")
            if (_snapshot(os.fstat(burst_fd)) != directory_identity
                    or _snapshot(os.stat("request-pixels-burst", dir_fd=parent_fd,
                                         follow_symlinks=False)) != directory_identity
                    or _snapshot(os.stat(parent, follow_symlinks=False))[:3] != parent_identity):
                raise ContractError("capture directory changed during verification")
        except OSError as error:
            raise ContractError("sealed capture directory/file is unavailable") from error
        finally:
            if burst_fd is not None:
                os.close(burst_fd)
            if parent_fd is not None:
                os.close(parent_fd)
        frames = validate_cycle(collector.frames)
        receipt = {
            **self.pins.companion_header("vizor.canonical-pixel-cycle.v1"),
            "surface": "request", "source": "actual-companion-uikit-burst-pixels",
            "frameCount": len(frames), "frames": frames, "framesSha256": frame_cycle_sha(frames),
            "attempts": evidence, "captureTriggerSha256": sha256_bytes(trigger_raw),
            "producerCaptureReceiptSha256": sha256_bytes(raw), "captureMethod": UIKIT_CAPTURE_METHOD,
            "producerLimits": value["limits"], "producerElapsedUs": value["elapsedUs"],
            "hostCaptureTiming": host_timing,
        }
        return frames, atomic_json(self.output / "request-pixel-cycle.json", receipt)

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
        origin = time.monotonic()
        deadline = origin + timeout
        index = 0
        screenshots: list[tuple[Path, dict]] = []

        # For a declared animated cycle, capture a burst before invoking Vision.
        # Decoding between screenshots can be slower than the 200 ms widget
        # cadence and would systematically skip ordinals.
        if expected is not None:
            maximum = min(512, len(expected) * 3 + 16)
            # Retained screenshot timing proxies were about 391..517 ms. Use a
            # quarter-frame grid above that range and visit distinct phases of
            # the known cycle. Absolute starts include capture cost instead of
            # adding a sleep to it. This remains finite sampling, not a promise
            # of coverage for every frame count or capture duration.
            grid = 0.2 / 4
            stride = 11
            while math.gcd(stride, len(expected) * 4) != 1:
                stride += 1
            schedule = {
                "strategy": "absolute capture starts on a quarter-frame grid",
                "originMonotonic": origin,
                "deadlineMonotonic": deadline,
                "displayFrameSeconds": 0.2,
                "gridSeconds": grid,
                "strideTicks": stride,
                "primaryFrameCount": len(expected),
                "maximumAttempts": maximum,
            }
            maximum_cost = 0.0
            overrun = False
            while time.monotonic() < deadline and index < maximum:
                planned = origin + index * stride * grid
                now = time.monotonic()
                if max(now, planned) + maximum_cost >= deadline:
                    break
                if now < planned:
                    time.sleep(planned - now)
                started = time.monotonic()
                if started >= deadline:
                    break
                index += 1
                screenshot = directory / f"attempt-{index:03d}.png"
                capture(screenshot)
                ended = time.monotonic()
                png = stable_read(screenshot, MAX_PNG)
                read_ended = time.monotonic()
                maximum_cost = max(maximum_cost, read_ended - started)
                overrun = read_ended > deadline
                attempt = {
                    "attempt": index,
                    "png": str(screenshot.relative_to(self.output)),
                    "pngSha256": sha256_bytes(png),
                    "scheduledStartMonotonic": planned,
                    "captureStartMonotonic": started,
                    "captureEndMonotonic": ended,
                    "captureReadEndMonotonic": read_ended,
                    "startLatenessSeconds": max(0.0, started - planned),
                    "withinCaptureWindow": not overrun,
                }
                attempts.append(attempt)
                screenshots.append((screenshot, attempt))
                if overrun:
                    break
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
                if attempt["withinCaptureWindow"]:
                    completed = collector.observe(decoded) or completed
            if not completed or overrun:
                failure = {
                    **self.pins.companion_header("vizor.canonical-pixel-cycle-failure.v1"),
                    "surface": surface,
                    "attempts": attempts,
                    "captureSchedule": schedule,
                    "captureDeadlineExceeded": overrun,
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
            **({"captureSchedule": schedule} if expected is not None else {}),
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
        self.profile = args.profile
        self.pins = SourcePins(
            args.namespace, args.run_id, args.network,
            args.vault_commit, args.vault_tree,
            args.companion_commit, args.companion_tree,
        )
        if self.profile not in ("ordinary", "voting-single", "voting-multi", *LINKED_TEX_CASES):
            raise ContractError("unsupported canonical profile")
        if self.profile in LINKED_TEX_CASES:
            linked_signed_phases(self.profile)
            if self.pins.network != "testnet" or args.fixture_root is None:
                raise ContractError("linked TEX requires Testnet and the actual native fixture root")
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
        if self.profile in ("voting-single", "voting-multi"):
            self.report["schema"] = "vizor.canonical-paired-voting-host-run.v1"
            self.report["profile"] = self.profile
            self.report["acceptanceScope"] = "actual-voting-app-pixels-original-signatures-native-persistence-Stored"
            del self.report["externalFixtureBroadcastVerification"]
            del self.report["producerProofVerification"]
        elif self.profile in LINKED_TEX_CASES:
            self.report["schema"] = "vizor.canonical-paired-linked-tex-host-run.v1"
            self.report["profile"] = self.profile
            self.report["acceptanceScope"] = "compact-request-pixels-native-original-verification-boundary-persisted-child-adoption-ack"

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
        if self.profile in ("voting-single", "voting-multi"):
            self._voting_preflight(pairing)
        elif self.profile in LINKED_TEX_CASES:
            fixture = self.args.fixture_root
            if not fixture.is_absolute() or fixture.is_symlink() or not fixture.is_dir():
                raise ContractError("linked fixture root must be the actual owned directory")
            self.fixture_root = fixture.resolve()
            self._linked_preflight(pairing)
        return pairing

    def start_apps(self) -> None:
        if self.profile in LINKED_TEX_CASES:
            self.android.prepare_linked(self.profile, self.pins)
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
        selection = (["-e", "canonicalLinkedCase", self.profile] if self.profile in LINKED_TEX_CASES else [])
        self.runner.start("vault-instrumentation", [
            self.args.adb, "-s", self.args.android_serial, "shell", "am", "instrument", "-w", "-r",
            "-e", "lane", "canonical-paired",
            "-e", "canonicalProfile", "ordinary" if self.profile in LINKED_TEX_CASES else self.profile,
            *selection,
            "-e", "namespace", self.pins.namespace,
            "-e", "network", self.pins.network,
            "-e", "vaultCommit", self.pins.vault_commit,
            "-e", "vaultTree", self.pins.vault_tree,
            "-e", "companionCommit", self.pins.companion_commit,
            "-e", "companionTree", self.pins.companion_tree,
            VAULT_INSTRUMENTATION,
        ])

    def _exchange_pairing(self) -> tuple[bytes, bytes, bytes]:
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
            **self.pins.vault_header("vault.canonical-paired-android-pairing-consumed.v1"),
            "pairingSha256": sha256_bytes(pairing),
            "pairingBytes": len(pairing),
            "accountFrameCount": len(account_frames),
            "accountTransportReceiptSha256": sha256_bytes(account_transport_raw),
            "captureReceiptSha256": sha256_bytes(account_pixels_raw),
        }
        self.android.write_json("pairing-consumed.json", pairing_consumed)

        return pairing, pairing_ready_raw, account_pixels_raw

    def run(self) -> None:
        pairing, pairing_ready_raw, account_pixels_raw = self._exchange_pairing()
        if self.profile in LINKED_TEX_CASES:
            self._run_linked(pairing, pairing_ready_raw, account_pixels_raw)
            return
        if self.profile != "ordinary":
            self._run_voting(pairing, pairing_ready_raw, account_pixels_raw)
            return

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
            **self.pins.vault_header("vault.canonical-paired-android-request.v1", include_run=True),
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
            **self.pins.vault_header("vault.canonical-paired-android-response-consumed.v1", include_run=True),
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
            self.pins.vault_header("vault.canonical-paired-android-complete.v1", include_run=True),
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

    def _linked_preflight(self, pairing: bytes) -> None:
        root = self.fixture_root
        info = root.lstat()
        if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o700):
            raise ContractError("linked fixture root is not one owned private directory")
        plan, plan_raw = stable_json(root / "plan.json")
        require_closed(plan, self.pins.fixture_header("vizor.current-paired-fixture-plan.v1", self.profile),
                       {"birthdayHeight", "chainTipHeight", "expectedPairingSha256", "endpoint",
                        "recipientAddress", "amountZatoshi", "funding"}, "linked native plan")
        require_exact_int(plan["amountZatoshi"], 10_000, "linked public payment amount")
        require_int(plan["birthdayHeight"], 1, 0xFFFFFFFF, "linked birthday")
        require_int(plan["chainTipHeight"], plan["birthdayHeight"], 0xFFFFFFFF, "linked chain tip")
        if (plan["expectedPairingSha256"] != sha256_bytes(pairing)
                or plan["funding"] != {"orchardNoteValues": [], "ironwoodNoteValues": [300_000]}
                or type(plan["funding"]["ironwoodNoteValues"][0]) is not int
                or not isinstance(plan["endpoint"], str)
                or not re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", plan["endpoint"])
                or not isinstance(plan["recipientAddress"], str)
                or not plan["recipientAddress"].startswith("textest1")):
            raise ContractError("linked native producer plan changed its closed case")
        if stable_read(self.input / "plan.json", MAX_JSON) != plan_raw:
            raise ContractError("linked app plan differs from the actual native fixture")
        connect, _ = stable_json(self.companion_output / "connect-import.json")
        require_closed(connect, self.pins.fixture_header("vizor.current-shared-connect-import.v1", self.profile),
                       {"accountUuid", "dbFileName", "birthdayHeight", "name", "address", "accountCommitment",
                        "pairingSha256", "captureReceiptSha256", "nativeAdmitted", "bundle", "storageNamespace", "pid"},
                       "linked actual Connect import")
        self.linked_account = require_string(connect["accountUuid"], 256, "linked Connect account")
        if (connect["nativeAdmitted"] is not True or connect["pairingSha256"] != sha256_bytes(pairing)
                or connect["bundle"] != COMPANION_BUNDLE
                or connect["storageNamespace"] != self.pins.namespace[:16]):
            raise ContractError("linked actual Connect identity changed")
        self.report["artifacts"]["fixturePlanSha256"] = sha256_bytes(plan_raw)

    def _run_linked(self, pairing: bytes, pairing_ready_raw: bytes, account_pixels_raw: bytes) -> None:
        original = self._linked_inputs("original-send")
        first = self._exchange_linked_phase(original, pairing, 0, None)
        exchanges = [first]
        pending = prepared = None
        if self.profile == "linked-tex-recovery":
            pending_value, pending_raw = self._linked_wait(self.companion_output, "original-pending.json")
            pending = validate_linked_tex_pending(pending_value, pending_raw, first["facts"], first["response"],
                first["acceptedRaw"], first["nativeReceiptRaw"], self.pins, native=first["native"])
            atomic_write(self.fixture_root / "original-pending.json", pending_raw)
            atomic_write(first["local"] / "original-pending.json", pending_raw)
            if (self.companion_output / "send-complete.json").exists():
                raise ContractError("unpaid original recovery operation claimed Sent")
            prepared_context = self._linked_inputs("recovery-prepared", first["facts"])
            value, prepared_raw = self._linked_wait(prepared_context["app"] / "output", "recovery-prepared-complete.json")
            prepared = validate_linked_tex_prepared(value, prepared_raw, prepared_context["facts"],
                prepared_context["native"], pending, self.pins)
            self._linked_prepared_absence(prepared_context["app"])
            atomic_write(prepared_context["fixture"] / "recovery-prepared-complete.json", prepared_raw)
            atomic_write(prepared_context["local"] / "recovery-prepared-complete.json", prepared_raw)
            resumed = self._linked_inputs("recovery-resumed", first["facts"])
            validate_linked_tex_resume(resumed["facts"], resumed["native"], resumed["request"],
                prepared_context["facts"], prepared_context["native"], prepared_context["request"], prepared, pending)
            exchanges.append(self._exchange_linked_phase(resumed, pairing, 1, first["completeRaw"]))
        final = exchanges[-1]
        complete_raw = self._complete_linked_android(pairing, exchanges)
        value, result_raw = self._linked_wait(
            final["app"] / "output", "send-complete.json", android_terminal_verified=True)
        validate_linked_tex_result(value, final["facts"], final["response"], final["acceptedRaw"],
                                  final["nativeReceiptRaw"], self.pins, native=final["native"], prepared=prepared)
        atomic_write(final["fixture"] / "send-complete.json", result_raw)
        atomic_write(final["local"] / "send-complete.json", result_raw)
        # A successful app result cannot replace the fixture's actual signature,
        # submitted-payload/dependency and paid-member validation.
        loopback, loopback_raw = self._linked_wait(
            self.fixture_root, "loopback-complete.json", android_terminal_verified=True)
        validate_linked_loopback(loopback, self.pins, self.profile, value["result"]["txid"])
        final_tx = stable_read(self.fixture_root / "captured-final.tx", MAX_CBOR, minimum_mtime_ns=self.started_ns)
        if sha256_bytes(final_tx) != loopback["rawSha256"]:
            raise ContractError("linked actual paid child bytes changed after fixture validation")
        atomic_write(self.output / "loopback-complete.json", loopback_raw)
        atomic_write(self.output / "captured-final.tx", final_tx)
        capture_names = ["captured-parent.tx", "captured-original-child.tx"]
        if self.profile == "linked-tex-recovery": capture_names.append("captured-replacement-child.tx")
        captures = []
        for name in capture_names:
            raw = stable_read(self.fixture_root / name, MAX_CBOR, minimum_mtime_ns=self.started_ns)
            atomic_write(self.output / name, raw)
            captures.append({"file": name, "bytes": len(raw), "sha256": sha256_bytes(raw),
                "disposition": "refused" if name == "captured-original-child.tx" and pending else "accepted"})
        if final_tx != stable_read(self.fixture_root / capture_names[-1], MAX_CBOR):
            raise ContractError("paid payload differs from the fixture's checked child")
        fixture_exit, fixture_exit_raw = self._linked_wait(
            self.fixture_root.parent, "fixture-exit.json", android_terminal_verified=True)
        require_closed(fixture_exit, self.pins.companion_header("vizor.canonical-linked-fixture-exit.v1"),
                       {"case", "pid", "exitCode", "executableSha256"}, "actual linked fixture exit")
        fixture_process, _ = stable_json(self.fixture_root.parent / "fixture-process.json")
        require_exact_int(fixture_exit["exitCode"], 0, "linked native fixture exit")
        require_int(fixture_exit["pid"], 2, (1 << 31)-1, "linked native fixture PID")
        if (fixture_exit["case"] != self.profile or fixture_process.get("pid") != fixture_exit["pid"]
                or fixture_process.get("source") != self.pins.companion_commit
                or fixture_process.get("executableSha256") != fixture_exit["executableSha256"]):
            raise ContractError("linked fixture did not exit from its actual source/executable")
        require_sha(fixture_exit["executableSha256"], "actual linked fixture executable")
        atomic_write(self.output / "fixture-exit.json", fixture_exit_raw)
        if pending is not None:
            self._linked_prepared_absence(prepared_context["app"])
            if stable_read(prepared_context["app"] / "output/native-recovery-request-r0.cbor", MAX_CBOR) != prepared_context["request"]:
                raise ContractError("Prepared bytes changed after resumed signing")
        self.report.update(status="passed", ownerRequestId=final["native"]["owner"],
            accountUuid=final["native"]["accountUuid"], txid=value["result"]["txid"],
            signedPhases=list(linked_signed_phases(self.profile)), loopbackAttempts=captures,
            externalFixtureBroadcastVerification="actual-source-bound-loopback-receipt-consumed",
            producerProofVerification="actual-native-accept-and-checkpoint-or-recovery-completion-observed",
            lifecycle={"companionLeftResidentAfterTerminalReceipt": True, "vaultInstrumentationFinished": True,
                       "vaultInstrumentationCode": -1, "vaultRetainedOwnerPhase": "IDLE"})
        self.report["receipts"] = {
            "pairingReadySha256": sha256_bytes(pairing_ready_raw), "accountPixelSha256": sha256_bytes(account_pixels_raw),
            "phases": [{"phase": e["phase"], **e["receipts"]} for e in exchanges],
            "vaultGlobalCompleteSha256": sha256_bytes(complete_raw), "sendCompleteSha256": sha256_bytes(result_raw),
            "loopbackCompleteSha256": sha256_bytes(loopback_raw), "fixtureExitSha256": sha256_bytes(fixture_exit_raw)}

    def _complete_linked_android(self, pairing: bytes, exchanges: list[dict]) -> bytes:
        # Android may exit after its final Home; prove that terminal before
        # waiting for independent Companion, fixture and caller completion.
        complete, complete_raw = self._android_wait("complete.json")
        validate_linked_global_complete(
            complete, self.pins, self.profile, [e["completeRaw"] for e in exchanges])
        process_outputs = self.runner.finish()
        validate_linked_android_instrumentation(
            process_outputs["vault-instrumentation"], self.pins, self.profile,
            sha256_bytes(pairing), exchanges, complete_raw)
        atomic_write(self.output / "vault-global-complete.json", complete_raw)
        return complete_raw

    @staticmethod
    def _linked_prepared_absence(app: Path) -> None:
        forbidden = ("request-export.json", "native-accepted-r0.json", "native-checkpoint.json",
                     "native-recovery-accepted-r0.json", "native-recovery-complete.json", "transport-ready.json",
                     "response-ready.json", "send-complete.json")
        if any(os.path.lexists(app / "output" / name) for name in forbidden) or any(
            os.path.lexists(app / "input" / name) for name in ("request-confirmed.json", "request-reassembled.cbor",
                "response-input.json", "response.cbor", "android-response-consumed.json", "response-consumed-staged.json")):
            raise ContractError("request-only Prepared phase acquired a signing or delivery artifact")

    def _linked_wait(
        self, root: Path, name: str, *, android=None, android_terminal_verified: bool = False,
    ) -> tuple[dict, bytes]:
        if android is not None:
            predicate = lambda: android.json(name, missing_ok=True)
        else:
            path = root / name
            predicate = lambda: stable_json(path, minimum_mtime_ns=self.started_ns) if path.exists() else None
        return wait_for(predicate, f"linked {root.name}/{name}", 300,
                        None if android_terminal_verified
                        else lambda: self.runner.require_alive("vault-instrumentation"))

    def _linked_inputs(self, phase: str, original: dict | None = None) -> dict:
        app = linked_phase_root(self.companion, phase)
        fixture = linked_phase_root(self.fixture_root, phase)
        out = app / "output"
        saved = phase != "original-send"
        request_name = "native-recovery-request-r0.cbor" if saved else "native-request-r0.cbor"
        export_name = "native-recovery-export-r0.json" if saved else "native-export-r0.json"
        exported, exported_raw = self._linked_wait(out, export_name)
        # The existing outer caller/helper owns cold-phase directory creation.
        # Creating it while waiting would race snapshot_linked_phase's mkdir.
        if fixture.is_symlink() or not fixture.is_dir():
            raise ContractError("linked fixture phase was not staged by its owner")
        if phase != "original-send" and (stable_read(fixture / "plan.json", MAX_JSON) !=
                stable_read(self.fixture_root / "plan.json", MAX_JSON) or
                stable_read(app / "input/plan.json", MAX_JSON) != stable_read(fixture / "plan.json", MAX_JSON)):
            raise ContractError("linked cold phase changed the actual unchanged plan")
        request = stable_read(out / request_name, MAX_CBOR, minimum_mtime_ns=self.started_ns)
        # Actual native bytes trigger independent fixture validation. Facts must
        # not be awaited before this create-once handoff (a circular wait).
        staged = {export_name: exported_raw, request_name: request}
        transport = transport_raw = None
        if phase != "recovery-prepared":
            transport, transport_raw = self._linked_wait(out, "request-export.json")
            staged["request-export.json"] = transport_raw
        if phase == "original-send":
            _, producer_raw = self._linked_wait(out, "producer-plan-evidence.json")
            staged["producer-plan-evidence.json"] = producer_raw
        for name, raw in staged.items():
            atomic_write(fixture / name, raw)
        value, facts_raw = self._linked_wait(fixture, "linked-tex-facts.json")
        facts = validate_linked_tex_facts(value, facts_raw, request, self.pins,
                                          self.profile, phase, original=original)
        native = validate_linked_tex_export(exported, request, exported_raw, facts, self.pins)
        if facts["accountUuid"] != self.linked_account:
            raise ContractError("linked request is not the actual Connect account")
        expected = str((out / request_name).absolute())
        if exported["requestArtifactPath"] != expected:
            raise ContractError("linked native request escaped the exact phase")
        local = self.output / phase
        local.mkdir(mode=0o700)
        for name, raw in {**staged, "linked-tex-facts.json": facts_raw}.items():
            atomic_write(local / name, raw)
        return {"phase": phase, "app": app, "fixture": fixture, "local": local,
                "facts": facts, "factsRaw": facts_raw, "native": native,
                "request": request, "exportRaw": exported_raw, "expectedPath": expected,
                "transport": transport, "transportRaw": transport_raw}

    def _exchange_linked_phase(
        self, context: dict, pairing: bytes, index: int, previous_complete_raw: bytes | None,
    ) -> dict:
        phase, facts, native = context["phase"], context["facts"], context["native"]
        app, fixture, local = context["app"], context["fixture"], context["local"]
        request = context["request"]
        export, export_raw = context["transport"], context["transportRaw"]
        frames = validate_request_export(export, request, export_raw, native,
                                         sha256_bytes(pairing), self.pins)
        if (export["companionRequestArtifactPath"] != context["expectedPath"]
                or len(frames) != facts["requestPrimaryParts"]):
            raise ContractError("linked displayed request changed artifact or primary count")
        pixel = PixelVerifier(self.runner, self.args.pixel_decoder, local, self.pins)
        pixel_frames, request_pixels_raw = pixel.capture_cycle(
            "request", self._capture_ios, frames, timeout=request_pixel_budget(len(frames)))
        reconstructed, request_transport_raw = transport_decode(
            self.runner, self.args.transport_decoder, local, "request", pixel_frames, request)
        confirmed = {**self.pins.companion_header("vizor.canonical-request-confirmed.v1"),
            "ownerRequestId": native["owner"], "roundIndex": 0, "requestSha256": native["requestSha"],
            "requestBytes": len(request), "nativeExportReceiptSha256": native["receiptSha"],
            "requestExportSha256": sha256_bytes(export_raw),
            "requestTransportReceiptSha256": sha256_bytes(request_transport_raw)}
        atomic_write(app / "input/request-reassembled.cbor", reconstructed)
        confirmed_raw = atomic_json(app / "input/request-confirmed.json", confirmed)
        atomic_write(fixture / "request-reassembled.cbor", reconstructed)
        atomic_write(fixture / "request-confirmed.json", confirmed_raw)
        android = self.android.linked_phase(phase)
        android.write_json("linked-phase-open.json", {
            **self.pins.vault_header("vault.canonical-paired-android-linked-phase.v1", include_run=True),
            "case": self.profile, "phase": phase, "phaseIndex": index,
            "priorPhaseCompleteSha256": sha256_bytes(previous_complete_raw) if previous_complete_raw else None,
            "pairingSha256": sha256_bytes(pairing), "ownerRequestId": native["owner"],
            "requestSha256": native["requestSha"], "nativeExportReceiptSha256": native["receiptSha"]})
        android.write("request.cbor", request)
        android.write_json("request.json", {
            **self.pins.vault_header("vault.canonical-paired-android-request.v1", include_run=True),
            "source": "companion-native-signing-round", "ownerRequestId": native["owner"],
            "roundIndex": 0, "nativeExportReceiptSha256": native["receiptSha"],
            "companionRequestArtifactPath": context["expectedPath"], "pairingSha256": sha256_bytes(pairing),
            "requestSha256": native["requestSha"], "requestBytes": len(request),
            "requestFrameCount": len(frames), "fragmentDataBytes": 200,
            "requestTransportReceiptSha256": sha256_bytes(request_transport_raw), "frames": frames})
        ready, ready_raw = self._linked_wait(app, "response-ready.json", android=android)
        response_frames = validate_response_ready(ready, native, frames, self.pins)
        crops = validate_android_pixel_evidence(ready["pixelEvidence"], response_frames)
        displayed, response_pixels_raw = pixel.verify_android_crops(android, crops, response_frames)
        receipts = persist_response_receipts(local, ready_raw, response_pixels_raw)
        response, response_transport_raw = transport_decode(
            self.runner, self.args.transport_decoder, local, "response", displayed)
        atomic_write(app / "input/response.cbor", response)
        response_input_raw = atomic_json(app / "input/response-input.json", {
            **self.pins.companion_header("vizor.canonical-response-input.v1"),
            "ownerRequestId": native["owner"], "roundIndex": 0, "requestSha256": native["requestSha"],
            "nativeExportReceiptSha256": native["receiptSha"], "responseSha256": sha256_bytes(response),
            "responseBytes": len(response), "responseFrameCount": len(response_frames), "frames": response_frames,
            "source": "vault-app-pixel-frames", "captureReceiptSha256": receipts["captureReceiptSha256"],
            "responseTransportReceiptSha256": sha256_bytes(response_transport_raw)})
        atomic_write(fixture / "response-input.json", response_input_raw)
        saved = phase == "recovery-resumed"
        accepted_name = "native-recovery-accepted-r0.json" if saved else "native-accepted-r0.json"
        native_name = "native-recovery-complete.json" if saved else "native-checkpoint.json"
        accepted, accepted_raw = self._linked_wait(app / "output", accepted_name)
        completed, completed_raw = self._linked_wait(app / "output", native_name)
        transport, transport_raw = self._linked_wait(app / "output", "transport-ready.json")
        if saved:
            validate_linked_tex_recovery_complete(accepted, completed, transport, accepted_raw,
                                                  completed_raw, facts, native, response, self.pins)
        else:
            validate_native_completion(accepted, completed, transport, native, response,
                                        accepted_raw, completed_raw, self.pins)
        # These are observations of actual native verification. The fixture
        # independently verifies the compact response and actual submitted effects.
        for name, raw in ((accepted_name, accepted_raw), (native_name, completed_raw),
                          ("transport-ready.json", transport_raw), ("response.cbor", response)):
            atomic_write(fixture / name, raw)
            if name != "response.cbor": atomic_write(local / name, raw)
        consumed = {
            **self.pins.vault_header("vault.canonical-paired-android-recovery-response-consumed.v1" if saved
                                     else "vault.canonical-paired-android-response-consumed.v1", include_run=True),
            "ownerRequestId": native["owner"], "roundIndex": 0, "requestSha256": native["requestSha"],
            "responseFramesSha256": frame_cycle_sha(response_frames), "responseFrameCount": len(response_frames),
            "responseSha256": sha256_bytes(response), "responseBytes": len(response),
            "responseTransportReceiptSha256": sha256_bytes(response_transport_raw),
            "companionNativeAccepted": True, "nativeReceiptSha256": sha256_bytes(completed_raw)}
        if saved:
            consumed.update(case=self.profile, phase=phase, nativeExportReceiptSha256=native["receiptSha"],
                            nativeAcceptedReceiptSha256=sha256_bytes(accepted_raw),
                            transportReadyReceiptSha256=sha256_bytes(transport_raw))
        else:
            consumed.update(preparedOperationId=native["owner"], checkpointOperationId=native["owner"])
        consumed_raw = android.write_json("response-consumed.json", consumed)
        atomic_write(app / "input/android-response-consumed.json", consumed_raw)
        staged = {**self.pins.companion_header("vizor.canonical-recovery-response-consumed-staged.v1" if saved
                                              else "vizor.canonical-response-consumed-staged.v1"),
                  "ownerRequestId": native["owner"], "roundIndex": 0, "requestSha256": native["requestSha"],
                  "responseSha256": sha256_bytes(response), "nativeReceiptSha256": sha256_bytes(completed_raw),
                  "consumedReceiptSha256": sha256_bytes(consumed_raw)}
        if saved: staged.update(case=self.profile, phase=phase)
        staged_raw = atomic_json(app / "input/response-consumed-staged.json", staged)
        complete, complete_raw = self._linked_wait(app, "linked-phase-complete.json", android=android)
        validate_linked_phase_complete(complete, self.pins, self.profile, phase, index,
                                       native, sha256_bytes(response))
        for name, raw in (("linked-phase-complete.json", complete_raw),
                          ("android-response-consumed.json", consumed_raw),
                          ("response-consumed-staged.json", staged_raw)):
            atomic_write(local / name, raw)
            atomic_write(fixture / name, raw)
        return {**context, "requestFrames": frames, "responseFrames": response_frames,
                "response": response, "responseSha": sha256_bytes(response),
                "acceptedRaw": accepted_raw, "nativeReceiptRaw": completed_raw,
                "completeRaw": complete_raw, "receipts": {
                    "factsSha256": sha256_bytes(context["factsRaw"]),
                    "nativeExportSha256": native["receiptSha"], "requestExportSha256": sha256_bytes(export_raw),
                    "requestPixelSha256": sha256_bytes(request_pixels_raw),
                    "responsePixelSha256": sha256_bytes(response_pixels_raw),
                    "nativeAcceptedSha256": sha256_bytes(accepted_raw),
                    "nativeReceiptSha256": sha256_bytes(completed_raw),
                    "transportReadySha256": sha256_bytes(transport_raw),
                    "vaultPhaseCompleteSha256": sha256_bytes(complete_raw)}}

    def _fixture_wait(self, name: str) -> tuple[dict, bytes]:
        return wait_for(
            lambda: stable_json(self.fixture_root / name, minimum_mtime_ns=self.started_ns)
                if (self.fixture_root / name).exists() else None,
            f"genuine voting producer {name}", 300,
        )

    def _voting_preflight(self, pairing: bytes) -> None:
        if self.args.fixture_root is None or self.args.voting_verifier is None:
            raise ContractError("voting requires its actual fixture root and prebuilt verifier")
        root = self.args.fixture_root.absolute()
        info = root.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise ContractError("voting fixture root is not one owned private directory")
        self.fixture_root = root.resolve()
        verifier = self.args.voting_verifier
        if not verifier.is_file() or verifier.is_symlink() or not os.access(verifier, os.X_OK):
            raise ContractError("voting verifier is not one prebuilt executable")
        plan, plan_raw = stable_json(self.fixture_root / "plan.json")
        self.voting_plan = validate_voting_plan(plan, self.pins, self.profile, sha256_bytes(pairing))
        app_plan, _ = stable_json(self.input / "plan.json")
        validate_voting_plan(app_plan, self.pins, self.profile, sha256_bytes(pairing))
        if canonical_json(plan) != canonical_json(app_plan):
            raise ContractError("app plan differs from the genuine producer plan")
        connect, connect_raw = stable_json(self.companion_output / "connect-import.json")
        require_closed(connect, self.pins.fixture_header("vizor.current-shared-connect-import.v1", self.profile), {
            "accountUuid", "dbFileName", "birthdayHeight", "name", "address", "accountCommitment",
            "pairingSha256", "captureReceiptSha256", "nativeAdmitted", "bundle", "storageNamespace", "pid",
        }, "actual Connect import")
        account = require_string(connect["accountUuid"], 256, "actual connected account")
        filename = require_string(connect["dbFileName"], 256, "actual connected DB filename")
        if Path(filename).name != filename or filename in (".", ".."):
            raise ContractError("actual Connect DB filename escaped support directory")
        if (connect["nativeAdmitted"] is not True or connect["bundle"] != COMPANION_BUNDLE
                or connect["storageNamespace"] != self.pins.namespace[:16]
                or connect["pairingSha256"] != sha256_bytes(pairing)):
            raise ContractError("actual Connect import changed account isolation/pairing")
        require_exact_int(connect["birthdayHeight"], plan["birthdayHeight"], "connected birthday")
        require_sha(connect["accountCommitment"], "connected account commitment")
        require_sha(connect["captureReceiptSha256"], "Connect pixel receipt")
        require_int(connect["pid"], 1, 2**31 - 1, "Connect PID")
        staged, _ = stable_json(self.input / "funded-db-staged.json")
        require_closed(staged, self.pins.fixture_header("vizor.current-shared-funded-db-staged.v1", self.profile), {
            "accountUuid", "dbFileName", "fundedDbSha256", "fundedDbBytes", "connectReceiptSha256",
            "fundingReceiptSha256", "appPhaseExited",
        }, "funded connected DB staging")
        actual_db = self.companion.parent.parent / filename
        funded = stable_read(actual_db, MAX_DB)
        require_exact_int(staged["fundedDbBytes"], len(funded), "funded actual DB bytes")
        if (staged["accountUuid"] != account or staged["dbFileName"] != filename
                or staged["connectReceiptSha256"] != sha256_bytes(connect_raw)
                or staged["fundedDbSha256"] != sha256_bytes(funded)
                or staged["appPhaseExited"] is not True):
            raise ContractError("funded staging changed the actual connected account")
        require_sha(staged["fundingReceiptSha256"], "actual funding receipt")
        self.voting_context = VotingNativeContext(account,
            "main" if self.pins.network == "mainnet" else "test", self.voting_plan["roundId"],
            "paired-voting-" + self.pins.run_id, tuple(self.voting_plan["bundleIndices"]))
        self.connected = connect
        self.sidecar = Path(str(actual_db) + ".voting")
        if (self.input / "voting-stored-check.json").exists():
            raise ContractError("voting input contains a stale Stored result")
        if any(os.path.lexists(path) for path in (
            self.input / "request-pixels-capture-start.json",
            self.companion_output / "request-pixels-capture-complete.json",
            self.companion_output / "request-pixels-burst",
        )):
            raise ContractError("voting exchange contains stale pixel-burst artifacts")
        for name in ("voting-export-ready.json", "producer-originals.json", "native-voting-export-r0.json",
                     "prepared-sidecar-staged.json", "completed-sidecar-staged.json", "response.cbor",
                     "voting-stored-check.json", "voting-complete.json", "fixture-check-complete.json", "stop"):
            if (self.fixture_root / name).exists() or (self.companion_output / name).exists():
                raise ContractError("voting exchange contains stale owner/result artifacts")
        self.report["artifacts"].update({"votingVerifierSha256": sha256_path(verifier),
                                        "genuineVotingPlanSha256": sha256_bytes(plan_raw)})

    def _voting_ready(
        self, phase: str, native: VotingNativeExport, completion_raw: bytes | None = None,
    ) -> tuple[dict, bytes]:
        if phase not in {"export", "native-complete"} or (
                (phase == "native-complete") != (completion_raw is not None)):
            raise ContractError("invalid voting ready phase")
        name = "voting-export-ready.json" if phase == "export" else "voting-native-complete-ready.json"
        value, raw = self._local_wait(name)
        fields = {"accountUuid", "ownerRequestId"}
        fields |= {"dbFileName", "nativeExportReceiptSha256", "requestSha256"} if phase == "export" else {
            "nativeCompletionReceiptSha256"}
        schema = "vizor.current-paired-voting-" + phase + "-ready.v1"
        require_closed(value, self.pins.fixture_header(schema, self.profile), fields, name)
        if (value["accountUuid"] != native.prepared.context.account_uuid
                or value["ownerRequestId"] != native.prepared.owner):
            raise ContractError("idle voting boundary changed native owner")
        if phase == "export":
            if (value["dbFileName"] != self.connected["dbFileName"]
                    or value["nativeExportReceiptSha256"] != native.receipt_sha
                    or value["requestSha256"] != native.request_sha):
                raise ContractError("idle producer boundary changed actual source DB/export")
        elif value["nativeCompletionReceiptSha256"] != sha256_bytes(completion_raw):
            raise ContractError("idle completed boundary changed the native completion")
        atomic_write(self.fixture_root / name, raw)
        return value, raw

    def _verify_voting_pixels_response(
        self, native: VotingNativeExport, pairing: bytes, request: bytes, response: bytes,
        originals: tuple[VotingProducerOriginal, ...],
    ) -> tuple[dict, bytes]:
        root = self.output / "voting-verification"
        root.mkdir(mode=0o700)
        paths = []
        for name, data in (("pairing.cbor", pairing), ("request.cbor", request), ("response.cbor", response)):
            path = root / name
            atomic_write(path, data)
            paths.append(path)
        for original in originals:
            if stable_read(original.path, MAX_ORIGINAL) != original.data:
                raise ContractError("producer original changed before independent verification")
            path = root / f"original-{original.ordinal}.pczt"
            atomic_write(path, original.data)
            paths.append(path)
        result = self.command([self.args.voting_verifier, *paths], timeout=60)
        if result.stderr:
            raise ContractError("dynamic voting verifier wrote stderr")
        try:
            value = json.loads(result.stdout)
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise ContractError("dynamic voting verifier did not emit one receipt") from error
        validate_voting_verification(value, native, pairing, response, originals, self.pins,
                                     self.voting_plan, self.connected["accountCommitment"])
        for original, path in zip(originals, paths[3:]):
            if (stable_read(original.path, MAX_ORIGINAL) != original.data
                    or stable_read(path, MAX_ORIGINAL) != original.data):
                raise ContractError("actual original bytes changed during SDK verification")
        raw = atomic_write(root / "verification.json", result.stdout)
        return value, raw

    def _voting_pages(self) -> list[dict]:
        root = self.output / "companion-pages"
        root.mkdir(mode=0o700)
        records = []
        for page in ("request", "scanner", "progress"):
            stem = f"{self.profile}-{page}"
            source = self.companion_output / f"capture-{stem}"
            png = stable_read(source / f"{stem}.png", MAX_PNG, minimum_mtime_ns=self.started_ns)
            metadata, metadata_raw = stable_json(source / f"{stem}.json", minimum_mtime_ns=self.started_ns)
            verify_png_header(png)
            fields = {"syntheticOnly", "renderer", "formFactor", "theme", "logicalViewport",
                      "devicePixelRatio", "nativeInsets", "textScale"}
            if (set(metadata) != fields or metadata["syntheticOnly"] is not True
                    or metadata["formFactor"] != "mobile" or metadata["theme"] != "dark"
                    or metadata["renderer"] != "native UIKit after a settled route and later rasterized frame"):
                raise ContractError("Companion page capture is not its actual native mobile surface")
            atomic_write(root / f"{stem}.png", png)
            atomic_write(root / f"{stem}.json", metadata_raw)
            records.append({"page": page, "png": f"companion-pages/{stem}.png",
                "pngSha256": sha256_bytes(png), "metadataSha256": sha256_bytes(metadata_raw)})
        return records

    def _voting_request_pixels(
        self, native: VotingNativeExport, request: bytes, frames: list[str], export_raw: bytes,
    ) -> tuple[list[str], bytes, dict]:
        start_path = self.input / "request-pixels-capture-start.json"
        receipt_path = self.companion_output / "request-pixels-capture-complete.json"
        if any(os.path.lexists(path) for path in (
            start_path, receipt_path, self.companion_output / "request-pixels-burst",
        )):
            raise ContractError("pixel burst already exists before its fresh trigger")
        trigger = voting_burst_trigger(native, request, export_raw, frames,
                                       self.pins, self.profile, secrets.token_hex(32))
        trigger_raw = canonical_json(trigger)
        origin = time.monotonic()
        deadline = origin + voting_burst_limits(len(frames))["windowUs"] / 1_000_000
        minimum_mtime_ns = time.time_ns()
        timing = {"originMonotonic": origin, "deadlineMonotonic": deadline,
                  "captureTriggerSha256": sha256_bytes(trigger_raw)}
        self.report.setdefault("artifacts", {})["votingPixelArrival"] = timing
        # The acquisition deadline starts before either publication or copying.
        atomic_write(start_path, trigger_raw)
        atomic_write(self.output / start_path.name, trigger_raw)
        descriptor = None
        try:
            descriptor = os.open(self.companion_output, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            # Publishing the required child directory changes the parent's
            # link count without changing which directory owns the receipt.
            parent_identity = _snapshot(os.fstat(descriptor))[:3]
            while time.monotonic() < deadline:
                if os.path.lexists(receipt_path):
                    raw, identity = read_burst_file(
                        descriptor, receipt_path.name, MAX_JSON, minimum_mtime_ns,
                    )
                    timing["receiptReadMonotonic"] = time.monotonic()
                    timing["producerReceiptSha256"] = sha256_bytes(raw)
                    atomic_write(self.output / receipt_path.name, raw)
                    validate_voting_burst(raw, trigger, trigger_raw)
                    timing["receiptValidatedMonotonic"] = time.monotonic()
                    timing["withinWindow"] = timing["receiptValidatedMonotonic"] <= deadline
                    if not timing["withinWindow"]:
                        raise ContractError("UIKit burst manifest arrived after the absolute capture deadline")
                    if _snapshot(os.stat(self.companion_output, follow_symlinks=False))[:3] != parent_identity:
                        raise ContractError("capture output directory changed during arrival")
                    break
                self.runner.require_alive("vault-instrumentation")
                time.sleep(max(0.0, min(.05, deadline - time.monotonic())))
            else:
                timing["withinWindow"] = False
                raise ContractError("timed out waiting for in-window UIKit burst manifest")
        except OSError as error:
            raise ContractError("UIKit burst output directory is unavailable") from error
        finally:
            if descriptor is not None:
                os.close(descriptor)
        decoded, coverage_raw = self.pixel.verify_uikit_burst(
            self.companion_output, raw, trigger, trigger_raw, identity,
            minimum_mtime_ns, timing, frames,
        )
        return decoded, coverage_raw, {
            "requestCaptureTriggerSha256": sha256_bytes(trigger_raw),
            "requestProducerCaptureSha256": sha256_bytes(raw),
        }

    def _run_voting(self, pairing: bytes, pairing_ready_raw: bytes, account_pixels_raw: bytes) -> None:
        exported, exported_raw = self._local_wait("native-voting-export-r0.json")
        request = stable_read(self.companion_output / "native-request-r0.cbor", MAX_CBOR,
                              minimum_mtime_ns=self.started_ns)
        native = validate_native_voting_export(exported, request, exported_raw, self.pins,
                                               self.voting_context, self.profile)
        identity = native.transport_identity()
        expected_path = str(self.companion_output / "native-request-r0.cbor")
        if exported["requestArtifactPath"] != expected_path:
            raise ContractError("native voting request escaped the actual exchange")
        export, export_raw = self._local_wait("request-export.json")
        frames = validate_request_export(export, request, export_raw, identity,
                                         sha256_bytes(pairing), self.pins, profile=self.profile)
        if export["companionRequestArtifactPath"] != expected_path:
            raise ContractError("voting display uses a different native artifact")
        for name, data in (("native-voting-export-r0.json", exported_raw), ("native-request-r0.cbor", request)):
            atomic_write(self.fixture_root / name, data)
        _, ready_raw = self._voting_ready("export", native)
        prepared_stage_raw = stage_voting_sidecar(self.sidecar, self.fixture_root, "prepared",
            self.pins, self.profile, native, ready_raw)
        originals_value, originals_raw = self._fixture_wait("producer-originals.json")
        originals = validate_voting_originals(originals_value, native, self.pins, self.profile, self.fixture_root)
        atomic_write(self.output / "producer-originals.json", originals_raw)
        pixel_frames, request_pixels_raw, capture_receipts = self._voting_request_pixels(
            native, request, frames, export_raw,
        )
        reconstructed, request_transport_raw = transport_decode(self.runner, self.args.transport_decoder,
            self.output, "request", pixel_frames, request)
        confirmed = {**self.pins.companion_header("vizor.canonical-request-confirmed.v1"),
            "ownerRequestId": identity["owner"], "roundIndex": 0, "requestSha256": native.request_sha,
            "requestBytes": len(request), "nativeExportReceiptSha256": native.receipt_sha,
            "requestExportSha256": sha256_bytes(export_raw),
            "requestTransportReceiptSha256": sha256_bytes(request_transport_raw)}
        atomic_write(self.input / "request-reassembled.cbor", reconstructed)
        atomic_json(self.input / "request-confirmed.json", confirmed)
        self.android.write("request.cbor", request)
        self.android.write_json("request.json", {
            **self.pins.vault_header("vault.canonical-paired-android-request.v1", include_run=True),
            "source": "companion-native-voting-signing-round", "ownerRequestId": identity["owner"],
            "roundIndex": 0, "nativeExportReceiptSha256": native.receipt_sha,
            "companionRequestArtifactPath": expected_path, "pairingSha256": sha256_bytes(pairing),
            "requestSha256": native.request_sha, "requestBytes": len(request),
            "requestFrameCount": len(frames), "fragmentDataBytes": 200,
            "requestTransportReceiptSha256": sha256_bytes(request_transport_raw), "frames": frames,
        })
        response_ready, response_ready_raw = self._android_wait("response-ready.json")
        response_frames = validate_response_ready(response_ready, identity, frames, self.pins)
        crops = validate_android_pixel_evidence(response_ready["pixelEvidence"], response_frames)
        displayed_frames, response_pixels_raw = self.pixel.verify_android_crops(self.android, crops, response_frames)
        response_receipts = persist_response_receipts(self.output, response_ready_raw, response_pixels_raw)
        response, response_transport_raw = transport_decode(self.runner, self.args.transport_decoder,
            self.output, "response", displayed_frames)
        verified, verified_raw = self._verify_voting_pixels_response(native, pairing, request, response, originals)
        atomic_write(self.fixture_root / "response.cbor", response)
        atomic_write(self.input / "response.cbor", response)
        atomic_json(self.input / "response-input.json", {
            **self.pins.companion_header("vizor.canonical-response-input.v1"),
            "ownerRequestId": identity["owner"], "roundIndex": 0, "requestSha256": native.request_sha,
            "nativeExportReceiptSha256": native.receipt_sha, "responseSha256": sha256_bytes(response),
            "responseBytes": len(response), "responseFrameCount": len(response_frames), "frames": response_frames,
            "source": "vault-app-pixel-frames", "captureReceiptSha256": response_receipts["captureReceiptSha256"],
            "responseTransportReceiptSha256": sha256_bytes(response_transport_raw),
        })
        accepted, accepted_raw = self._local_wait("native-voting-accept-r0.json")
        completed, completed_raw = self._local_wait("native-voting-completion.json")
        rows = validate_native_voting_completion(accepted, completed, accepted_raw,
            native, response, self.pins, self.profile)
        for original, (index, _, sighash, rk) in zip(originals, rows):
            if (index, sighash, rk) != (original.bundle_index, original.sighash, original.rk):
                raise ContractError("stored native tuple changed its actual original sighash/key")
        self.report["companionScreens"] = self._voting_pages()
        _, completed_ready_raw = self._voting_ready("native-complete", native, completed_raw)
        for name, data in (("native-voting-accept-r0.json", accepted_raw),
                           ("native-voting-completion.json", completed_raw)):
            atomic_write(self.fixture_root / name, data)
        completed_stage_raw = stage_voting_sidecar(self.sidecar, self.fixture_root, "completed",
            self.pins, self.profile, native, completed_ready_raw, completed_raw)
        stored, stored_raw = self._fixture_wait("voting-stored-check.json")
        completed_snapshot = stable_read(self.fixture_root / "completed-sidecar-snapshot.db", MAX_DB)
        validate_voting_stored(stored, native, response, completed_raw, originals_raw, rows,
                               self.pins, self.profile, completed_snapshot)
        # The same response remains redisplayable until actual native persistence and Stored pass.
        self.android.write_json("response-consumed.json", {
            **self.pins.vault_header("vault.canonical-paired-android-response-consumed.v1", include_run=True),
            "ownerRequestId": identity["owner"], "roundIndex": 0, "requestSha256": native.request_sha,
            "responseFramesSha256": frame_cycle_sha(response_frames), "responseFrameCount": len(response_frames),
            "responseSha256": sha256_bytes(response), "responseBytes": len(response),
            "responseTransportReceiptSha256": sha256_bytes(response_transport_raw),
            "companionNativeAccepted": True, "preparedOperationId": identity["owner"],
            "checkpointOperationId": identity["owner"], "nativeReceiptSha256": sha256_bytes(completed_raw),
        })
        atomic_write(self.input / "voting-stored-check.json", stored_raw)
        complete, complete_raw = self._android_wait("complete.json")
        require_closed(complete,
            {**self.pins.vault_header("vault.canonical-paired-android-complete.v1", include_run=True),
             "ownerRequestId": identity["owner"], "roundIndex": 0, "requestSha256": native.request_sha,
             "responseSha256": sha256_bytes(response), "returnedHome": True}, (), "Vault voting completion")
        require_exact_int(complete["roundIndex"], 0, "Vault voting completion round")
        flow, flow_raw = self._local_wait("voting-complete.json")
        validate_voting_flow_completion(flow, native, completed_raw, stored_raw, self.pins)
        atomic_write(self.fixture_root / "voting-complete.json", flow_raw)
        fixture_done, fixture_done_raw = self._fixture_wait("fixture-check-complete.json")
        if canonical_json(fixture_done) != canonical_json(flow):
            raise ContractError("genuine fixture completion differs from actual app completion")
        process_outputs = self.runner.finish()
        instrumentation = validate_android_instrumentation(process_outputs["vault-instrumentation"],
            self.pins, identity, sha256_bytes(pairing), len(request), frames, response_frames,
            sha256_bytes(response), profile=self.profile)
        validate_voting_ui_evidence(process_outputs["vault-instrumentation"], verified, self.profile)
        atomic_write(self.output / "native-voting-completion.json", completed_raw)
        atomic_write(self.output / "voting-stored-check.json", stored_raw)
        self.report.update(status="passed", ownerRequestId=identity["owner"],
            requestSha256=native.request_sha, responseSha256=sha256_bytes(response),
            roundId=native.prepared.context.round_id, persistedBundleIndices=list(native.prepared.context.bundle_indices),
            companionTypographyReview="requires-human-or-independent-render-review",
            lifecycle={"companionLeftResidentAfterTerminalReceipt": True,
                       "vaultInstrumentationFinished": True, "vaultRetainedOwnerPhase": instrumentation["retainedOwnerPhase"]})
        self.report["receipts"] = {
            **capture_receipts,
            "pairingReadySha256": sha256_bytes(pairing_ready_raw), "accountPixelSha256": sha256_bytes(account_pixels_raw),
            "nativeExportSha256": native.receipt_sha, "requestExportSha256": sha256_bytes(export_raw),
            "requestPixelSha256": sha256_bytes(request_pixels_raw), "responseReadySha256": sha256_bytes(response_ready_raw),
            "responsePixelSha256": sha256_bytes(response_pixels_raw), "dynamicVerificationSha256": sha256_bytes(verified_raw),
            "preparedSidecarStageSha256": sha256_bytes(prepared_stage_raw), "originalsSha256": sha256_bytes(originals_raw),
            "nativeAcceptedSha256": sha256_bytes(accepted_raw), "nativeCompletionSha256": sha256_bytes(completed_raw),
            "completedSidecarStageSha256": sha256_bytes(completed_stage_raw), "storedCheckSha256": sha256_bytes(stored_raw),
            "vaultCompleteSha256": sha256_bytes(complete_raw), "votingCompleteSha256": sha256_bytes(flow_raw),
            "fixtureCompleteSha256": sha256_bytes(fixture_done_raw),
        }
        atomic_write(self.fixture_root / "stop", b"completed\n")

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
    value.add_argument("--profile", choices=("ordinary", "voting-single", "voting-multi", *LINKED_TEX_CASES), default="ordinary")
    value.add_argument("--fixture-root", type=Path)
    value.add_argument("--voting-verifier", type=Path)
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
