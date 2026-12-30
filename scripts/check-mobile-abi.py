#!/usr/bin/env python3
"""Exercise the real host-built mobile C ABI with frozen synthetic bytes."""

if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

import argparse
import atexit
import ctypes
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
LIMITS = json.loads((ROOT / "fixtures/mobile/response-limits.json").read_text())["platform"]
CAP = LIMITS["maximumReviewBytes"]


def packed_display(encoded):
    """Read a display packet and verify every packed matrix, including its unused bits."""
    assert 4 < len(encoded) <= 96 * 1024
    offset = 4 + int.from_bytes(encoded[:4], "big")
    assert 4 < offset <= 4 + 1024 and offset < len(encoded)
    metadata = json.loads(encoded[4:offset])
    assert metadata["ok"] is True
    if metadata["kind"] == "receiveAddress":
        assert set(metadata) == {"ok", "kind", "network", "address", "frameSize", "quantumSafe"}
        assert set(metadata["quantumSafe"]) == {"address", "frameSize"}
        sizes = [metadata["frameSize"], metadata["quantumSafe"]["frameSize"]]
    else:
        assert metadata["kind"] == "account"
        assert set(metadata) - {"quantumStorage"} == {
            "ok", "kind", "network", "protocolVersion", "accountIndex",
            "frameSizes", "coarserFrameSizes",
        }
        assert metadata.get("quantumStorage", True) is True
        cycles = [metadata["frameSizes"], *metadata["coarserFrameSizes"]]
        assert all(type(cycle) is list for cycle in cycles)
        assert list(map(len, cycles)) == [2, 4, 8]
        sizes = [size for cycle in cycles for size in cycle]
    for side in sizes:
        assert type(side) is int and 21 <= side <= LIMITS["maximumSide"] and side % 4 == 1
        offset += (side * side + 7) // 8
        assert offset <= len(encoded) and encoded[offset - 1] & 0x7f == 0
    assert offset == len(encoded)
    return metadata


def response_slots(metadata):
    count = metadata["frameCount"]
    coarser = metadata["coarserFrameCounts"]
    repair = metadata["repairFrameCount"]
    assert type(count) is int and 1 <= count <= LIMITS["maximumFrames"]
    assert isinstance(coarser, list) and len(coarser) <= LIMITS["maximumCoarserCycles"]
    assert coarser == ([2 * count] if 2 * count <= LIMITS["maximumCycleFrames"] else [])
    assert type(repair) is int and repair == (count if count > 1 else 0)
    assert count + repair + 2 * sum(coarser) <= LIMITS["maximumResponseSlots"]
    return [count] * (count + repair) + [cycle for cycle in coarser for _ in range(2 * cycle)]


def protobuf_uint32(data, offset):
    value = 0
    for shift in range(0, 35, 7):
        assert offset < len(data), "truncated varint"
        byte = data[offset]
        offset += 1
        assert shift != 28 or byte < 16, "varint overflow"
        assert not shift or byte, "noncanonical varint"
        value |= (byte & 127) << shift
        if byte < 128:
            return value, offset
    raise AssertionError("invalid varint")


def decode_account_export(data):
    fields = {3: 0}  # The only permitted account index is the omitted default.
    offsets = []
    offset = previous = 0
    while offset < len(data):
        tag, offset = protobuf_uint32(data, offset)
        key, wire = divmod(tag, 8)
        assert key > previous and key in (2, 4, 5, 6, 21, 25)
        assert wire == (0 if key == 2 else 2)
        previous = key
        start = offset
        value, offset = protobuf_uint32(data, offset)
        if wire == 2:
            end = offset + value
            assert end <= len(data), "truncated AccountExport field"
            raw = data[offset:end]
            value = raw.decode("utf-8") if key in (5, 21) else raw
            offset = end
        fields[key] = value
        offsets.append((start, offset))
    assert offset == len(data)
    assert set(range(2, 7)) <= fields.keys()
    assert fields[2] in (1, 2) and fields[3] == 0
    assert len(fields[4]) == 32 and len(fields[5].encode()) <= 1024
    assert len(fields[6]) == 32
    assert 21 not in fields or len(fields[21].encode()) <= 64
    if 25 in fields:
        keys = fields[25]
        assert len(keys) == 140 and keys[:4] == bytes.fromhex("08011224")
        assert keys[40:42] == bytes.fromhex("1a20") and keys[74:76] == bytes.fromhex("2240")
    return fields, offsets


def wallet_packet(fields):
    assert len(fields) == 8
    packet = bytearray()
    for field in fields:
        assert len(field) <= 4096
        packet.extend(len(field).to_bytes(4, "big"))
        packet.extend(field)
    assert len(packet) <= 4096
    return packet


def wallet_reply(packet):
    assert 56 <= len(packet) <= 4096
    outcome = int.from_bytes(packet[:4], "big")
    assert outcome in range(9)
    reply = {"outcome": outcome, "wait": int.from_bytes(packet[4:12], "big"),
             "token": packet[12:44]}
    offset = 44
    for field in ("counter", "document", "extra"):
        assert offset + 4 <= len(packet)
        length = int.from_bytes(packet[offset:offset + 4], "big")
        offset += 4
        assert offset + length <= len(packet)
        reply[field] = packet[offset:offset + length]
        offset += length
    assert offset == len(packet)
    assert len(reply["counter"]) in (0, 128)
    assert len(reply["document"]) in (0, 1652)
    return reply


def check_account_verification_reply(reply):
    assert reply == {"outcome": 0, "wait": 0, "token": bytes(32),
                     "counter": b"", "document": b"", "extra": b""}


class Buffer(ctypes.Structure):
    _fields_ = [("data", ctypes.POINTER(ctypes.c_uint8)), ("len", ctypes.c_size_t)]


class Token(ctypes.Structure):
    _fields_ = [("bytes", ctypes.c_uint8 * 32)]


class LifecycleResult(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint32) for name in ("status", "effects", "dirty_owners", "reply", "flags")] + [
        ("ticket", ctypes.c_uint64), ("wake_ms", ctypes.c_uint64)]


class FlowSnapshot(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_uint32), ("kind", ctypes.c_uint32),
        ("phase", ctypes.c_uint32), ("revision", ctypes.c_uint32),
        ("unique_fragments", ctypes.c_uint32), ("expected_fragments", ctypes.c_uint32),
        ("guidance", ctypes.c_uint32), ("detected_network", ctypes.c_uint32),
        ("refusal", ctypes.c_uint32), ("flags", ctypes.c_uint32),
    ]


class CredentialSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64), ("action", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("outcome", ctypes.c_uint32),
                ("flags", ctypes.c_uint32), ("retry_delay_ms", ctypes.c_uint64)]


class CredentialPrompt(ctypes.Structure):
    _fields_ = [("purpose", ctypes.c_uint32), ("method", ctypes.c_uint32),
                ("feedback", ctypes.c_uint32), ("reserved", ctypes.c_uint32),
                ("delay_ms", ctypes.c_uint64)]


class CredentialWork(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("work", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("reserved", ctypes.c_uint32),
                ("bytes", Buffer)]


class SetupSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64)] + [
        (name, ctypes.c_uint32) for name in (
            "phase", "action", "revision", "outcome", "mode", "method", "feedback",
            "round", "tries_left", "quiz_end", "cleanup", "refusal", "flags",
            "saving_revision", "reserved")] + [("retry_delay_ms", ctypes.c_uint64),
            ("public_phase", ctypes.c_uint32), ("public_revision", ctypes.c_uint32),
            ("permitted_actions", ctypes.c_uint32)]


class SetupWork(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("work", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("reserved", ctypes.c_uint32),
                ("bytes", Buffer)]


class PassphraseAccountSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64)] + [
        (name, ctypes.c_uint32) for name in (
            "phase", "action", "revision", "outcome", "feedback", "flags")] + [
        ("close_ticket", ctypes.c_uint64), ("reserved", ctypes.c_uint64),
        ("retry_delay_ms", ctypes.c_uint64)]


class AdditionSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64)] + [
        (name, ctypes.c_uint32) for name in (
            "phase", "action", "revision", "outcome", "flags", "reserved")] + [
        ("retry_delay_ms", ctypes.c_uint64)]


class ProtectedSnapshot(ctypes.Structure):
    _fields_ = [
        ("ticket", ctypes.c_uint64),
        ("intent", ctypes.c_uint32),
        ("phase", ctypes.c_uint32),
        ("action", ctypes.c_uint32),
        ("revision", ctypes.c_uint32),
        ("outcome", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("deadline_ms", ctypes.c_uint64),
        ("retry_delay_ms", ctypes.c_uint64),
    ]


class SwitchSnapshot(ctypes.Structure):
    _fields_ = [
        ("ticket", ctypes.c_uint64),
        ("target", ctypes.c_uint32),
        ("phase", ctypes.c_uint32),
        ("action", ctypes.c_uint32),
        ("revision", ctypes.c_uint32),
        ("outcome", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("deadline_ms", ctypes.c_uint64),
        ("retry_delay_ms", ctypes.c_uint64),
    ]


class RevealSnapshot(ctypes.Structure):
    _fields_ = [
        ("ticket", ctypes.c_uint64),
        ("intent", ctypes.c_uint32),
        ("phase", ctypes.c_uint32),
        ("action", ctypes.c_uint32),
        ("revision", ctypes.c_uint32),
        ("outcome", ctypes.c_uint32),
        ("flags", ctypes.c_uint32),
        ("deadline_ms", ctypes.c_uint64),
        ("retry_delay_ms", ctypes.c_uint64),
    ]


class RevealReadResult(ctypes.Structure):
    _fields_ = [
        ("status", ctypes.c_uint32),
        ("outcome", ctypes.c_uint32),
        ("revision", ctypes.c_uint32),
        ("bytes_written", ctypes.c_size_t),
    ]


class SettingsSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64)] + [
        (name, ctypes.c_uint32) for name in (
            "operation", "action", "target", "revision", "outcome", "flags")] + [
        ("retry_delay_ms", ctypes.c_uint64)]


class SettingsPrompt(ctypes.Structure):
    _fields_ = [("method", ctypes.c_uint32), ("feedback", ctypes.c_uint32),
                ("reserved", ctypes.c_uint32), ("reserved2", ctypes.c_uint32),
                ("delay_ms", ctypes.c_uint64)]


class SettingsWork(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("work", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("reserved", ctypes.c_uint32),
                ("bytes", Buffer)]


class PresentationWriteSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64), ("action", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("outcome", ctypes.c_uint32),
                ("flags", ctypes.c_uint32), ("retry_delay_ms", ctypes.c_uint64)]


class PresentationWriteWork(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("work", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("reserved", ctypes.c_uint32),
                ("bytes", Buffer)]


class AppearanceTicket(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("ticket", ctypes.c_uint64),
                ("deadline_ms", ctypes.c_uint64)]


class AppearanceResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("outcome", ctypes.c_uint32),
                ("theme", ctypes.c_uint32), ("apply", ctypes.c_uint32)]


class RetirementResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("outcome", ctypes.c_uint32),
                ("reserved", ctypes.c_uint32)]


class AddressFlow:
    """Drives one address check the way native does: events, then effects."""

    SCAN_START, CAMERA_CLOSED, VERIFY, CANCEL = 32, 33, 34, 35
    WORK_DONE, HIDDEN, EFFECTS_DONE = 38, 39, 40
    CAMERA_CLOSE = 1 << 17
    SCANNING, CANDIDATE, VERIFYING, PRESENTING, CLOSING, CLOSED = 1, 3, 4, 5, 6, 8

    def __init__(self, library, kind=1):
        assert ctypes.sizeof(LifecycleResult) == 40 and ctypes.sizeof(FlowSnapshot) == 40
        pointer = ctypes.POINTER(ctypes.c_uint8)
        for name, arguments, result in (
            ("vault_work_begin", [ctypes.c_uint32], ctypes.c_uint64),
            ("vault_work_end", [ctypes.c_uint64], ctypes.c_uint32),
            ("vault_lifecycle_event", [ctypes.c_uint32, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64], LifecycleResult),
            ("vault_flow_fragment", [ctypes.c_uint64, pointer, ctypes.c_size_t], LifecycleResult),
            ("vault_flow_snapshot", [ctypes.c_uint64], FlowSnapshot),
            ("vault_camera_reserve", [ctypes.c_uint64, ctypes.c_int64, ctypes.c_uint64, ctypes.c_uint32], LifecycleResult),
            ("vault_camera_snapshot", [ctypes.c_uint64], VaultCameraSnapshot),
        ):
            function = getattr(library, name)
            function.argtypes, function.restype = arguments, result
        self.library = library
        self.kind = kind
        self.ticket = library.vault_work_begin(kind)
        assert self.ticket != 0
        self.camera = 0

    CAMERA_START, CAMERA_OPENED, CAMERA_STREAMING = 57, 58, 59
    CAMERA_RELEASED, CAMERA_CAPTURE_CLOSED, CAMERA_HIDDEN, CAMERA_EFFECTS_DONE = 62, 64, 65, 67

    def start_camera(self, now=20):
        reserved = self.library.vault_camera_reserve(self.ticket, 7, now, 1)
        assert reserved.status == 0 and reserved.reply == 0 and reserved.ticket != 0
        self.camera = reserved.ticket
        started = self.library.vault_lifecycle_event(self.CAMERA_START, now, 1, self.camera)
        assert started.status == 0
        snap = self.library.vault_camera_snapshot(self.camera)
        assert snap.ticket == self.camera and snap.actions & 1
        assert self.library.vault_lifecycle_event(
            self.CAMERA_EFFECTS_DONE, now, 1, (snap.revision << 32) | self.camera).status == 0
        assert self.library.vault_lifecycle_event(self.CAMERA_OPENED, now + 1, 1, self.camera).status == 0
        assert self.library.vault_lifecycle_event(self.CAMERA_STREAMING, now + 2, 1, self.camera).status == 0
        snap = self.library.vault_camera_snapshot(self.camera)
        assert snap.phase == 5
        assert self.library.vault_lifecycle_event(
            self.CAMERA_EFFECTS_DONE, now + 2, 1, (snap.revision << 32) | self.camera).status == 0
        return self.camera

    def close_camera(self, now=30):
        if self.camera == 0:
            return
        camera = self.camera
        assert self.library.vault_lifecycle_event(self.CAMERA_HIDDEN, now, 1, camera).status == 0
        assert self.library.vault_lifecycle_event(self.CAMERA_CAPTURE_CLOSED, now + 1, 1, camera).status == 0
        snap = self.library.vault_camera_snapshot(camera)
        assert snap.phase == 13 and snap.actions & 128
        assert self.library.vault_lifecycle_event(
            self.CAMERA_EFFECTS_DONE, now + 1, 1, (snap.revision << 32) | camera).status == 0
        assert self.library.vault_lifecycle_event(self.CAMERA_RELEASED, now + 2, 1, camera).status == 0
        assert self.library.vault_camera_snapshot(0).ticket == 0
        self.camera = 0

    def event(self, event):
        # The only fact is the foreground.
        return self.library.vault_lifecycle_event(event, 1, 1, self.ticket)

    def start(self):
        """The refusal status, or zero. A refused flow owns nothing."""
        status = self.event(self.SCAN_START).status
        if status:
            assert self.state() == (0, 0)
            self.end()
        return status

    def state(self):
        value = self.library.vault_flow_snapshot(self.ticket)
        return value.phase, value.refusal

    def scan(self, text):
        return self.scan_receipt(text).effects

    def scan_receipt(self, text):
        source = (ctypes.c_uint8 * len(text)).from_buffer_copy(text)
        try:
            return self.library.vault_flow_fragment(self.ticket, source, len(source))
        finally:
            ctypes.memset(source, 0, len(source))

    def end(self):
        assert self.library.vault_work_end(self.ticket) == 0

    def close(self):
        if self.kind == 4:
            assert self.event(53).status == 0
            if self.camera:
                self.close_camera()
            for event in (56, 54):
                assert self.event(event).status == 0
        else:
            assert self.event(self.CANCEL).status == 0
            if self.camera:
                self.close_camera()
            for event in (self.EFFECTS_DONE, self.HIDDEN):
                assert self.event(event).status == 0
        assert self.state()[0] == self.CLOSED
        self.end()


class LeaseResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("lease", Token)]

class ContextStateResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("kind", ctypes.c_uint32),
                ("generation", ctypes.c_uint64)]


class RoundLeaseResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("lease", Token)]


class RoundScanResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("scan", Token),
                ("unique_fragments", ctypes.c_uint32),
                ("expected_fragments", ctypes.c_uint32),
                ("frame_state", ctypes.c_uint32),
                ("frame_reply", ctypes.c_uint32)]


class VaultCameraSnapshot(ctypes.Structure):
    _fields_ = [("ticket", ctypes.c_uint64), ("consumer_epoch", ctypes.c_uint64),
                ("phase", ctypes.c_uint32), ("purpose", ctypes.c_uint32),
                ("actions", ctypes.c_uint32), ("refusal", ctypes.c_uint32),
                ("revision", ctypes.c_uint32), ("fault", ctypes.c_uint32)]


class VaultCameraFrameResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("effects", ctypes.c_uint32), ("dirty_owners", ctypes.c_uint32),
                ("reply", ctypes.c_uint32), ("flags", ctypes.c_uint32),
                ("ticket", ctypes.c_uint64), ("wake_ms", ctypes.c_uint64),
                ("outcome", ctypes.c_uint32), ("error", ctypes.c_uint32),
                ("error_status", ctypes.c_uint32), ("purpose", ctypes.c_uint32),
                ("claim", ctypes.c_uint64), ("unique_fragments", ctypes.c_uint32),
                ("expected_fragments", ctypes.c_uint32)]


class RoundScanStatusResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("phase", ctypes.c_uint32),
                ("unique_fragments", ctypes.c_uint32), ("expected_fragments", ctypes.c_uint32)]


class RoundHiddenResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("hidden", Token),]


class RoundResponseHandle(ctypes.Structure):
    _fields_ = [("display", Token), ("acknowledgement", Token)]


class RoundHiddenAckResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("outcome", ctypes.c_uint32),
                ("review", Token), ("request_retire", Token), ("terminal_cancel", Token),
                ("response", RoundResponseHandle),]


class RoundReviewResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("review", Token),
                ("review_binding", ctypes.c_uint8 * 32), ("review_json", Buffer),]


class RoundPreparedResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("outcome", ctypes.c_uint32),
                ("candidate", Token), ("request_retire", Token), ("terminal_cancel", Token),
                ("review_binding", ctypes.c_uint8 * 32), ("review_bytes", ctypes.c_uint32),
                ("response", RoundResponseHandle)]


class RoundCommitResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("state", ctypes.c_uint32),
                ("review", Token), ("request_retire", Token), ("terminal_cancel", Token)]


class RoundAbortResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("retained", ctypes.c_uint32)]


class RoundResponseResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("response", RoundResponseHandle),]


class RoundFrameResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("modules", Buffer),
                ("index", ctypes.c_uint32), ("frame_count", ctypes.c_uint32),
                ("side", ctypes.c_uint32),]


class ViewingInstallResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("install", Token)]


class NetworkStateResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("network", ctypes.c_uint32),
                ("epoch", ctypes.c_uint64)]


class NetworkSwitchResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("token", Token),
                ("requires_read", ctypes.c_uint32)]


class NetworkAuthorizationResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("token", Token)]


class FinishResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("response", Buffer)]


class PolicyResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("value", ctypes.c_uint32),
                ("flags", ctypes.c_uint32)]


_PUBLIC_TESTNET_STORAGE = None


def ensure_public_testnet_storage(library):
    """Install one private temporary vault area for this fixture process."""
    global _PUBLIC_TESTNET_STORAGE
    if _PUBLIC_TESTNET_STORAGE is not None:
        return _PUBLIC_TESTNET_STORAGE
    wallet_storage = tempfile.mkdtemp(prefix="vault-wallet-abi-")
    atexit.register(shutil.rmtree, wallet_storage, True)
    storage_path = wallet_storage.encode()
    storage_source = (ctypes.c_uint8 * len(storage_path)).from_buffer_copy(storage_path)
    library.vault_storage_install.argtypes = [
        ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t, ctypes.c_void_p,
    ]
    library.vault_storage_install.restype = ctypes.c_uint32
    try:
        assert library.vault_storage_install(1, storage_source, len(storage_path), None) == 0
    finally:
        ctypes.memset(storage_source, 0, len(storage_source))
    _PUBLIC_TESTNET_STORAGE = wallet_storage
    return wallet_storage


def exercise_settings(library, session, now):
    """Claim both policy reads and the actual biometric binding before reporting completion."""
    ticket = library.vault_work_begin(5)
    assert ticket
    selected = (ctypes.c_uint8 * len(session)).from_buffer_copy(session)
    clock = (ctypes.c_uint8 * 24).from_buffer_copy(bytes([0xD1]) * 16 + now.to_bytes(8, "big"))
    try:
        begun = library.vault_settings_begin(ticket, 1, 1, selected, len(selected), now, 1, clock, 24)
        assert begun.status == 0 and begun.dirty_owners == 16, (begun.status, begun.dirty_owners, begun.reply)
    finally:
        ctypes.memset(selected, 0, len(selected))

    def complete(action, kind, record):
        snap = library.vault_settings_snapshot(ticket)
        assert snap.ticket == ticket and snap.action == action
        work = library.vault_settings_work(ticket)
        try:
            assert (work.status, work.work, work.revision) == (0, kind, snap.revision)
            assert work.bytes.len == 17
        finally:
            library.vault_mobile_free(work.bytes)
        data = (ctypes.c_uint8 * len(record))(*record) if record else None
        result = library.vault_settings_work_done(ticket, kind, 0, snap.revision, data, len(record), now)
        assert result.status == 0 and result.dirty_owners == 16

    complete(1, 1, (0, 1))
    prompt = library.vault_settings_snapshot(ticket)
    assert prompt.action == 2
    assert library.vault_settings_biometric_done(ticket, prompt.revision, 1, now).status == 0
    complete(4, 3, ())
    complete(1, 1, (1, 1))
    done = library.vault_settings_snapshot(ticket)
    assert done.outcome == 1
    assert library.vault_settings_ack_action(ticket, done.revision, now).status == 0
    assert library.vault_settings_snapshot(ticket).action == 0
    assert library.vault_work_end(ticket) == 0


def exercise_reveal(library, authorize, now):
    """Use a real wallet grant, then consume a synthetic presentation exactly once."""
    ticket = library.vault_work_begin(5)
    assert ticket
    begun = library.vault_protected_reveal_begin(ticket, 1, now, 1025)
    assert begun.status == 0 and begun.dirty_owners == 6, (begun.status, begun.dirty_owners, begun.reply)
    intent = (ctypes.c_uint8 * 32)(*([0x5A] * 32))
    reserved = library.vault_custody_export_begin(1, intent, 32)
    assert reserved.status == 0
    authorize(bytes(reserved.lease.bytes))
    assert library.vault_protected_reveal_step(ticket, 1, now).status == 0
    finished = library.vault_custody_export_finish(reserved.lease)
    try:
        assert finished.status == 0 and finished.response.len > 0
    finally:
        library.vault_mobile_free(finished.response)
    data = (ctypes.c_uint8 * 4)(65, 66, 67, 68)
    output = (ctypes.c_uint8 * 64)()
    written = ctypes.c_size_t()
    try:
        assert library.vault_protected_reveal_store(ticket, data, len(data), now).status == 0
        result = library.vault_protected_reveal_read(ticket, output, len(output), ctypes.byref(written), now)
        assert result.status == 0 and result.bytes_written == written.value == len(data)
        assert output[:written.value] == [65, 66, 67, 68]
    finally:
        ctypes.memset(data, 0, len(data))
        ctypes.memset(output, 0, len(output))
    retire = library.vault_protected_reveal_snapshot(ticket)
    assert retire.action == 16
    assert library.vault_protected_reveal_ack(ticket, retire.revision, now).status == 0
    assert library.vault_protected_reveal_snapshot(ticket).action == 0
    assert library.vault_work_end(ticket) == 0


def authorize_public_testnet_fixture(library, *, exercise_owners=False):
    """Create a real selected public vault and ACK its exact Testnet credential proof.

    Installs one private temporary vault area for this process; this is C ABI
    evidence, not OS storage evidence.
    """
    ensure_public_testnet_storage(library)
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_wallet_call": ([ctypes.c_uint32, pointer, ctypes.c_size_t], FinishResult),
        "vault_network_authorization_begin": ([pointer, ctypes.c_size_t], NetworkAuthorizationResult),
        "vault_custody_restore": ([pointer, ctypes.c_size_t], LeaseResult),
        "vault_viewing_invalidate": ([], ctypes.c_uint32),
        "vault_network_bind_current": ([pointer, ctypes.c_size_t], ctypes.c_uint32),
    }
    for name, (arguments, result) in functions.items():
        getattr(library, name).argtypes = arguments
        getattr(library, name).restype = result

    def call(command, fields=()):
        packet = wallet_packet(tuple(fields) + (b"",) * (8 - len(fields)))
        source = (ctypes.c_uint8 * len(packet)).from_buffer(packet)
        try:
            result = library.vault_wallet_call(command, source, len(packet))
            try:
                assert result.status == 0
                return wallet_reply(ctypes.string_at(result.response.data, result.response.len))
            finally:
                library.vault_mobile_free(result.response)
        finally:
            packet[:] = bytes(len(packet))

    assert library.vault_viewing_invalidate() == 0
    root = bytearray(call(0, (b"", b"", b"", b"", b"", b"", b"", b"\x00"))["extra"])
    document = bytearray(call(1, (root,))["document"])
    counter = bytearray()
    pin = bytearray(b"012345")
    clock = bytes([0xD1]) * 16 + bytes(8)
    words = (ctypes.c_uint8 * 48).from_buffer_copy(bytes(46) + b"\x00\x66")
    try:
        def prepare(kind, material=b"", session=b""):
            reserved = call(2, (root, b"", b"", b"", material, clock, session, bytes([kind])))
            assert reserved["outcome"] == 0
            counter[:] = reserved["counter"]
            checked = call(3, (root, b"", b"", pin, b"", clock, reserved["token"], b""))
            assert checked["outcome"] == 7
            counter[:] = checked["counter"]
            document[:] = checked["document"]
            return checked

        def ack(prepared):
            committed = call(33, (b"", b"", b"", b"", b"", b"", prepared["token"], b""))
            assert committed["outcome"] == 0
            value = call(4, (b"", b"", b"", b"", b"", b"", prepared["token"], b""))
            assert value["outcome"] == 0
            return value

        authorized = ack(prepare(6))
        draft = library.vault_custody_restore(words, len(words))
        assert draft.status == 0
        staged = call(14, (root, b"", b"", b"", bytes(draft.lease.bytes), b"",
                           authorized["token"], b"\x022026-11"))
        assert staged["outcome"] == 7
        counter[:] = staged["counter"]
        document[:] = staged["document"]
        ack(staged)
        generation = (ctypes.c_uint8 * 32).from_buffer_copy(call(13)["extra"])
        assert library.vault_network_bind_current(generation, len(generation)) == 0
        if exercise_owners:
            check_setup_abi(library)
            check_settings_abi(library)
            check_presentation_abi(library)
            check_passphrase_account_abi(library)
            check_addition_abi(library)
            check_protected_abi(library)
            check_switch_abi(library)
            check_reveal_abi(library)
            check_credential_abi(library)
            exercise_settings(library, call(15)["extra"], 1)
            exercise_reveal(library, lambda lease: ack(prepare(8, lease, call(15)["extra"])), 1)
            ticket = library.vault_work_begin(5)
            assert ticket
            begun = library.vault_protected_switch_begin(ticket, 2, 1, 1025)
            assert begun.status == 0 and begun.dirty_owners == 10, (begun.status, begun.dirty_owners, begun.reply)
        challenge = library.vault_network_authorization_begin(generation, len(generation))
        assert challenge.status == 0
        verified = ack(prepare(9, bytes(challenge.token.bytes), call(15)["extra"]))
        check_account_verification_reply(verified)
        if exercise_owners:
            return generation, challenge.token, ticket
        return generation, challenge.token
    finally:
        for value in (root, document, counter, pin):
            value[:] = bytes(len(value))
        ctypes.memset(words, 0, len(words))


class DisplayResult(ctypes.Structure):
    _fields_ = [("status", ctypes.c_uint32), ("display", Buffer),]


def check_credential_abi(library):
    """Drive the additive credential ABI through ctypes, including its reply codes."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_work_begin": ([ctypes.c_uint32], ctypes.c_uint64),
        "vault_work_end": ([ctypes.c_uint64], ctypes.c_uint32),
        "vault_credential_snapshot": ([ctypes.c_uint64], CredentialSnapshot),
        "vault_credential_prompt": ([ctypes.c_uint64], CredentialPrompt),
        "vault_credential_work": ([ctypes.c_uint64], CredentialWork),
        "vault_credential_token": ([ctypes.c_uint64, pointer], ctypes.c_uint32),
        "vault_credential_begin": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                    ctypes.c_uint64, ctypes.c_uint32, pointer, ctypes.c_size_t,
                                    pointer, ctypes.c_size_t, ctypes.c_uint64, ctypes.c_uint32,
                                    ctypes.c_uint32, pointer, ctypes.c_size_t],
                                   LifecycleResult),
        "vault_credential_submit": ([ctypes.c_uint64, pointer, ctypes.c_size_t, ctypes.c_uint64],
                                    LifecycleResult),
        "vault_credential_probe": ([ctypes.c_uint64, pointer, ctypes.c_size_t,
                                    pointer, ctypes.c_size_t, ctypes.c_uint64], LifecycleResult),
        "vault_credential_work_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                        ctypes.c_uint32, pointer, ctypes.c_size_t,
                                        ctypes.c_uint64], LifecycleResult),
        "vault_credential_prompt_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                         LifecycleResult),
        "vault_credential_biometric_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                             ctypes.c_uint64], LifecycleResult),
        "vault_credential_step": ([ctypes.c_uint64, ctypes.c_uint64], LifecycleResult),
        "vault_credential_ack_action": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                        LifecycleResult),
        "vault_credential_cancel": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                    LifecycleResult),
        "vault_credential_take_grant": ([ctypes.c_uint64, pointer, ctypes.c_uint64],
                                        ctypes.c_uint32),
        "vault_credential_authorized_read": ([ctypes.c_uint64, pointer, ctypes.c_size_t,
                                              pointer, ctypes.c_size_t, ctypes.c_uint64],
                                             CredentialWork),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(CredentialSnapshot) == 32
    assert ctypes.sizeof(CredentialPrompt) == 24
    assert ctypes.sizeof(CredentialWork) == 32
    assert CredentialSnapshot.action.offset == 8
    assert CredentialSnapshot.revision.offset == 12
    assert CredentialSnapshot.outcome.offset == 16
    assert CredentialSnapshot.flags.offset == 20
    assert CredentialSnapshot.retry_delay_ms.offset == 24
    unknown = library.vault_credential_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.action, unknown.revision, unknown.outcome,
            unknown.flags, unknown.retry_delay_ms) == (0, 0, 0, 0, 0, 0)
    assert library.vault_credential_prompt(0xDEAD).purpose == 0
    assert library.vault_credential_work(0xDEAD).status == 2
    assert library.vault_credential_ack_action(0xDEAD, 1, 1).status == 0
    assert library.vault_credential_cancel(0xDEAD, 1, 1).reply == 6  # ABSENT
    grant = (ctypes.c_uint8 * 32)()
    assert library.vault_credential_take_grant(0xDEAD, grant, 1) == 2  # InvalidHandle
    refused_read = library.vault_credential_authorized_read(0, None, 0, None, 0, 1_000_000)
    assert refused_read.status == 1  # InvalidInput
    assert refused_read.work == 0 and refused_read.bytes.len == 0

    ticket = library.vault_work_begin(5)
    assert ticket != 0
    clock = (ctypes.c_uint8 * 24).from_buffer_copy(bytes([1]) * 16 + (1_000_000).to_bytes(8, "big"))
    try:
        # Invalid clock length is refused with an explicit INVALID_REQUEST reply.
        refused = library.vault_credential_begin(
            ticket, 1, 1, 0, 1, None, 0, None, 0, 1_000_000, 1, 0, clock, 23,
        )
        assert refused.status == 1 and refused.reply == 17  # InvalidInput, INVALID_REQUEST
        begun = library.vault_credential_begin(
            ticket, 1, 1, 0, 1, None, 0, None, 0, 1_000_000, 1, 0, clock, 24,
        )
        assert begun.status == 0 and begun.reply == 0 and begun.ticket == ticket
        assert begun.dirty_owners & 1
        first = library.vault_credential_snapshot(ticket)
        assert first.ticket == ticket and first.action == 1  # PROMPT
        assert first.revision > 0 and first.outcome == 0
        assert library.vault_credential_prompt(ticket).purpose == 1  # UNLOCK
        # Old acknowledgement is ignored and the effect is repeated.
        old = library.vault_credential_ack_action(ticket, 9999, 1_000_000)
        assert old.status == 0 and old.dirty_owners & 1
        cancelled = library.vault_credential_cancel(ticket, 1, 1_000_000)
        assert cancelled.status == 0 and cancelled.reply == 5  # CANCELLED
        terminal = library.vault_credential_snapshot(ticket)
        assert terminal.outcome == 5 and terminal.action == 0
        acked = library.vault_credential_ack_action(ticket, terminal.revision, 1_000_000)
        assert acked.status == 0 and acked.effects == 0 and acked.dirty_owners == 0
        assert library.vault_credential_work(ticket).status == 2
    finally:
        assert library.vault_work_end(ticket) == 0


def check_setup_abi(library):
    """Check the additive setup ABI's geometry and refusal decoders."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_setup_snapshot": ([ctypes.c_uint64], SetupSnapshot),
        "vault_setup_work": ([ctypes.c_uint64], SetupWork),
        "vault_setup_work_native": ([ctypes.c_uint64], SetupWork),
        "vault_setup_save": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                              pointer, ctypes.c_size_t, pointer, ctypes.c_size_t],
                             Buffer),
        "vault_setup_begin": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64,
                               ctypes.c_uint32], LifecycleResult),
        "vault_setup_action": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                ctypes.c_uint64, ctypes.c_uint64, ctypes.c_uint32],
                               LifecycleResult),
        "vault_setup_ack": ([ctypes.c_uint64, ctypes.c_uint32], LifecycleResult),
        "vault_setup_effects_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                     LifecycleResult),
        "vault_setup_token": ([ctypes.c_uint64, pointer], ctypes.c_uint32),
        "vault_setup_submit": ([ctypes.c_uint64, pointer, ctypes.c_size_t, pointer,
                                ctypes.c_size_t, ctypes.c_uint64], LifecycleResult),
        "vault_setup_work_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                   ctypes.c_uint32, pointer, ctypes.c_size_t,
                                   ctypes.c_uint64], LifecycleResult),
        "vault_setup_erased": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                ctypes.c_uint8, ctypes.c_uint64], LifecycleResult),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(SetupSnapshot) == 96
    assert SetupSnapshot.public_phase.offset == 80
    assert SetupSnapshot.public_revision.offset == 84
    assert SetupSnapshot.permitted_actions.offset == 88
    assert ctypes.sizeof(SetupWork) == 32
    assert SetupSnapshot.action.offset == 12
    assert SetupSnapshot.revision.offset == 16
    assert SetupSnapshot.outcome.offset == 20
    assert SetupSnapshot.saving_revision.offset == 60
    assert SetupSnapshot.retry_delay_ms.offset == 72
    unknown = library.vault_setup_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.phase, unknown.action, unknown.revision,
            unknown.outcome, unknown.retry_delay_ms) == (0, 0, 0, 0, 0, 0)
    assert library.vault_setup_work(0xDEAD).status == 2
    assert library.vault_setup_work_native(0xDEAD).status == 2
    save_empty = library.vault_setup_save(0xDEAD, 1, 6, None, 0, None, 0)
    assert save_empty.len == 0 and not save_empty.data
    assert library.vault_setup_ack(0xDEAD, 1).status == 0
    assert library.vault_setup_action(0xDEAD, 1, 1, 0, 1_000_000, 1).reply == 16  # ABSENT
    assert library.vault_setup_erased(0xDEAD, 1, 0, 1, 1_000_000).reply == 16
    assert library.vault_setup_begin(0, 1, 1_000_000, 1).status == 1  # INVALID_INPUT


def check_passphrase_account_abi(library):
    """Check the additive passphrase-account ABI's geometry and refusal decoders."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_passphrase_account_begin": ([ctypes.c_uint64, ctypes.c_uint64, ctypes.c_uint32],
                                   LifecycleResult),
        "vault_passphrase_account_snapshot": ([ctypes.c_uint64], PassphraseAccountSnapshot),
        "vault_passphrase_account_token": ([ctypes.c_uint64, pointer], ctypes.c_uint32),
        "vault_passphrase_account_submit": ([ctypes.c_uint64, pointer, ctypes.c_size_t,
                                     pointer, ctypes.c_size_t, pointer, ctypes.c_size_t,
                                     ctypes.c_uint64, ctypes.c_uint32], LifecycleResult),
        "vault_passphrase_account_prepare": ([ctypes.c_uint64, ctypes.c_uint32, pointer,
                                      ctypes.c_size_t, ctypes.c_uint64], LifecycleResult),
        "vault_passphrase_account_prepare_from_root": ([ctypes.c_uint64, ctypes.c_uint32, pointer,
                                                ctypes.c_size_t, ctypes.c_uint64], LifecycleResult),
        "vault_passphrase_account_commit": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                    LifecycleResult),
        "vault_passphrase_account_fail": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                   ctypes.c_uint64], LifecycleResult),
        "vault_passphrase_account_cancel": ([ctypes.c_uint64, ctypes.c_uint64], LifecycleResult),
        "vault_passphrase_account_close": ([ctypes.c_uint64, ctypes.c_uint64], LifecycleResult),
        "vault_passphrase_account_ack": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                 LifecycleResult),
        "vault_passphrase_account_effects_done": ([ctypes.c_uint64, ctypes.c_uint32,
                                           ctypes.c_uint32, ctypes.c_uint64],
                                          LifecycleResult),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(PassphraseAccountSnapshot) == 56
    assert PassphraseAccountSnapshot.action.offset == 12
    assert PassphraseAccountSnapshot.revision.offset == 16
    assert PassphraseAccountSnapshot.outcome.offset == 20
    assert PassphraseAccountSnapshot.close_ticket.offset == 32
    assert PassphraseAccountSnapshot.retry_delay_ms.offset == 48
    unknown = library.vault_passphrase_account_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.phase, unknown.action, unknown.revision,
            unknown.outcome, unknown.retry_delay_ms) == (0, 0, 0, 0, 0, 0)
    assert library.vault_passphrase_account_token(0xDEAD, None) == 1  # INVALID_INPUT
    assert library.vault_passphrase_account_begin(0, 1_000_000, 1).status == 1
    assert library.vault_passphrase_account_ack(0xDEAD, 1, 1_000_000).reply == 4  # ABSENT
    assert library.vault_passphrase_account_cancel(0xDEAD, 1_000_000).reply == 4
    assert library.vault_passphrase_account_effects_done(0xDEAD, 1, 0, 1_000_000).reply == 4


def check_addition_abi(library):
    """Check the additive addition hand-over ABI's geometry and refusal decoders."""
    functions = {
        "vault_addition_begin": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64,
                                  ctypes.c_uint32], LifecycleResult),
        "vault_addition_snapshot": ([ctypes.c_uint64], AdditionSnapshot),
        "vault_addition_step": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                LifecycleResult),
        "vault_addition_cancel": ([ctypes.c_uint64, ctypes.c_uint64], LifecycleResult),
        "vault_addition_ack": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                               LifecycleResult),
        "vault_addition_effects_done": ([ctypes.c_uint64, ctypes.c_uint32,
                                         ctypes.c_uint32, ctypes.c_uint64],
                                        LifecycleResult),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(AdditionSnapshot) == 40
    assert AdditionSnapshot.action.offset == 12
    assert AdditionSnapshot.revision.offset == 16
    assert AdditionSnapshot.outcome.offset == 20
    assert AdditionSnapshot.flags.offset == 24
    assert AdditionSnapshot.retry_delay_ms.offset == 32
    unknown = library.vault_addition_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.phase, unknown.action, unknown.revision,
            unknown.outcome, unknown.retry_delay_ms) == (0, 0, 0, 0, 0, 0)
    assert library.vault_addition_begin(0, 0, 1_000_000, 1).status == 1
    assert library.vault_addition_step(0xDEAD, 1, 1_000_000).reply == 9  # ABSENT
    assert library.vault_addition_cancel(0xDEAD, 1_000_000).reply == 9
    assert library.vault_addition_ack(0xDEAD, 1, 1_000_000).reply == 9  # ABSENT
    assert library.vault_addition_effects_done(0xDEAD, 1, 0, 1_000_000).reply == 9


def check_protected_abi(library):
    """Check the additive protected-slot ABI's geometry and refusal decoders."""
    functions = {
        "vault_protected_begin": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64,
                                   ctypes.c_uint32], LifecycleResult),
        "vault_protected_snapshot": ([ctypes.c_uint64], ProtectedSnapshot),
        "vault_protected_begin_work": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                       LifecycleResult),
        "vault_protected_work_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                      LifecycleResult),
        "vault_protected_cancel": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                   LifecycleResult),
        "vault_protected_ack": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                LifecycleResult),
        "vault_protected_is_slot_free": ([], ctypes.c_uint32),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(ProtectedSnapshot) == 48
    assert ProtectedSnapshot.intent.offset == 8
    assert ProtectedSnapshot.phase.offset == 12
    assert ProtectedSnapshot.action.offset == 16
    assert ProtectedSnapshot.revision.offset == 20
    assert ProtectedSnapshot.outcome.offset == 24
    assert ProtectedSnapshot.flags.offset == 28
    assert ProtectedSnapshot.deadline_ms.offset == 32
    assert ProtectedSnapshot.retry_delay_ms.offset == 40
    unknown = library.vault_protected_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.intent, unknown.phase, unknown.action,
            unknown.revision, unknown.outcome) == (0, 0, 0, 0, 0, 0)
    assert unknown.flags == 16  # SLOT_FREE
    assert library.vault_protected_is_slot_free() == 1
    assert library.vault_protected_begin(0, 1, 1_000_000, 1).reply == 13  # INVALID_REQUEST
    assert library.vault_protected_cancel(0xDEAD, 1, 1_000_000).reply == 11  # ABSENT
    assert library.vault_protected_ack(0xDEAD, 1, 1_000_000).reply == 11  # ABSENT


def check_switch_abi(library):
    """Check the additive protected network-switch ABI geometry and refusals."""
    functions = {
        "vault_protected_switch_begin": ([ctypes.c_uint64, ctypes.c_uint32,
                                          ctypes.c_uint64, ctypes.c_uint32],
                                         LifecycleResult),
        "vault_protected_switch_snapshot": ([ctypes.c_uint64], SwitchSnapshot),
        "vault_protected_switch_step": ([ctypes.c_uint64, ctypes.c_uint32,
                                         ctypes.c_uint32, ctypes.c_uint64],
                                        LifecycleResult),
        "vault_protected_switch_cancel": ([ctypes.c_uint64, ctypes.c_uint32,
                                           ctypes.c_uint64], LifecycleResult),
        "vault_protected_switch_ack": ([ctypes.c_uint64, ctypes.c_uint32,
                                        ctypes.c_uint64], LifecycleResult),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(SwitchSnapshot) == 48
    assert SwitchSnapshot.retry_delay_ms.offset == 40
    unknown = library.vault_protected_switch_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.phase, unknown.action, unknown.outcome) == (0, 0, 0, 0)
    assert library.vault_protected_switch_cancel(0xDEAD, 1, 1_000_000).reply == 11
    assert library.vault_protected_switch_ack(0xDEAD, 1, 1_000_000).reply == 11


def check_reveal_abi(library):
    """Check the additive protected reveal ABI geometry and refusals."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    size_pointer = ctypes.POINTER(ctypes.c_size_t)
    functions = {
        "vault_protected_reveal_begin": ([ctypes.c_uint64, ctypes.c_uint32,
                                          ctypes.c_uint64, ctypes.c_uint32],
                                         LifecycleResult),
        "vault_protected_reveal_snapshot": ([ctypes.c_uint64], RevealSnapshot),
        "vault_protected_reveal_step": ([ctypes.c_uint64, ctypes.c_uint32,
                                         ctypes.c_uint64], LifecycleResult),
        "vault_protected_reveal_store": ([ctypes.c_uint64, pointer,
                                          ctypes.c_size_t, ctypes.c_uint64],
                                         LifecycleResult),
        "vault_protected_reveal_read": ([ctypes.c_uint64, pointer,
                                         ctypes.c_size_t, size_pointer,
                                         ctypes.c_uint64], RevealReadResult),
        "vault_protected_reveal_cancel": ([ctypes.c_uint64, ctypes.c_uint32,
                                           ctypes.c_uint64], LifecycleResult),
        "vault_protected_reveal_ack": ([ctypes.c_uint64, ctypes.c_uint32,
                                        ctypes.c_uint64], LifecycleResult),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(RevealSnapshot) == 48
    assert RevealSnapshot.retry_delay_ms.offset == 40
    assert ctypes.sizeof(RevealReadResult) == 24
    unknown = library.vault_protected_reveal_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.phase, unknown.action, unknown.outcome) == (0, 0, 0, 0)
    assert library.vault_protected_reveal_cancel(0xDEAD, 1, 1_000_000).reply == 11
    assert library.vault_protected_reveal_ack(0xDEAD, 1, 1_000_000).reply == 11


def check_settings_abi(library):
    """Check the additive settings ABI's geometry and refusal decoders."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_settings_snapshot": ([ctypes.c_uint64], SettingsSnapshot),
        "vault_settings_prompt": ([ctypes.c_uint64], SettingsPrompt),
        "vault_settings_work": ([ctypes.c_uint64], SettingsWork),
        "vault_settings_token": ([ctypes.c_uint64, pointer], ctypes.c_uint32),
        "vault_settings_begin": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                  pointer, ctypes.c_size_t, ctypes.c_uint64,
                                  ctypes.c_uint32, pointer, ctypes.c_size_t],
                                 LifecycleResult),
        "vault_settings_submit": ([ctypes.c_uint64, pointer, ctypes.c_size_t,
                                   ctypes.c_uint64], LifecycleResult),
        "vault_settings_probe": ([ctypes.c_uint64, pointer, ctypes.c_size_t,
                                  ctypes.c_uint64], LifecycleResult),
        "vault_settings_work_done": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                      ctypes.c_uint32, pointer, ctypes.c_size_t,
                                      ctypes.c_uint64], LifecycleResult),
        "vault_settings_biometric_done": ([ctypes.c_uint64, ctypes.c_uint32,
                                           ctypes.c_uint32, ctypes.c_uint64],
                                          LifecycleResult),
        "vault_settings_step": ([ctypes.c_uint64, ctypes.c_uint64], LifecycleResult),
        "vault_settings_cancel": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                  LifecycleResult),
        "vault_settings_ack_action": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64],
                                      LifecycleResult),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(SettingsSnapshot) == 40
    assert SettingsSnapshot.operation.offset == 8
    assert SettingsSnapshot.action.offset == 12
    assert SettingsSnapshot.target.offset == 16
    assert SettingsSnapshot.revision.offset == 20
    assert SettingsSnapshot.outcome.offset == 24
    assert SettingsSnapshot.flags.offset == 28
    assert SettingsSnapshot.retry_delay_ms.offset == 32
    assert ctypes.sizeof(SettingsPrompt) == 24
    assert SettingsPrompt.delay_ms.offset == 16
    assert ctypes.sizeof(SettingsWork) == 32
    assert SettingsWork.bytes.offset == 16
    unknown = library.vault_settings_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.operation, unknown.action, unknown.target,
            unknown.revision, unknown.outcome, unknown.flags,
            unknown.retry_delay_ms) == (0, 0, 0, 0, 0, 0, 0, 0)
    prompt = library.vault_settings_prompt(0xDEAD)
    assert (prompt.method, prompt.feedback, prompt.delay_ms) == (0, 0, 0)
    assert library.vault_settings_work(0xDEAD).status == 2  # InvalidHandle
    assert library.vault_settings_token(0xDEAD, None) == 1  # InvalidInput
    assert library.vault_settings_cancel(0xDEAD, 1, 1_000_000).reply == 3  # ABSENT
    invalid = library.vault_settings_begin(0, 1, 0, None, 0, 1_000_000, 1, None, 0)
    assert invalid.status == 1  # InvalidInput


def check_presentation_abi(library):
    """Check the additive presentation/appearance/retirement ABI geometry."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_presentation_write_begin": ([ctypes.c_uint64, pointer, ctypes.c_size_t,
                                            pointer, ctypes.c_size_t, ctypes.c_uint32,
                                            ctypes.c_uint64, ctypes.c_uint32, pointer,
                                            ctypes.c_size_t], LifecycleResult),
        "vault_presentation_write_snapshot": ([ctypes.c_uint64], PresentationWriteSnapshot),
        "vault_presentation_write_work": ([ctypes.c_uint64], PresentationWriteWork),
        "vault_presentation_write_work_done": ([ctypes.c_uint64, ctypes.c_uint32,
                                                ctypes.c_uint32, ctypes.c_uint32,
                                                pointer, ctypes.c_size_t, ctypes.c_uint64],
                                               LifecycleResult),
        "vault_presentation_write_step": ([ctypes.c_uint64, ctypes.c_uint64], LifecycleResult),
        "vault_presentation_write_cancel": ([ctypes.c_uint64, ctypes.c_uint32,
                                             ctypes.c_uint64], LifecycleResult),
        "vault_presentation_write_ack_action": ([ctypes.c_uint64, ctypes.c_uint32,
                                                 ctypes.c_uint64], LifecycleResult),
        "vault_appearance_begin": ([ctypes.c_uint64], AppearanceTicket),
        "vault_appearance_finish": ([ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint32,
                                     ctypes.c_uint64], AppearanceResult),
        "vault_retirement_result": ([ctypes.c_uint32, ctypes.c_uint32], RetirementResult),
    }
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    declared = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert set(functions) <= declared, sorted(set(functions) - declared)
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(PresentationWriteSnapshot) == 32
    assert PresentationWriteSnapshot.action.offset == 8
    assert PresentationWriteSnapshot.revision.offset == 12
    assert PresentationWriteSnapshot.outcome.offset == 16
    assert PresentationWriteSnapshot.flags.offset == 20
    assert PresentationWriteSnapshot.retry_delay_ms.offset == 24
    assert ctypes.sizeof(PresentationWriteWork) == 32
    assert PresentationWriteWork.bytes.offset == 16
    assert ctypes.sizeof(AppearanceTicket) == 24
    assert AppearanceTicket.ticket.offset == 8
    assert AppearanceTicket.deadline_ms.offset == 16
    assert ctypes.sizeof(AppearanceResult) == 16
    assert ctypes.sizeof(RetirementResult) == 12
    unknown = library.vault_presentation_write_snapshot(0xDEAD)
    assert (unknown.ticket, unknown.action, unknown.revision, unknown.outcome,
            unknown.flags, unknown.retry_delay_ms) == (0, 0, 0, 0, 0, 0)
    assert library.vault_presentation_write_work(0xDEAD).status == 2  # InvalidHandle
    absent = library.vault_presentation_write_cancel(0xDEAD, 1, 1_000_000)
    assert absent.reply == 3  # ABSENT
    invalid_appearance = library.vault_appearance_begin(0xFFFFFFFFFFFFFFFF)
    assert invalid_appearance.status == 1 and invalid_appearance.ticket == 0
    refused_appearance = library.vault_appearance_finish(0, 0, 0, 1_000_000)
    assert refused_appearance.status == 1 and refused_appearance.apply == 0
    assert library.vault_retirement_result(5, 1).outcome == 2  # CANCELLED
    assert library.vault_retirement_result(5, 0).outcome == 3  # ABSENT
    assert library.vault_retirement_result(0, 1).outcome == 6  # STORAGE


# Match complete rustfmt-delimited exported bodies, including the JNI module in lib.rs.
EXPORT = re.compile(
    r'^([ ]*)pub (?:unsafe )?extern "(C|system)" fn (\w+)[^{]*\{(.*?)^\1\}',
    re.M | re.S,
)
PANIC_BOUNDARY = re.compile(r"\b(catch_unwind|catch_result|ffi_guard|guarded|guarded_lifecycle|guarded_setup_lifecycle)\(")


def checked_exports(source):
    records = list(EXPORT.findall(source))
    assert len(records) == len(re.findall(r'pub (?:unsafe )?extern "(?:C|system)" fn ', source))
    for _, _, name, body in records:
        body = re.sub(r"//[^\n]*|/\*.*?\*/", "", body, flags=re.S)
        assert PANIC_BOUNDARY.search(body), f"missing panic boundary in {name}"
    return {name for _, _, name, _ in records}


def check_exports(library_path, public_symbols):
    source = set()
    for path in (ROOT / "crates/vizor-vault-mobile/src").rglob("*.rs"):
        source.update(checked_exports(path.read_text()))
    assert public_symbols <= source, sorted(public_symbols - source)
    flags = ["-gjU"] if sys.platform == "darwin" else ["-D", "--defined-only"]
    output = subprocess.check_output(["nm", *flags, str(library_path)], text=True)
    exports = set(re.findall(r"(?:^|\s)_?(vault_\w+)$", output, re.M))
    assert exports == public_symbols, sorted(exports ^ public_symbols)
    bridge = next((ROOT / "app/android/app/src/main").rglob("NativeBridge.kt"))
    methods = set(re.findall(r"\bexternal fun (\w+)\(", bridge.read_text()))
    prefix = "Java_com_keplr_vizor_vault_NativeBridge_"
    impl = {name[len(prefix):] for name in source if name.startswith(prefix)}
    assert methods and methods == impl, sorted(methods ^ impl)


def packet_assertions(packet):
    """Check packed big-endian values independently of native C alignment."""
    name = "Vault" + packet["name"]
    data = bytes.fromhex(packet["hex"])
    checks = [f'_Static_assert(sizeof({name}) == {packet["c_size"]}, "{name}");']
    native = wire = 0
    seen = set()
    if name == "VaultNetworkSwitchResult":
        expected = ["status", *(f"token[{i}]" for i in range(32)), "requires_read"]
        assert [field["name"] for field in packet["fields"]] == expected
        checks.append('_Static_assert(sizeof(VaultNativeToken) == 32, "token");')
    if name == "VaultRevealReadResult":
        assert len(data) == 12
        checks.append('_Static_assert(offsetof(VaultRevealReadResult, bytes_written) == 16, "C-only length");')
        checks.append('_Static_assert(sizeof(((VaultRevealReadResult*)0)->bytes_written) == sizeof(size_t), "length");')
    for field in packet["fields"]:
        key, width, offset = field["name"], field["width"], field["offset"]
        if name == "VaultNetworkSwitchResult" and key.startswith("token["):
            assert width == 1 and offset == wire
            key = key.replace("token[", "token.bytes[")
        else:
            assert width in (4, 8)
        assert offset >= wire and offset + width <= len(data)
        assert not any(data[wire:offset]) and field["value"] not in seen
        seen.add(field["value"])
        wire = offset + width
        assert int.from_bytes(data[offset:wire], "big") == field["value"], (name, key)
        native = (native + width - 1) // width * width
        checks.append(f'_Static_assert(offsetof({name}, {key}) == {native}, "{name}.{key}");')
        checks.append(f'_Static_assert(sizeof((({name}*)0)->{key}) == {width}, "{name}.{key}");')
        native += width
    assert wire == len(data)
    return checks


def check_packet_layouts():
    path = ROOT / "fixtures/hash-domains-v1/adapter-contracts/packet-sentinels.json"
    packets = json.loads(path.read_text())["packets"]
    assert len({p["name"] for p in packets}) == len(packets) >= 28
    assert {"NetworkSwitchResult", "PassphraseContextStateResult", "RevealReadResult"} <= {p["name"] for p in packets}
    lines = ['#include <stddef.h>', '#include "vault_mobile.h"']
    for packet in packets:
        lines.extend(packet_assertions(packet))
    subprocess.run(["cc", "-std=c11", "-x", "c", "-fsyntax-only", "-I",
                    str(ROOT / "crates/vizor-vault-mobile/include"), "-"],
                   input="\n".join(lines) + "\n", text=True, check=True)


def check_simulator(public_symbols):
    # Rust linkage alone would allow an entry point absent from the platform header.
    sources = ROOT / "crates/vizor-vault-simulator"
    calls = {symbol for path in sources.rglob("*.rs")
             for symbol in re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", path.read_text())}
    assert calls and calls <= public_symbols, sorted(calls - public_symbols)
    tree = subprocess.check_output(
        ["cargo", "tree", "--locked", "-p", "vizor-vault-simulator", "--edges",
         "normal,build,features", "--prefix", "none", "--format", "{p}|{f}"],
        cwd=ROOT, text=True, timeout=120)
    for forbidden in ("test-authorization", "vizor-vault-test-host", "native-test-isolation"):
        assert forbidden not in tree, forbidden


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--library", type=Path)
    parser.add_argument("--target-dir", type=Path)
    parser.add_argument("--round-fixtures", type=Path, required=True)
    args = parser.parse_args()
    if args.library is not None and args.target_dir is not None:
        parser.error("use either --library or --target-dir")
    for name in ("mobile-abi.json", "mobile-response.pb", "mobile-response-display.json"):
        (ROOT / "artifacts" / name).unlink(missing_ok=True)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    target_dir = args.target_dir
    if target_dir is None and args.library is None:
        configured = os.environ.get("CARGO_TARGET_DIR")
        target_dir = Path(configured) if configured else ROOT / "target"
    if target_dir is not None and not target_dir.is_absolute():
        target_dir = ROOT / target_dir
    library_path = args.library or target_dir / "debug" / ("libvizor_vault_mobile" + suffix)
    library = ctypes.CDLL(str(library_path))
    header = (ROOT / "crates/vizor-vault-mobile/include/vault_mobile.h").read_text()
    declarations = re.sub(r"/\*.*?\*/", "", header, flags=re.S)
    public_symbols = set(re.findall(r"\b(vault_[a-z0-9_]+)\s*\(", declarations))
    assert public_symbols
    check_exports(library_path, public_symbols)
    check_packet_layouts()
    check_simulator(public_symbols)
    for symbol in sorted(public_symbols):
        assert hasattr(library, symbol), f"declared native ABI missing: {symbol}"
    for retired in ('vault_custody_challenge', 'vault_custody_check_confirmation', 'vault_custody_confirm',
                    'vault_qr_lifetime_policy', 'vault_qr_lifetime_policy_set'):
        assert retired not in public_symbols and not hasattr(library, retired), retired
    library.vault_mobile_call.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_mobile_call.restype = Buffer
    library.vault_wallet_call.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_wallet_call.restype = FinishResult
    library.vault_passphrase_context_status.argtypes = []
    library.vault_passphrase_context_status.restype = ContextStateResult
    library.vault_mobile_free.argtypes = [Buffer]
    library.vault_mobile_free.restype = None
    library.vault_native_cancel_handle.argtypes = [Token]
    library.vault_native_cancel_handle.restype = ctypes.c_uint32
    for name in ("vault_custody_dictionary",):
        getattr(library, name).argtypes = []
        getattr(library, name).restype = FinishResult
    library.vault_custody_create.argtypes = []
    library.vault_custody_create.restype = LeaseResult
    library.vault_custody_restore.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_restore.restype = LeaseResult
    library.vault_custody_complete_restore.argtypes = [Token]
    library.vault_custody_complete_restore.restype = FinishResult
    for name in ("vault_custody_words", "vault_custody_quiz_begin", "vault_custody_complete_creation"):
        getattr(library, name).argtypes = [Token]
        getattr(library, name).restype = FinishResult
    library.vault_custody_quiz_choose.argtypes = [Token, ctypes.c_uint64, ctypes.c_uint8]
    library.vault_custody_quiz_choose.restype = FinishResult
    library.vault_custody_quiz_resume.argtypes = [Token, ctypes.c_uint64]
    library.vault_custody_quiz_resume.restype = FinishResult
    library.vault_custody_quiz_return.argtypes = [Token]
    library.vault_custody_quiz_return.restype = ctypes.c_uint32
    library.vault_custody_abort.argtypes = [Token]
    library.vault_custody_abort.restype = ctypes.c_uint32
    library.vault_custody_export_begin.argtypes = [
        ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_custody_export_begin.restype = LeaseResult
    assert ctypes.sizeof(LeaseResult) == 36
    assert ctypes.sizeof(RoundLeaseResult) == 36
    assert ctypes.sizeof(RoundScanResult) == 52
    assert RoundScanResult.frame_state.offset == 44
    assert RoundScanResult.frame_reply.offset == 48
    assert ctypes.sizeof(VaultCameraSnapshot) == 40
    assert ctypes.sizeof(VaultCameraFrameResult) == 72
    assert [getattr(VaultCameraFrameResult, name).offset for name in (
        "status", "effects", "dirty_owners", "reply", "flags", "ticket", "wake_ms", "outcome",
        "error", "error_status", "purpose", "claim", "unique_fragments",
        "expected_fragments",
    )] == [0, 4, 8, 12, 16, 24, 32, 40, 44, 48, 52, 56, 64, 68]
    library.vault_camera_frame.argtypes = [
        ctypes.c_uint64, ctypes.c_uint64, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_camera_frame.restype = VaultCameraFrameResult
    library.vault_camera_frame_delivered.argtypes = [
        ctypes.c_uint64, ctypes.c_uint64, ctypes.c_uint32,
    ]
    library.vault_camera_frame_delivered.restype = ctypes.c_uint32
    unknown_frame = library.vault_camera_frame(0xDEAD, 1, None, 0)
    assert (unknown_frame.status, unknown_frame.outcome, unknown_frame.claim) == (0, 1, 0)
    oversize_unknown = library.vault_camera_frame(0xDEAD, 1, None, 128 * 1024 + 1)
    assert (oversize_unknown.status, oversize_unknown.outcome,
            oversize_unknown.claim) == (0, 1, 0)
    assert library.vault_camera_frame_delivered(0xDEAD, 0, 1) == 0
    assert library.vault_camera_frame_delivered(0xDEAD, 0, 99) == 1
    library.vault_unified_scan_adopt_address.argtypes = [ctypes.c_uint64]
    library.vault_unified_scan_adopt_address.restype = ctypes.c_uint32
    library.vault_unified_scan_adopt_round.argtypes = [ctypes.c_uint64]
    library.vault_unified_scan_adopt_round.restype = RoundScanResult
    library.vault_work_begin.argtypes = [ctypes.c_uint32]
    library.vault_work_begin.restype = ctypes.c_uint64
    library.vault_work_end.argtypes = [ctypes.c_uint64]
    library.vault_work_end.restype = ctypes.c_uint32
    library.vault_lifecycle_event.argtypes = [
        ctypes.c_uint32, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64,
    ]
    library.vault_lifecycle_event.restype = LifecycleResult
    library.vault_camera_snapshot.argtypes = [ctypes.c_uint64]
    library.vault_camera_snapshot.restype = VaultCameraSnapshot
    library.vault_camera_reserve.argtypes = [
        ctypes.c_uint64, ctypes.c_int64, ctypes.c_uint64, ctypes.c_uint32,
    ]
    library.vault_camera_reserve.restype = LifecycleResult
    library.vault_policy_setting_logged.argtypes = [ctypes.c_uint32] * 5
    library.vault_policy_setting_logged.restype = PolicyResult
    library.vault_security_event.argtypes = [
        ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint64, ctypes.c_uint32,
    ]
    library.vault_security_event.restype = LifecycleResult
    library.vault_security_signal.argtypes = [
        ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
        ctypes.c_uint32, ctypes.c_uint32,
    ]
    library.vault_security_signal.restype = LifecycleResult
    library.vault_security_log_flush.argtypes = []
    library.vault_security_log_flush.restype = ctypes.c_uint32
    library.vault_security_log_read.argtypes = [
        ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t, ctypes.c_uint32,
        ctypes.c_uint32,
    ]
    library.vault_security_log_read.restype = FinishResult
    library.vault_unified_flow_snapshot.argtypes = [ctypes.c_uint64]
    library.vault_unified_flow_snapshot.restype = FlowSnapshot
    library.vault_custody_export_finish.argtypes = [Token]
    library.vault_custody_export_finish.restype = FinishResult
    library.vault_custody_export_cancel.argtypes = [Token]
    library.vault_custody_export_cancel.restype = ctypes.c_uint32
    library.vault_custody_validate.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_validate.restype = ctypes.c_uint32
    library.vault_custody_render_account.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.vault_custody_render_account.restype = DisplayResult
    library.vault_custody_pq_account_qr.argtypes = [
        ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_custody_pq_account_qr.restype = FinishResult
    library.vault_viewing_install_begin.argtypes = []
    library.vault_viewing_install_begin.restype = ViewingInstallResult
    library.vault_custody_viewing_install_prepare.argtypes = [
        Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_custody_viewing_install_prepare.restype = ctypes.c_uint32
    library.vault_viewing_install_commit.argtypes = [Token]
    library.vault_viewing_install_commit.restype = ctypes.c_uint32
    library.vault_viewing_install_cancel.argtypes = [Token]
    library.vault_viewing_install_cancel.restype = ctypes.c_uint32
    library.vault_viewing_invalidate.argtypes = []
    library.vault_viewing_invalidate.restype = ctypes.c_uint32
    library.vault_viewing_status.argtypes = []
    library.vault_viewing_status.restype = ctypes.c_uint32
    library.vault_network_state.argtypes = []
    library.vault_network_state.restype = NetworkStateResult
    library.vault_network_bind_current.argtypes = [
        ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_network_bind_current.restype = ctypes.c_uint32
    library.vault_network_switch_begin.argtypes = [
        ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_network_switch_begin.restype = NetworkSwitchResult
    library.vault_network_switch_prepare.argtypes = [
        Token, ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t,
    ]
    library.vault_network_switch_prepare.restype = ctypes.c_uint32
    library.vault_network_switch_commit.argtypes = [Token]
    library.vault_network_switch_commit.restype = ctypes.c_uint32
    assert ctypes.sizeof(NetworkStateResult) == 16
    assert NetworkStateResult.epoch.offset == 8
    assert ctypes.sizeof(NetworkSwitchResult) == 40
    assert NetworkSwitchResult.requires_read.offset == 36
    pointer = ctypes.POINTER(ctypes.c_uint8)
    round_functions = {
        "vault_custody_round_scan_begin": ([], RoundScanResult),
        "vault_round_scan_frame": ([Token, pointer, ctypes.c_size_t], RoundScanResult),
        "vault_round_acknowledge_hidden": ([Token], RoundHiddenAckResult),
        "vault_round_prepare_hidden": ([Token], RoundPreparedResult),
        "vault_round_prepared_review": ([Token], RoundReviewResult),
        "vault_round_commit_prepared": ([Token, pointer, ctypes.c_size_t], RoundCommitResult),
        "vault_round_prepared_state": ([Token], RoundCommitResult),
        "vault_round_abort_prepared": ([Token], RoundAbortResult),
        "vault_round_cancel_intake": ([Token], ctypes.c_uint32),
        "vault_custody_round_review": ([Token], RoundReviewResult),
        "vault_round_approve": ([Token, pointer, ctypes.c_size_t, ctypes.c_uint64], RoundLeaseResult),
        "vault_custody_round_finish": ([Token, pointer, ctypes.c_size_t, ctypes.c_uint64], RoundResponseResult),
        "vault_round_redisplay": ([RoundResponseHandle, ctypes.c_uint64], DisplayResult),
        "vault_round_response_frame": ([RoundResponseHandle, ctypes.c_uint32], RoundFrameResult),
        "vault_round_terminal_cancel": ([Token], ctypes.c_uint32),
    }
    for name, (arguments, result) in round_functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    assert ctypes.sizeof(RoundPreparedResult) == 204
    assert RoundPreparedResult.review_binding.offset == 104
    assert RoundPreparedResult.review_bytes.offset == 136
    assert RoundPreparedResult.response.offset == 140
    assert ctypes.sizeof(RoundCommitResult) == 104
    assert RoundCommitResult.review.offset == 8
    assert ctypes.sizeof(RoundAbortResult) == 8
    # Retired C symbol names stay fixed across Rust module moves.
    for retired in ("vault_native_begin", "vault_native_finish", "vault_spend_scan_begin",
                    "vault_custody_begin_review_scan", "vault_unified_scan_adopt_spend",
                    "vault_custody_pq_receive_address", "vault_pq_transparent_signing_policy_set"):
        assert not hasattr(library, retired), retired
    frames = json.loads((args.round_fixtures / "base-ordinary-ironwood/rounds/000-request-frames.json").read_text())["frames"]
    assert 1 < len(frames) <= LIMITS["requestSourceParts"]

    def feed_round(scan):
        result = None
        for frame in frames:
            assert isinstance(frame, list) and frame[:4] == [8, 1, 16, 4] and len(frame) <= 1568
            assert all(type(b) is int and 0 <= b <= 255 for b in frame)
            source = (ctypes.c_uint8 * len(frame)).from_buffer_copy(bytes(frame))
            result = library.vault_round_scan_frame(scan, source, len(source))
        assert result is not None
        return result

    def camera_event(event, now_ms, camera, facts=1):
        return library.vault_lifecycle_event(event, now_ms, facts, camera)

    def start_round_scan():
        work = library.vault_work_begin(3)
        assert work != 0
        scan = library.vault_custody_round_scan_begin()
        assert scan.status == 0
        reserved = library.vault_camera_reserve(work, 7, 20, 1)
        assert reserved.status == 0 and reserved.reply == 0 and reserved.ticket != 0, (reserved.status, reserved.reply, reserved.ticket, library.vault_camera_snapshot(0).phase, library.vault_camera_snapshot(0).ticket, library.vault_viewing_status())
        camera = reserved.ticket
        started = camera_event(57, 20, camera)
        assert started.status == 0
        snap = library.vault_camera_snapshot(camera)
        assert snap.ticket == camera and snap.phase == 3 and snap.actions & 1
        ack = library.vault_lifecycle_event(67, 20, 1, (snap.revision << 32) | camera)
        assert ack.status == 0
        assert camera_event(58, 21, camera).status == 0
        assert camera_event(59, 22, camera).status == 0
        snap = library.vault_camera_snapshot(camera)
        assert snap.phase == 5 and snap.actions & (32 | 64)
        ack = library.vault_lifecycle_event(67, 22, 1, (snap.revision << 32) | camera)
        assert ack.status == 0
        return work, scan, camera

    def stop_round_camera(camera):
        closed = camera_event(64, 30, camera)
        assert closed.status == 0
        hidden = camera_event(65, 30, camera)
        assert hidden.status == 0
        released = camera_event(62, 30, camera)
        assert released.status == 0
        assert library.vault_camera_snapshot(0).ticket == 0

    def end_round_work(work):
        assert library.vault_work_end(work) == 0

    def take(result):
        try:
            if result.status == 0:
                assert result.response.data and 0 < result.response.len <= CAP
                return result.status, ctypes.string_at(result.response.data, result.response.len)
            assert not result.response.data and result.response.len == 0
            return result.status, b""
        finally:
            library.vault_mobile_free(result.response)

    def secret_call(function, data, *prefix, suffix=()):
        source = (ctypes.c_uint8 * len(data)).from_buffer_copy(data)
        try:
            return function(*prefix, source, len(data), *suffix)
        finally:
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def prepare_viewing(install, data):
        # Model the native platform boundary: protected plaintext is erased
        # before the staged viewing identity can be committed as process Ready.
        source = (ctypes.c_uint8 * len(data)).from_buffer_copy(data)
        try:
            return library.vault_custody_viewing_install_prepare(
                install, source, len(data),
            )
        finally:
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def call(command):
        encoded = json.dumps(command, separators=(",", ":")).encode()
        payload = (ctypes.c_uint8 * len(encoded)).from_buffer_copy(encoded)
        response = library.vault_mobile_call(payload, len(encoded))
        try:
            assert response.data and 0 < response.len <= CAP
            return json.loads(ctypes.string_at(response.data, response.len))
        finally:
            library.vault_mobile_free(response)

    fixture = ROOT / "fixtures/hash-domains-v1/native-vault"
    command = {"op": "open", "account": (fixture / "account-export.pb").read_bytes().hex(),
               "request": (fixture / "request.pb").read_bytes().hex()}
    assert call({"op": "reset"}) == {"ok": True}
    initial_network = library.vault_network_state()
    assert (initial_network.status, initial_network.network, initial_network.epoch) == (0, 1, 1)
    # Removed JSON admission commands must remain unreachable, even with
    # otherwise valid public fixture data. Network admission is checked below
    # through the real vault-derived viewing identity and native scan entry.
    removed_commands = [command, {"op": "scanbegin", "account": command["account"]},
                        {"op": "displayaccount", "account": command["account"]}]
    for removed in removed_commands:
        assert call(removed) == {"ok": False, "error": "invalid_json"}
    word_bytes = bytes(46) + (102).to_bytes(2, "big")
    status, dictionary = take(library.vault_custody_dictionary())
    assert status == 0 and len(dictionary.splitlines()) == 2048
    assert dictionary.splitlines()[0] == b"abandon" and dictionary.splitlines()[102] == b"art"
    for data in (word_bytes[:47], word_bytes + b"\x00", b"\x08\x00" + word_bytes[2:], bytes(48)):
        rejected = secret_call(library.vault_custody_restore, data)
        assert rejected.status == 1 and bytes(rejected.lease.bytes) == bytes(32)
    assert library.vault_custody_restore(None, 48).status == 1

    def quiz(result, expected_outcome, expected_index, expected_attempts):
        status, packet = take(result)
        assert status == 0 and len(packet) == 22
        assert tuple(packet[:4]) == (1, expected_outcome, expected_index, expected_attempts)
        generation = int.from_bytes(packet[4:12], "big")
        assert generation > 0
        options = tuple(int.from_bytes(packet[12 + slot * 2:14 + slot * 2], "big") for slot in range(5))
        # Resumed (5) is a live challenge; only terminal outcomes carry no options.
        if expected_outcome in (0, 1, 2, 5):
            assert all(0 <= word < 2048 for word in options)
            assert len({dictionary.splitlines()[word][0] for word in options}) == 5
        else:
            assert not any(options)
        return generation, options

    def correct(words, index, options):
        return options.index(int.from_bytes(words[index * 2:index * 2 + 2], "big"))

    def confirmed_payload(generate=False):
        result = library.vault_custody_create() if generate else secret_call(library.vault_custody_restore, word_bytes)
        assert result.status == 0
        token = result.lease
        assert library.vault_custody_create().status == 4
        assert AddressFlow(library).start() == 4
        status, words = take(library.vault_custody_words(token))
        assert status == 0 and len(words) == 48
        if not generate:
            assert words == word_bytes
            assert take(library.vault_custody_quiz_begin(token)) == (3, b"")
            status, payload = take(library.vault_custody_complete_restore(token))
            assert status == 0 and len(payload) == 80
            assert take(library.vault_custody_complete_restore(token)) == (6, b"")
            return payload
        assert take(library.vault_custody_complete_creation(token)) == (3, b"")
        step, options = quiz(library.vault_custody_quiz_begin(token), 0, 0, 3)
        assert take(library.vault_custody_quiz_begin(token)) == (3, b"")
        assert take(library.vault_custody_quiz_choose(token, step, 5)) == (3, b"")
        for remaining in (2, 1):
            wrong_slot = (correct(words, 0, options) + 1) % 5
            next_step, new_options = quiz(library.vault_custody_quiz_choose(token, step, wrong_slot), 2, 0, remaining)
            assert next_step > step and set(options) == set(new_options)
            assert take(library.vault_custody_quiz_choose(token, step, wrong_slot)) == (3, b"")
            step, options = next_step, new_options
        resumed_step, resumed_options = quiz(library.vault_custody_quiz_resume(token, step), 5, 0, remaining)
        assert resumed_step > step and set(options) == set(resumed_options)
        assert take(library.vault_custody_quiz_resume(token, step)) == (3, b"")
        assert take(library.vault_custody_quiz_choose(token, step, 0)) == (3, b"")
        step, options = resumed_step, resumed_options
        for index in range(24):
            assert take(library.vault_custody_complete_creation(token)) == (3, b"")
            next_step, options = quiz(
                library.vault_custody_quiz_choose(token, step, correct(words, index, options)),
                4 if index == 23 else 1, min(23, index + 1), 1,
            )
            assert next_step > step
            step = next_step
        status, payload = take(library.vault_custody_complete_creation(token))
        assert status == 0 and len(payload) == 80
        assert take(library.vault_custody_words(token)) == (6, b"")
        assert take(library.vault_custody_complete_creation(token)) == (6, b"")
        return payload

    payload = confirmed_payload()
    original_payload = bytes(payload)
    wrong_account_payload = confirmed_payload(generate=True)
    exhausted = library.vault_custody_create()
    assert exhausted.status == 0
    token = exhausted.lease
    status, words = take(library.vault_custody_words(token))
    assert status == 0
    step, options = quiz(library.vault_custody_quiz_begin(token), 0, 0, 3)
    for remaining in (2, 1, 0):
        slot = (correct(words, 0, options) + 1) % 5
        step, options = quiz(
            library.vault_custody_quiz_choose(token, step, slot),
            2 if remaining else 3, 0, remaining,
        )
    assert take(library.vault_custody_quiz_choose(token, step, 0)) == (3, b"")
    assert take(library.vault_custody_complete_creation(token)) == (3, b"")
    assert take(library.vault_custody_quiz_begin(token)) == (3, b"")
    assert library.vault_custody_quiz_return(token) == 0
    assert take(library.vault_custody_words(token)) == (0, words)
    replacement_step, _ = quiz(library.vault_custody_quiz_begin(token), 0, 0, 3)
    assert replacement_step > step
    assert take(library.vault_custody_quiz_choose(token, step, 0)) == (3, b"")
    assert library.vault_custody_abort(token) == 0
    replacement = library.vault_custody_create()
    assert replacement.status == 0
    assert take(library.vault_custody_quiz_choose(token, replacement_step, 0)) == (6, b"")
    assert take(library.vault_custody_words(replacement.lease))[0] == 0
    assert library.vault_custody_abort(replacement.lease) == 0
    assert secret_call(library.vault_custody_validate, payload) == 0
    assert library.vault_custody_validate(None, 80) == 1
    for length in (0, 32, 64, 79, 81):
        assert secret_call(library.vault_custody_validate, (payload + bytes(81))[:length]) == 1
    # Before selection, a valid record has no viewing identity. Grant checks follow selection.
    assert take(library.vault_custody_pq_account_qr(None, 80)) == (1, b"")
    for length in (0, 79, 81):
        refused = secret_call(library.vault_custody_pq_account_qr, (payload + bytes(81))[:length])
        assert take(refused) == (1, b"")
    assert take(secret_call(library.vault_custody_pq_account_qr, payload)) == (14, b"")
    fixture_export = (fixture / "account-export.pb").read_bytes()
    # Compare the live export with the independently packaged current account.
    assert hashlib.sha256(fixture_export).hexdigest() == (
        "523df10b6a40bdf1dd616003c70f0e06f8b70ea60376e6e42786625c825095da"
    )
    expected_mobile_export = (
        args.round_fixtures / "base-ordinary-ironwood/account-export.pb"
    ).read_bytes()
    viewing_account = (ROOT / "fixtures/sapling-viewing-account/testnet-account.pb").read_bytes()
    shielded = (ROOT / "fixtures/sapling-viewing-account/testnet-shielded-pq.pb").read_bytes()
    assert fixture_export == viewing_account == shielded[:-144]
    assert shielded == expected_mobile_export
    assert hashlib.sha256(shielded).hexdigest() == (
        "f4fac8d2d82fae9612e0a8d9dbaf3f812f5acbf95c6016b24b795bd4bcc47d0a"
    )
    decode_account_export(viewing_account)
    export_intent = bytes([0xA5]) * 32
    assert library.vault_custody_export_begin(2, None, 32).status == 1
    for invalid in (b"", bytes(31), bytes(32), bytes(33)):
        refused = secret_call(library.vault_custody_export_begin, invalid, 2)
        assert refused.status == 1 and not any(refused.lease.bytes)
    # The separate Quantum-Safe read is gone; one read returns both addresses.
    assert secret_call(library.vault_custody_export_begin, export_intent, 3).status == 1
    assert secret_call(library.vault_custody_export_begin, export_intent, 2).status == 14
    unavailable_export = secret_call(library.vault_custody_export_begin, export_intent, 1)
    assert unavailable_export.status == 14 and bytes(unavailable_export.lease.bytes) == bytes(32)
    export_viewing = library.vault_viewing_install_begin()
    assert export_viewing.status == 0
    assert prepare_viewing(export_viewing.install, payload) == 0
    assert library.vault_viewing_install_commit(export_viewing.install) == 0
    initial_network = library.vault_network_state()
    assert (initial_network.status, initial_network.network) == (0, 1)

    def prepared_address_export(network):
        # No wallet credential, read grant or protected record is supplied.
        reserved = secret_call(library.vault_custody_export_begin, export_intent, 2)
        assert reserved.status == 0 and any(reserved.lease.bytes)
        try:
            status, encoded = take(library.vault_custody_export_finish(reserved.lease))
            assert status == 0 and len(encoded) <= 96 * 1024
            display = packed_display(encoded)
            assert display["kind"] == "receiveAddress"
            prepared = display["quantumSafe"]
            assert display["network"] == network
            if network == "mainnet":
                assert display["address"].startswith("u1") and prepared["address"].startswith("tu1")
            else:
                assert network == "testnet"
                expected = json.loads((ROOT / "fixtures/mobile/pq-public-vault-testnet.json").read_text())
                assert prepared["address"] == expected["receiveAddress"]
            assert take(library.vault_custody_export_finish(reserved.lease)) == (6, b"")
            return prepared
        finally:
            assert library.vault_custody_export_cancel(reserved.lease) in (0, 5, 6)

    assert prepared_address_export("mainnet") == prepared_address_export("mainnet")
    assert take(secret_call(library.vault_custody_pq_account_qr, payload)) == (3, b"")
    # Untrusted Testnet QR bytes cannot change the installed Mainnet selection.
    wrong_work, wrong_network_scan, wrong_camera = start_round_scan()
    assert any(wrong_network_scan.scan.bytes)
    wrong_result = feed_round(wrong_network_scan.scan)
    assert wrong_result.status == 11
    stop_round_camera(wrong_camera)
    end_round_work(wrong_work)
    after_rejection = library.vault_network_state()
    assert (after_rejection.status, after_rejection.network, after_rejection.epoch) == (
        initial_network.status, initial_network.network, initial_network.epoch,
    )
    wallet_storage = ensure_public_testnet_storage(library)

    generation, authorization, ticket = authorize_public_testnet_fixture(library, exercise_owners=True)

    def advance_switch(step):
        result = library.vault_protected_switch_step(ticket, step, 1, 1)
        assert result.status == 0

    advance_switch(1)
    assert library.vault_network_switch_begin(2, generation, 32, None, 0).status == 6
    switch = library.vault_network_switch_begin(2, generation, 32, authorization.bytes, 32)
    ctypes.memset(authorization.bytes, 0, 32)
    assert switch.status == 0 and switch.requires_read == 1
    assert library.vault_network_switch_commit(switch.token) == 4
    assert library.vault_network_state().network == 1
    assert library.vault_network_state().epoch == initial_network.epoch
    advance_switch(3)
    assert secret_call(library.vault_network_switch_prepare, payload, switch.token) == 0
    advance_switch(4)
    advance_switch(5)
    assert library.vault_network_state().network == 1
    assert library.vault_network_state().epoch == initial_network.epoch
    assert library.vault_network_switch_commit(switch.token) == 0
    advance_switch(6)
    advance_switch(7)
    retire = library.vault_protected_switch_snapshot(ticket)
    assert retire.action == 64
    assert library.vault_protected_switch_ack(ticket, retire.revision, 1).status == 0
    assert library.vault_protected_switch_snapshot(ticket).action == 0
    assert library.vault_work_end(ticket) == 0
    assert library.vault_network_switch_commit(switch.token) == 6
    selected_network = library.vault_network_state()
    assert selected_network.status == 0 and selected_network.network == 2
    assert selected_network.epoch == initial_network.epoch + 1
    ctypes.memset(generation, 0, ctypes.sizeof(generation))

    assert prepared_address_export("testnet") == prepared_address_export("testnet")

    ticket = library.vault_work_begin(4)
    assert ticket != 0
    started = library.vault_lifecycle_event(47, 0, 1, ticket)
    assert started.status == 0 and started.effects == 0
    rejected_round = library.vault_unified_scan_adopt_round(ticket)
    assert rejected_round.status == 2 and not any(rejected_round.scan.bytes)
    assert rejected_round.unique_fragments == rejected_round.expected_fragments == 0
    assert rejected_round.frame_state == 0
    assert rejected_round.frame_reply == 0
    assert library.vault_work_end(ticket) == 0
    assert library.vault_unified_flow_snapshot(ticket).phase == 0

    assert call({"op": "reset", "unexpected": True}) == {"ok": False, "error": "invalid_json"}
    for operation in ("review", "scanframe", "cancel", "sign", "authorize", "seed", "recover"):
        assert call({"op": operation}) == {"ok": False, "error": "invalid_json"}

    def wallet_call(command, *, root=b"", pin=b"", material=b"", clock=b"", token=b"", kind=b""):
        # Document and counter fields are Rust-owned and must stay empty.
        packet = wallet_packet((root, b"", b"", pin, material, clock, token, kind))
        try:
            source = (ctypes.c_uint8 * len(packet)).from_buffer(packet)
            status, reply = take(library.vault_wallet_call(command, source, len(packet)))
            assert status == 0
            return wallet_reply(reply)
        finally:
            packet[:] = bytes(len(packet))

    # Real native selected-wallet setup, using the same public restored seed.
    # A temporary installed vault area models Rust-owned wallet files on the
    # host; document and counter fields stay empty in every command packet.
    # The earlier public fixture used the same single installed area. Start
    # this scenario from fresh files while keeping its live selection, so the
    # next setup refusal is still exercised before the explicit Lock.
    for name in ("wallets.bin", "attempts.bin", "root.bin", "root.prepare"):
        (Path(wallet_storage) / name).unlink(missing_ok=True)
    wallet_clock = bytes([0xD1]) * 16 + bytes(8)
    wallet_pin = bytearray(b"012345")
    root_reply = wallet_call(0, kind=b"\x00")
    assert root_reply["outcome"] == 0 and len(root_reply["extra"]) == 64
    wallet_root = bytearray(root_reply["extra"])
    empty = wallet_call(1, root=wallet_root)
    assert empty["outcome"] == 0 and len(empty["document"]) == 1652
    wallet_document = bytearray(empty["document"])
    wallet_counter = bytearray()

    def persist_wallet_reply(reply):
        assert len(reply["counter"]) == 128 and len(reply["document"]) == 1652
        wallet_document[:] = reply["document"]
        wallet_counter[:] = reply["counter"]
        assert bytes(wallet_document) == reply["document"]
        assert bytes(wallet_counter) == reply["counter"]

    # The earlier selected public fixture is still live. Native setup must refuse
    # to replace it implicitly; retire it explicitly without changing networks.
    blocked_wallet = wallet_call(2, root=wallet_root, clock=wallet_clock, kind=b"\x06")
    assert blocked_wallet["outcome"] == 6 and not any(blocked_wallet["token"]), (
        "live-view setup refusal: outcome=" + str(blocked_wallet["outcome"]) +
        " wait=" + str(blocked_wallet["wait"]) +
        " checkpointBytes=" + str(len(blocked_wallet["counter"])))
    assert not blocked_wallet["counter"] and not blocked_wallet["document"] and not blocked_wallet["extra"]
    assert wallet_call(6)["outcome"] == 0
    assert library.vault_viewing_status() == 14
    network_after_retirement = library.vault_network_state()
    assert (network_after_retirement.status, network_after_retirement.network, network_after_retirement.epoch) == (
        selected_network.status, selected_network.network, selected_network.epoch,
    )
    reserved_wallet = wallet_call(2, root=wallet_root, clock=wallet_clock, kind=b"\x06")
    assert reserved_wallet["outcome"] == 0 and any(reserved_wallet["token"]), (
        "selected-wallet setup reservation: outcome=" + str(reserved_wallet["outcome"]) +
        " wait=" + str(reserved_wallet["wait"]) +
        " checkpointBytes=" + str(len(reserved_wallet["counter"])))
    assert len(reserved_wallet["counter"]) == 128
    wallet_counter[:] = reserved_wallet["counter"]
    checked_wallet = wallet_call(3, root=wallet_root, pin=wallet_pin,
                                clock=wallet_clock, token=reserved_wallet["token"])
    assert checked_wallet["outcome"] == 7 and any(checked_wallet["token"])
    persist_wallet_reply(checked_wallet)
    checked_commit = wallet_call(33, token=checked_wallet["token"])
    assert checked_commit["outcome"] == 0
    checked_ack = wallet_call(4, token=checked_wallet["token"])
    assert checked_ack["outcome"] == 0 and any(checked_ack["token"])
    setup_draft = secret_call(library.vault_custody_restore, word_bytes)
    assert setup_draft.status == 0
    staged_wallet = wallet_call(14, root=wallet_root, material=bytes(setup_draft.lease.bytes),
                               token=checked_ack["token"],
                               kind=b"\x02" + b"2026-11")
    assert staged_wallet["outcome"] == 7 and any(staged_wallet["token"])
    assert len(staged_wallet["extra"]) == 17
    persist_wallet_reply(staged_wallet)
    staged_commit = wallet_call(33, token=staged_wallet["token"])
    assert staged_commit["outcome"] == 0
    setup_ack = wallet_call(4, token=staged_wallet["token"])
    assert setup_ack["outcome"] == 0 and not any(setup_ack["token"])
    selected_identity = wallet_call(22)
    assert selected_identity["outcome"] == 0
    assert selected_identity["extra"] == staged_wallet["extra"]
    assert library.vault_viewing_status() == 0
    assert library.vault_network_state().network == selected_network.network

    # Command 11 reads the selected slot independently of command 27/export.
    presentation = wallet_call(11)
    assert presentation["outcome"] == 0 and len(presentation["extra"]) == 149
    name_length = int.from_bytes(presentation["extra"][:2], "big")
    assert 1 <= name_length <= 64
    selected_name = presentation["extra"][2:2 + name_length]
    selected_name.decode("utf-8")
    assert presentation["extra"][2 + name_length:130] == bytes(128 - name_length)
    # Field 21 is length-delimited. The name bound guarantees a one-byte length.
    expected_named_export = (
        viewing_account + bytes([0xaa, 0x01, name_length]) + selected_name + shielded[-144:]
    )

    display_session = wallet_call(15)["extra"]
    display_context = library.vault_passphrase_context_status()
    assert display_context.status == 0 and display_context.generation > 0
    display_generation = display_context.generation.to_bytes(8, "little")
    projection = wallet_call(27, token=display_session, kind=display_generation)
    display_account, _ = decode_account_export(expected_mobile_export)
    # AccountExport Protobuf field 4 is the seed fingerprint behind the vault ID and avatar.
    display_fingerprint = display_account[4]
    display_hex = display_fingerprint[:4].hex().upper()
    expected_display = (display_hex[:4] + " " + display_hex[4:]).encode("ascii") + bytes([display_fingerprint[0] % 15 + 1]) + selected_name
    assert projection == {"outcome": 0, "wait": 0, "token": bytes(32),
                          "counter": b"", "document": b"", "extra": expected_display}
    assert wallet_call(27, token=display_session, kind=b"\x01")["outcome"] != 0
    assert wallet_call(27, token=display_session)["outcome"] != 0
    assert wallet_call(27, token=display_session, kind=bytes(8))["outcome"] != 0
    assert wallet_call(27, token=display_session[:-1], kind=display_generation)["outcome"] != 0

    def export_once():
        reserved = secret_call(library.vault_custody_export_begin, export_intent, 1)
        assert reserved.status == 0 and bytes(reserved.lease.bytes) != bytes(32)
        try:
            assert take(library.vault_custody_export_finish(reserved.lease)) == (6, b"")
            selected_session = wallet_call(15)
            assert selected_session["outcome"] == 0 and len(selected_session["extra"]) == 8
            attempt = wallet_call(2, root=wallet_root, material=bytes(reserved.lease.bytes),
                                  clock=wallet_clock, token=selected_session["extra"], kind=b"\x08")
            assert attempt["outcome"] == 0 and any(attempt["token"])
            assert len(attempt["counter"]) == 128
            wallet_counter[:] = attempt["counter"]
            prepared = wallet_call(3, root=wallet_root, pin=wallet_pin,
                                   clock=wallet_clock, token=attempt["token"])
            assert prepared["outcome"] == 7 and any(prepared["token"])
            assert prepared["document"] == bytes(wallet_document)
            assert prepared["extra"] == selected_identity["extra"]
            persist_wallet_reply(prepared)
            assert wallet_call(33, token=prepared["token"])["outcome"] == 0
            verified = wallet_call(4, token=prepared["token"])
            check_account_verification_reply(verified)
            for token in (prepared["token"], verified["token"]):
                denied = wallet_call(5, root=wallet_root, kind=token)
                assert denied["outcome"] == 6 and not denied["extra"]
            replay = wallet_call(4, token=prepared["token"])
            assert replay["outcome"] == 6 and not replay["extra"]
            result = take(library.vault_custody_export_finish(reserved.lease))
            assert take(library.vault_custody_export_finish(reserved.lease)) == (6, b"")
            return result
        finally:
            assert library.vault_custody_export_cancel(reserved.lease) in (0, 5, 6)

    export_status, mobile_export = export_once()
    assert export_status == 0 and mobile_export == expected_named_export
    rendered = secret_call(library.vault_custody_render_account, mobile_export)
    try:
        assert rendered.status == 0 and rendered.display.data and 4 < rendered.display.len <= 96 * 1024
        account_display = packed_display(ctypes.string_at(rendered.display.data, rendered.display.len))
        assert account_display["kind"] == "account" and "quantumStorage" not in account_display
    finally:
        library.vault_mobile_free(rendered.display)
    mobile_fields, _ = decode_account_export(mobile_export)
    expected_fields, _ = decode_account_export(expected_named_export)
    assert set(mobile_fields) == {2, 3, 4, 5, 6, 21, 25}
    assert mobile_fields[21].encode("utf-8") == selected_name
    assert mobile_fields == expected_fields
    assert 1 not in mobile_fields and 20 not in mobile_fields
    assert payload == original_payload
    # Purpose 5 is gone at both raw authorization and raw read boundaries.
    retired_intent = bytes([5]) + export_intent
    retired = wallet_call(2, root=wallet_root, material=retired_intent,
                          clock=wallet_clock, token=display_session, kind=b"\x07")
    assert retired["outcome"] != 0 and not any(retired["token"])
    denied = wallet_call(5, root=wallet_root, material=retired_intent, kind=bytes([0x75]) * 32)
    assert denied["outcome"] != 0 and not denied["extra"]

    def authorize_pq_account_read():
        intent = bytes([6]) + export_intent
        session = wallet_call(15)["extra"]
        attempt = wallet_call(2, root=wallet_root, material=intent,
                              clock=wallet_clock, token=session, kind=b"\x07")
        assert attempt["outcome"] == 0 and any(attempt["token"])
        wallet_counter[:] = attempt["counter"]
        prepared = wallet_call(3, root=wallet_root, pin=wallet_pin,
                               clock=wallet_clock, token=attempt["token"])
        assert prepared["outcome"] == 7
        persist_wallet_reply(prepared)
        assert wallet_call(33, token=prepared["token"])["outcome"] == 0
        grant = wallet_call(4, token=prepared["token"])
        assert grant["outcome"] == 0 and any(grant["token"])
        read = wallet_call(5, root=wallet_root, material=intent, kind=grant["token"])
        assert read["outcome"] == 0 and read["extra"] == payload
        return bytearray(read["extra"])

    # Receive display never confers account-export authority. Every account
    # reveal needs a fresh purpose6 grant, including after malformed arguments.
    assert take(secret_call(library.vault_custody_pq_account_qr, payload)) == (3, b"")
    for malformed in (False, True):
        record = authorize_pq_account_read()
        try:
            if malformed:
                assert take(library.vault_custody_pq_account_qr(None, 80)) == (1, b"")
                assert take(secret_call(library.vault_custody_pq_account_qr, record)) == (3, b"")
            else:
                status, encoded = take(secret_call(library.vault_custody_pq_account_qr, record))
                assert status == 0 and packed_display(encoded)["quantumStorage"] is True
                assert take(secret_call(library.vault_custody_pq_account_qr, record)) == (3, b"")
        finally:
            record[:] = bytes(len(record))
    for index in (0, 8, 10, 11, 15, 16, 48, 79):
        corrupted = bytearray(payload)
        corrupted[index] ^= 1
        assert secret_call(library.vault_custody_validate, corrupted) == 1
        # Export no longer accepts protected bytes. Exercise their real admission
        # boundary and prove a rejected replacement cannot alter the valid view.
        rejected_install = library.vault_viewing_install_begin()
        assert rejected_install.status == 0
        assert prepare_viewing(rejected_install.install, corrupted) == 1
        assert library.vault_viewing_install_cancel(rejected_install.install) == 0
        assert library.vault_viewing_status() == 0
        assert export_once() == (0, expected_named_export)
        corrupted[:] = bytes(len(corrupted))
    wallet_pin[:] = bytes(len(wallet_pin))
    wallet_root[:] = bytes(len(wallet_root))
    wallet_document[:] = bytes(len(wallet_document))
    wallet_counter[:] = bytes(len(wallet_counter))
    assert library.vault_viewing_invalidate() == 0
    assert secret_call(library.vault_custody_export_begin, export_intent, 2).status == 14
    draft = secret_call(library.vault_custody_restore, word_bytes).lease
    assert take(library.vault_custody_complete_creation(draft)) == (3, b"")
    assert take(library.vault_custody_words(draft)) == (0, word_bytes)
    status, restored = take(library.vault_custody_complete_restore(draft))
    assert status == 0 and len(restored) == 80
    assert take(library.vault_custody_words(draft)) == (6, b"")
    draft = library.vault_custody_create().lease
    assert call({"op":"reset"}) == {"ok":True}
    newer = library.vault_custody_create().lease
    assert library.vault_custody_abort(draft) == 6
    assert take(library.vault_custody_words(newer))[0] == 0
    assert library.vault_custody_abort(newer) == 0

    assert library.vault_viewing_status() == 14
    unavailable = library.vault_custody_round_scan_begin()
    assert unavailable.status == 14 and bytes(unavailable.scan.bytes) == bytes(32)

    staged = library.vault_viewing_install_begin()
    assert staged.status == 0 and bytes(staged.install.bytes) != bytes(32)
    assert library.vault_viewing_status() == 4
    # A staged or prepared viewing install is a pending selection mutation;
    # unlike the initial absent view above, request admission must stay pending.
    unavailable = library.vault_custody_round_scan_begin()
    assert unavailable.status == 4 and bytes(unavailable.scan.bytes) == bytes(32)
    assert library.vault_custody_viewing_install_prepare(staged.install, None, 80) == 1
    assert prepare_viewing(staged.install, payload[:79]) == 1
    assert prepare_viewing(staged.install, payload) == 0
    assert library.vault_viewing_status() == 4
    unavailable = library.vault_custody_round_scan_begin()
    assert unavailable.status == 4 and bytes(unavailable.scan.bytes) == bytes(32)
    assert library.vault_viewing_install_commit(staged.install) == 0
    assert library.vault_viewing_status() == 0
    assert library.vault_viewing_install_commit(staged.install) == 15

    cancelled = library.vault_viewing_install_begin()
    assert cancelled.status == 0
    assert prepare_viewing(cancelled.install, payload) == 0
    assert library.vault_viewing_install_cancel(cancelled.install) == 0
    assert library.vault_viewing_install_commit(cancelled.install) == 15
    assert library.vault_viewing_install_cancel(cancelled.install) == 15
    assert library.vault_viewing_status() == 0

    invalidated = library.vault_viewing_install_begin()
    assert invalidated.status == 0
    assert prepare_viewing(invalidated.install, payload) == 0
    assert library.vault_viewing_invalidate() == 0
    assert library.vault_viewing_install_commit(invalidated.install) == 15
    assert library.vault_viewing_status() == 14
    unavailable = library.vault_custody_round_scan_begin()
    assert unavailable.status == 14 and bytes(unavailable.scan.bytes) == bytes(32)

    replacement = library.vault_viewing_install_begin()
    assert replacement.status == 0
    assert prepare_viewing(replacement.install, payload) == 0
    assert library.vault_viewing_install_commit(replacement.install) == 0
    assert library.vault_viewing_status() == 0

    first = library.vault_custody_round_scan_begin()
    assert first.status == 0 and any(first.scan.bytes)
    rejected = library.vault_custody_round_scan_begin()
    assert rejected.status == 4 and not any(rejected.scan.bytes)
    assert library.vault_custody_create().status == 4
    assert call({"op": "reset"}) == {"ok": False, "error": "session_pending"}
    assert library.vault_round_cancel_intake(first.scan) == 0
    second = library.vault_custody_round_scan_begin()
    assert second.status == 0 and bytes(second.scan.bytes) != bytes(first.scan.bytes)
    assert library.vault_round_cancel_intake(first.scan) == 2
    assert library.vault_round_cancel_intake(second.scan) == 0

    def prepare_round_candidate():
        work, scan, camera = start_round_scan()
        ready = feed_round(scan.scan)
        assert ready.status == 0 and ready.frame_reply == 4
        stop_round_camera(camera)
        candidate = library.vault_round_prepare_hidden(scan.scan)
        assert candidate.status == 0 and candidate.outcome == 1
        assert any(candidate.candidate.bytes) and 0 < candidate.review_bytes <= CAP
        assert not any(candidate.response.display.bytes) and not any(candidate.response.acknowledgement.bytes)
        copied = library.vault_round_prepared_review(candidate.candidate)
        try:
            assert copied.status == 0 and copied.review_json.data
            assert bytes(copied.review.bytes) == bytes(candidate.candidate.bytes)
            assert copied.review_json.len == candidate.review_bytes
            assert bytes(copied.review_binding) == bytes(candidate.review_binding)
            decoded = json.loads(ctypes.string_at(copied.review_json.data, copied.review_json.len))
            assert decoded["review_binding"] == bytes(candidate.review_binding).hex()
        finally:
            library.vault_mobile_free(copied.review_json)
        pending = library.vault_round_prepared_state(candidate.candidate)
        assert (pending.status, pending.state) == (0, 1) and not any(pending.review.bytes)
        denied = library.vault_round_approve(candidate.candidate, candidate.review_binding, 32, 0)
        assert denied.status != 0 and not any(denied.lease.bytes)
        return work, scan, candidate

    prepared_work, prepared_scan, candidate = prepare_round_candidate()
    wrong = (ctypes.c_uint8 * 32).from_buffer_copy(candidate.review_binding)
    wrong[0] ^= 1
    refused = library.vault_round_commit_prepared(candidate.candidate, wrong, 32)
    assert refused.status != 0 and refused.state == 0
    assert not any(refused.review.bytes) and not any(refused.request_retire.bytes) and not any(refused.terminal_cancel.bytes)
    committed = library.vault_round_commit_prepared(candidate.candidate, candidate.review_binding, 32)
    duplicate = library.vault_round_commit_prepared(candidate.candidate, candidate.review_binding, 32)
    queried = library.vault_round_prepared_state(candidate.candidate)
    assert (committed.status, committed.state) == (0, 2)
    assert (duplicate.status, duplicate.state) == (0, 2)
    assert (queried.status, queried.state) == (0, 2)
    assert bytes(committed) == bytes(duplicate) == bytes(queried)
    assert library.vault_round_cancel_intake(prepared_scan.scan) == 0
    end_round_work(prepared_work)
    retired = library.vault_round_prepared_state(candidate.candidate)
    assert (retired.status, retired.state) == (0, 3) and not any(retired.review.bytes)
    prepared_work, prepared_scan, candidate = prepare_round_candidate()
    aborted = library.vault_round_abort_prepared(candidate.candidate)
    assert (aborted.status, aborted.retained) == (0, 0)
    repeated = library.vault_round_abort_prepared(candidate.candidate)
    assert (repeated.status, repeated.retained) == (0, 0)
    end_round_work(prepared_work)

    def review_round():
        work, scan, camera = start_round_scan()
        ready = feed_round(scan.scan)
        assert ready.status == 0 and ready.frame_state == 3 and ready.frame_reply == 4
        stop_round_camera(camera)
        acknowledged = library.vault_round_acknowledge_hidden(scan.scan)
        assert acknowledged.status == 0 and acknowledged.outcome == 1
        review = library.vault_custody_round_review(acknowledged.review)
        try:
            assert review.status == 0 and review.review_json.data and 0 < review.review_json.len <= CAP
            value = json.loads(ctypes.string_at(review.review_json.data, review.review_json.len))
            binding = bytes(review.review_binding)
            assert value["review_binding"] == binding.hex()
            assert value["profile"] == "signing_request" and value["schema_version"] == 1
            assert value["purpose"] == "payment" and value["network"] == "testnet"
            assert value["member_count"] == 1
        finally:
            library.vault_mobile_free(review.review_json)
        return work, acknowledged, binding

    # The same native round ABI used on both platforms replaces the retired
    # flat owner. Original-PCZT signature verification is also exercised by the
    # round ABI Rust tests and the mandatory native signing-UI lane.
    active_work, active, binding = review_round()
    try:
        wrong = bytearray(binding)
        wrong[0] ^= 1
        denied = secret_call(library.vault_round_approve, wrong, active.review, suffix=(0,))
        assert denied.status == 3 and not any(denied.lease.bytes)
        approved = secret_call(library.vault_round_approve, binding, active.review, suffix=(0,))
        assert approved.status == 0 and any(approved.lease.bytes)
        assert library.vault_custody_round_scan_begin().status == 4
        wrong_lease = Token.from_buffer_copy(approved.lease)
        wrong_lease.bytes[0] ^= 1
        assert secret_call(library.vault_custody_round_finish, payload, wrong_lease, suffix=(0,)).status == 6
        for length in (0, 79, 81):
            source = (ctypes.c_uint8 * max(80, length)).from_buffer_copy(payload + bytes(max(0, length - 80)))
            try:
                assert library.vault_custody_round_finish(approved.lease, source, length, 0).status == 1
            finally:
                ctypes.memset(source, 0, len(source))
        finished = secret_call(library.vault_custody_round_finish, payload, approved.lease, suffix=(0,))
        assert finished.status == 0
        assert secret_call(library.vault_custody_round_finish, payload, approved.lease, suffix=(0,)).status == 6
        displayed = library.vault_round_redisplay(finished.response, 0)
        try:
            assert displayed.status == 0 and displayed.display.data and 0 < displayed.display.len <= LIMITS["maximumMetadataBytes"]
            metadata = json.loads(ctypes.string_at(displayed.display.data, displayed.display.len))
            assert 21 <= metadata["maxSide"] <= LIMITS["maximumSide"]
            assert 1 <= metadata["itemCount"] <= LIMITS["maximumMembers"]
            assert 1 <= metadata["canonicalBytes"] <= LIMITS["maximumEnvelopeBytes"]
            assert "frames" not in metadata
        finally:
            library.vault_mobile_free(displayed.display)
        # Rust sends the schedule. Walk every slot it names: the primary cycle, the
        # coarser cycles, then the primary cycle's repair tail.
        slots = response_slots(metadata)
        for index, count_at in enumerate(slots):
            frame = library.vault_round_response_frame(finished.response, index)
            try:
                assert frame.status == 0 and frame.index == index and frame.frame_count == count_at
                assert 21 <= frame.side <= LIMITS["maximumSide"] and frame.side % 4 == 1
                assert frame.modules.data and frame.modules.len == (frame.side ** 2 + 7) // 8
                assert ctypes.string_at(frame.modules.data, frame.modules.len)[-1] & 0x7f == 0
            finally:
                library.vault_mobile_free(frame.modules)
        index = len(slots)
        rejected = library.vault_round_response_frame(finished.response, index)
        assert rejected.status == 1 and not rejected.modules.data and rejected.modules.len == 0
    finally:
        assert library.vault_round_terminal_cancel(active.terminal_cancel) == 0
        end_round_work(active_work)
    assert library.vault_viewing_invalidate() == 0
    assert library.vault_viewing_status() == 14

    policy = library.vault_policy_setting_logged(2, 4, 0, 0, 0)
    assert policy.status in (0, 7) and policy.value <= 60
    event = library.vault_security_event(99, 0, 0, 0)
    assert (event.status, event.effects, event.reply, event.flags, event.ticket, event.wake_ms) == (1, 0, 0, 0, 0, 0)
    empty_session = (ctypes.c_uint8 * 8)()
    signal = library.vault_security_signal(8, empty_session, 0, 0, 0)
    assert (signal.status, signal.ticket) == (1, 0)
    assert library.vault_security_log_flush() == 0
    log_read = library.vault_security_log_read(None, 0, 0, 0)
    assert log_read.status == 1 and not log_read.response.data and log_read.response.len == 0
    library.vault_mobile_free(log_read.response)

    destination = ROOT / "artifacts/mobile-abi.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "result": "passed",
        "librarySha256": hashlib.sha256(Path(library._name).read_bytes()).hexdigest(),
        "networkSetup": {"cold": "mainnet", "selected": "testnet", "requiresRead": 1,
                         "epochBefore": initial_network.epoch, "epochAfter": selected_network.epoch},
        "scope": "actual host C ABI, public BIP39 vault, canonical signing-round intake/approval/finish/frames; no OS storage or device execution",
        "checks": ["retired flat exports absent and JSON commands rejected", "shared reset preserves live round",
                   "selected network and exact epoch", "24-word checksum/range/length",
                   "draft exclusion and exact challenge generations", "all 24 choices and cumulative misses with explicit retry",
                   "canonical exact account export after selected credential kind8 zero ACK",
                   "account finish-before-auth, read-grant reuse and ACK replay rejected",
                   "corrupt protected payload rejected",
                   "prepared Quantum-Safe address buffer, repeated reveal and malformed intent refusals",
                   "Quantum-Safe keys account QR buffer and fresh purpose-6 grant consumption",
                   "viewing install staged/cancelled/stale boundary", "round foreign/stale intake exclusion",
                   "camera capture close then hidden ACK before review",
                   "camera frame result geometry, ignored unknown slot and input bound",
                   "round exact binding and one-use finish",
                   "bounded response metadata and native mutable frames with paired free",
                   "policy and security log ABI calls"],
    }, indent=2) + "\n")
    print("Mobile C ABI: BIP39 custody, viewing/network boundaries and canonical round signing passed.")


if __name__ == "__main__":
    main()
