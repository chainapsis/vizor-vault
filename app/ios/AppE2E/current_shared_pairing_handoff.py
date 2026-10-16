#!/usr/bin/env python3
"""Strict host-side publication helpers for the excluded current app-pairing lane."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
from typing import Any


HEX32 = re.compile(r"^[0-9a-f]{32}$")
HEX40_OR_64 = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")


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


def _json(value: dict[str, Any]) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def _identity(value: str) -> str:
    if not HEX40_OR_64.fullmatch(value):
        raise ValueError("invalid source identity")
    return value


def prepare(root: Path, *, namespace: str, run_id: str, network: str,
            poc_commit: str, poc_tree: str, companion_commit: str,
            companion_tree: str) -> None:
    if not HEX32.fullmatch(namespace) or not HEX64.fullmatch(run_id):
        raise ValueError("invalid run identity")
    if network not in {"mainnet", "testnet"}:
        raise ValueError("invalid network")
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    (root / "input").mkdir(mode=0o700)
    (root / "output").mkdir(mode=0o700)
    launch = {
        "schema": "seal.current-shared-launch.v1", "syntheticOnly": True,
        "namespace": namespace, "runId": run_id, "network": network,
        "profile": "ordinary", "pocCommit": _identity(poc_commit),
        "pocTree": _identity(poc_tree), "companionCommit": _identity(companion_commit),
        "companionTree": _identity(companion_tree),
    }
    _exclusive(root / "input" / "launch.json", _json(launch))


def publish_request(root: Path, *, request: bytes, frames: list[str],
                    pairing_sha256: str) -> None:
    launch = json.loads((root / "input" / "launch.json").read_bytes())
    pairing = json.loads((root / "output" / "pairing-ready.json").read_bytes())
    if pairing.get("schema") != "seal.current-shared-pairing-ready.v1" \
            or pairing.get("namespace") != launch["namespace"] \
            or pairing.get("runId") != launch["runId"] \
            or pairing.get("network") != launch["network"] \
            or pairing.get("pairingSha256") != pairing_sha256 \
            or not HEX64.fullmatch(pairing_sha256):
        raise ValueError("pairing publication mismatch")
    if not 1 <= len(request) <= 64 * 1024 or not 1 <= len(frames) <= 128 \
            or any(not frame.startswith("ur:zcash-sign-request/") for frame in frames):
        raise ValueError("invalid current request")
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
        "frameCount": len(frames), "urType": "zcash-sign-request",
        "fragmentBytes": 200, "intervalMs": 200,
    }
    handoff_bytes = _json(handoff)
    input_dir = root / "input"
    _exclusive(input_dir / "request.cbor", request)
    _exclusive(input_dir / "request-frames.json", frame_bytes)
    _exclusive(input_dir / "handoff.json", handoff_bytes)
    _exclusive(input_dir / "request-ready.json", _json({
        "schema": "seal.current-shared-request-ready.v1",
        "namespace": launch["namespace"], "runId": launch["runId"],
        "handoffSha256": _digest(handoff_bytes),
    }))


def publish_response_consumed(root: Path, *, decoded_frames_sha256: str) -> None:
    launch = json.loads((root / "input" / "launch.json").read_bytes())
    handoff = json.loads((root / "input" / "handoff.json").read_bytes())
    response = json.loads((root / "output" / "response-ready.json").read_bytes())
    if response.get("schema") != "seal.current-shared-response-ready.v1" \
            or response.get("namespace") != launch["namespace"] \
            or response.get("runId") != launch["runId"] \
            or decoded_frames_sha256 != response.get("responseSha256"):
        raise ValueError("decoded response does not match native publication")
    value = {
        "schema": "seal.current-shared-response-consumed.v1", "syntheticOnly": True,
        "namespace": launch["namespace"], "runId": launch["runId"],
        "requestSha256": handoff["requestSha256"],
        "responseSha256": response["responseSha256"],
        "decodedFramesSha256": decoded_frames_sha256,
        "frameCount": response["frameCount"],
        "companionCommit": launch["companionCommit"],
        "companionTree": launch["companionTree"],
    }
    _exclusive(root / "input" / "response-consumed.json", _json(value))
