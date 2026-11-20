#!/usr/bin/env python3
"""Verify the excluded Android CameraX QR path on one owned emulator."""

import argparse
import base64
import binascii
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import selectors
import stat
import struct
import subprocess
import sys
import time
import zipfile
import zlib


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
TEST_PACKAGE = PACKAGE + ".test"
OUTPUT = ROOT / "artifacts/android-camera-path"
REPORT = OUTPUT / "report.json"
# Test-only fixed pose for the installed Toren1BD wall geometry. The v2 macro
# loads equal current/target position and X*Y*Z rotation, then ends after 200ms.
# Wire/camera source: AOSP external/qemu emu-35-4-release, automation.proto,
# AutomationController.cpp, GlmHelpers.h and SceneCamera.cpp. No QR bytes change.
SCENE_POSTERS_SHA256 = "76df35d81794eb16636209d9d51759464a4fae51e4a9a454061ab29e4cf3039f"
SCENE_POSE = bytes.fromhex(
    "000000650802125c12220800120e0a0c4a0c1ac03333b33facdc22401a0e0a0c4a0c1ac03333b33facdc2240"
    "12220801120e0a0cda54aa41e6b817c3000000001a0e0a0cda54aa41e6b817c300000000"
    "1212080612060a0400007a441a060a0400007a44188084af5f00000005088084af5f"
)
SOURCE_PATHS = (
    "app/android",
    "app/lib",
    "app/assets",
    "crates",
    "fixtures/native-vault",
    ".fvmrc",
    "Cargo.toml",
    "Cargo.lock",
    "rust-toolchain.toml",
    "app/pubspec.yaml",
    "app/pubspec.lock",
    "scripts/verify-android-camera.py",
    "scripts/inspect-android-artifact.py",
    "scripts/decode-qr-raster.swift",
    "scripts/receive-address-qr.swift",
    "scripts/build-mobile-native.sh",
)


def run(command, *, stage, timeout=60, cwd=ROOT):
    result = subprocess.run(
        [str(item) for item in command],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(f"{stage} failed with exit {result.returncode}")
    return result.stdout


def file_identity(path, maximum):
    path = Path(path)
    details = path.lstat()
    if path.is_symlink() or not stat.S_ISREG(details.st_mode) or details.st_nlink != 1:
        raise RuntimeError("Camera evidence input must be one regular non-linked file")
    if not 1 <= details.st_size <= maximum:
        raise RuntimeError("Camera evidence input size is outside its bound")
    data = path.read_bytes()
    after = path.lstat()
    before_id = (details.st_dev, details.st_ino, details.st_size, details.st_mtime_ns, details.st_ctime_ns)
    after_id = (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns)
    if before_id != after_id or len(data) != details.st_size:
        raise RuntimeError("Camera evidence input changed while it was read")
    return {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}, data


def source_identity():
    names = run(
        ["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--", *SOURCE_PATHS],
        stage="source selection",
    )
    selected = sorted(set(names.split("\0")) - {""})
    if not selected:
        raise RuntimeError("Camera source selection is empty")
    return {name: file_identity(ROOT / name, 8 * 1024 * 1024)[0]["sha256"] for name in selected}


def verify_sources(expected, head):
    if source_identity() != expected:
        raise RuntimeError("Camera source identity changed during execution")
    if run(["git", "rev-parse", "HEAD"], stage="HEAD verification").strip() != head:
        raise RuntimeError("Camera source HEAD changed during execution")


def _overlap(left, right):
    return left == right or left in right.parents or right in left.parents


def validate_mutable_location(candidate, protected, label):
    candidate = Path(candidate)
    artifacts = (ROOT / "artifacts").resolve()
    lexical = Path(os.path.abspath(os.fspath(candidate)))
    resolved = candidate.resolve(strict=False)
    if artifacts != resolved and artifacts not in resolved.parents:
        raise RuntimeError(f"{label.capitalize()} must stay inside the repository artifacts directory")
    if candidate.is_symlink():
        raise RuntimeError(f"{label.capitalize()} must not be a symbolic link")
    for source in protected:
        source = Path(source)
        if _overlap(lexical, Path(os.path.abspath(os.fspath(source)))) or _overlap(
            resolved, source.resolve(strict=False)
        ):
            raise RuntimeError(f"{label.capitalize()} overlaps a protected input")
        if candidate.exists() and source.exists():
            candidate_stat, source_stat = candidate.lstat(), source.lstat()
            if (candidate_stat.st_dev, candidate_stat.st_ino) == (source_stat.st_dev, source_stat.st_ino):
                raise RuntimeError(f"{label.capitalize()} aliases a protected input")


def prepare_mutable_file(path, protected, label):
    path = Path(path)
    validate_mutable_location(path, protected, label)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        details = path.lstat()
        if not stat.S_ISREG(details.st_mode) or details.st_nlink != 1:
            raise RuntimeError(f"{label.capitalize()} must be one regular unlinked file")
        path.unlink()
    return path


def prepare_output_directory(path, protected, label):
    path = Path(path)
    validate_mutable_location(path, protected, label)
    if path.exists():
        details = path.lstat()
        if not stat.S_ISDIR(details.st_mode):
            raise RuntimeError(f"{label.capitalize()} must be a real directory")
        children = list(path.iterdir())
        for child in children:
            child_details = child.lstat()
            if child.is_symlink() or not stat.S_ISREG(child_details.st_mode) or child_details.st_nlink != 1:
                raise RuntimeError(f"{label.capitalize()} contains an unsafe prior output")
            validate_mutable_location(child, protected, f"{label} child")
        for child in children:
            child.unlink()
        path.rmdir()
    path.mkdir(parents=True)
    return path


def prepare_fresh_report(report, protected):
    report = Path(report)
    pending = report.with_name(report.name + ".pending")
    validate_mutable_location(report, protected, "report")
    validate_mutable_location(pending, protected, "pending report")
    report.parent.mkdir(parents=True, exist_ok=True)
    for candidate, label in ((report, "report"), (pending, "pending report")):
        if candidate.exists():
            details = candidate.lstat()
            if not stat.S_ISREG(details.st_mode) or details.st_nlink != 1:
                raise RuntimeError(f"{label.capitalize()} must be one regular unlinked file")
            candidate.unlink()
    return pending


def write_report(report, pending, value):
    try:
        with pending.open("x", encoding="utf-8") as stream:
            json.dump(value, stream, indent=2, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        pending.replace(report)
    except BaseException:
        pending.unlink(missing_ok=True)
        Path(report).unlink(missing_ok=True)
        raise


def parse_pgm(data):
    match = re.fullmatch(rb"P5\n([1-9][0-9]{0,3}) ([1-9][0-9]{0,3})\n255\n([\s\S]+)", data)
    if match is None:
        raise RuntimeError("Generated request raster is not canonical PGM")
    width, height = int(match[1]), int(match[2])
    pixels = match[3]
    if width != height or width > 2048 or len(pixels) != width * height:
        raise RuntimeError("Generated request raster dimensions are outside bounds")
    if set(pixels) - {0, 255}:
        raise RuntimeError("Generated request raster is not binary black and white")
    return width, height, pixels


def _png_chunk(kind, data):
    body = kind + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", binascii.crc32(body) & 0xFFFFFFFF)


def png_from_pgm(data):
    width, height, pixels = parse_pgm(data)
    rows = b"".join(b"\0" + pixels[y * width : (y + 1) * width] for y in range(height))
    png = b"\x89PNG\r\n\x1a\n"
    png += _png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
    png += _png_chunk(b"IDAT", zlib.compress(rows, 9))
    png += _png_chunk(b"IEND", b"")
    return png, width, height


def png_dimensions(data):
    if len(data) < 33 or not data.startswith(b"\x89PNG\r\n\x1a\n") or data[12:16] != b"IHDR":
        raise RuntimeError("Virtual-scene input is not PNG")
    width, height = struct.unpack(">II", data[16:24])
    if width != height or not 1 <= width <= 4096:
        raise RuntimeError("Virtual-scene PNG dimensions are outside bounds")
    return width, height


def atomic_bytes(path, data):
    pending = path.with_name(path.name + ".pending")
    pending.unlink(missing_ok=True)
    try:
        with pending.open("xb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        pending.replace(path)
    except BaseException:
        pending.unlink(missing_ok=True)
        raise


def prepare_request_pngs(generated, installed_frames, output):
    generated_identity, generated_bytes = file_identity(generated / "frames.json", 96 * 1024)
    generated_frames = json.loads(generated_bytes)
    source_identity_record, source_bytes = file_identity(
        ROOT / "fixtures/native-vault/request-frames.json", 96 * 1024
    )
    source_frames = json.loads(source_bytes)
    if generated_frames != source_frames or generated_frames != installed_frames:
        raise RuntimeError("Generated, source and installed request fragments differ")
    frames = generated_frames.get("frames")
    if not isinstance(frames, list) or not 2 <= len(frames) <= 128:
        raise RuntimeError("Request fragment count is outside bounds")
    if any(not isinstance(frame, str) or not 1 <= len(frame.encode()) <= 4096 for frame in frames):
        raise RuntimeError("Request fragment is outside bounds")
    prepare_output_directory(
        output,
        [generated / "frames.json", ROOT / "fixtures/native-vault/request-frames.json"],
        "request PNG output",
    )
    atomic_bytes(output / "frames.json", source_bytes)
    records = []
    for index, fragment in enumerate(frames):
        pgm_identity, pgm = file_identity(generated / f"frame-{index:03}.pgm", 8 * 1024 * 1024)
        png, width, height = png_from_pgm(pgm)
        path = output / f"frame-{index:03}.png"
        atomic_bytes(path, png)
        png_identity, verified_png = file_identity(path, 8 * 1024 * 1024)
        if verified_png != png or png_dimensions(verified_png) != (width, height):
            raise RuntimeError("Request PNG changed after conversion")
        records.append(
            {
                "path": str(path.relative_to(ROOT)),
                **png_identity,
                "width": width,
                "height": height,
                "sourceFragmentSha256": hashlib.sha256(fragment.encode()).hexdigest(),
                "sourceFragmentBytes": len(fragment.encode()),
                "sourcePgmSha256": pgm_identity["sha256"],
            }
        )
    run(["swift", ROOT / "scripts/decode-qr-raster.swift", output], stage="request PNG decoding", timeout=180)
    decoded_identity, decoded_bytes = file_identity(output / "decoded-frames.json", 96 * 1024)
    decoded = json.loads(decoded_bytes)
    if decoded != {"synthetic": True, "decoder": "macOS Vision QR software raster", "frames": frames}:
        raise RuntimeError("Request PNGs do not decode to the exact source fragments")
    return records, generated_identity, source_identity_record, decoded_identity


def prepare_wrong_png(generated, output):
    path = generated / "frame-000.png"
    identity, data = file_identity(path, 8 * 1024 * 1024)
    width, height = png_dimensions(data)
    decoded_identity, decoded_bytes = file_identity(generated / "receive-qr-decoded.json", 16 * 1024)
    decoded = json.loads(decoded_bytes)
    cases = decoded.get("cases")
    if (
        decoded.get("schema") != "vault.receive-qr-decoded.v1"
        or decoded.get("syntheticOnly") is not True
        or not isinstance(cases, list)
        or not cases
        or not isinstance(cases[0].get("address"), str)
    ):
        raise RuntimeError("Wrong-frame public QR manifest is invalid")
    expected_address = cases[0]["address"]
    prepare_output_directory(output, [path, generated / "receive-qr-decoded.json"], "wrong PNG decode output")
    atomic_bytes(output / "frames.json", json.dumps({"frames": [expected_address]}).encode())
    atomic_bytes(output / "frame-000.png", data)
    run(["swift", ROOT / "scripts/decode-qr-raster.swift", output], stage="wrong PNG decoding", timeout=180)
    verified_identity, verified_bytes = file_identity(output / "decoded-frames.json", 16 * 1024)
    if json.loads(verified_bytes) != {
        "synthetic": True,
        "decoder": "macOS Vision QR software raster",
        "frames": [expected_address],
    }:
        raise RuntimeError("Wrong-frame PNG does not decode to the exact public address")
    return path, {
        "path": str(path.relative_to(ROOT)),
        **identity,
        "width": width,
        "height": height,
        "sourceKind": "publicPlainAddress",
        "sourceValueSha256": hashlib.sha256(cases[0]["address"].encode()).hexdigest(),
        "manifestSha256": decoded_identity["sha256"],
        "visionDecodedSha256": verified_identity["sha256"],
    }


class InstrumentationDriver:
    def __init__(self, command):
        self.process = subprocess.Popen(
            [str(item) for item in command],
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            bufsize=0,
        )
        if self.process.stdout is None:
            raise RuntimeError("Instrumentation output pipe is unavailable")
        os.set_blocking(self.process.stdout.fileno(), False)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.process.stdout, selectors.EVENT_READ)
        self.output = bytearray()
        self.pending_line = bytearray()
        self.stages = []

    def _record(self, data):
        if len(self.output) + len(data) > 256 * 1024:
            raise RuntimeError("Instrumentation output exceeded its bound")
        self.output.extend(data)
        self.pending_line.extend(data)
        while b"\n" in self.pending_line:
            line, _, remainder = self.pending_line.partition(b"\n")
            self.pending_line = bytearray(remainder)
            text = line.decode("utf-8", errors="replace")
            match = re.fullmatch(r"INSTRUMENTATION_STATUS: cameraStage=([a-z_]+)\r?", text)
            if match:
                self.stages.append(match.group(1))

    def _drain(self):
        received = False
        while True:
            try:
                data = os.read(self.process.stdout.fileno(), 64 * 1024)
            except BlockingIOError:
                break
            if not data:
                break
            received = True
            self._record(data)
        return received

    def _read(self, timeout):
        events = self.selector.select(timeout)
        if not events:
            return None
        return self._drain()

    def wait_stage(self, expected, timeout):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self._read(min(0.25, deadline - time.monotonic()))
            if expected in self.stages:
                return
            if self.process.poll() is not None:
                break
        raise RuntimeError(f"Instrumentation did not reach bounded stage {expected}")

    def assert_no_stage(self, forbidden, duration):
        deadline = time.monotonic() + duration
        while time.monotonic() < deadline:
            self._read(min(0.2, deadline - time.monotonic()))
            if forbidden in self.stages:
                raise RuntimeError("Review completed before the final unique request fragment")
            if self.process.poll() is not None:
                raise RuntimeError("Instrumentation ended during the negative camera phase")

    def finish(self, timeout):
        deadline = time.monotonic() + timeout
        while self.process.poll() is None and time.monotonic() < deadline:
            self._read(min(0.25, deadline - time.monotonic()))
        if self.process.poll() is None:
            self.process.kill()
            raise RuntimeError("Instrumentation exceeded its bounded completion time")
        self._drain()
        self.selector.close()
        self.process.stdout.close()
        return self.output.decode("utf-8", errors="replace")

    def abort(self):
        self.selector.close()
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait(timeout=5)
        self._drain()
        self.process.stdout.close()
        return self.output.decode("utf-8", errors="replace")


def present_image(target, path, expected):
    identity, _ = file_identity(path, 8 * 1024 * 1024)
    if identity != {"sha256": expected["sha256"], "bytes": expected["bytes"]}:
        raise RuntimeError("Virtual-scene PNG changed before presentation")
    run(
        [*target, "emu", "virtualscene-image", "wall", str(Path(path).resolve())],
        stage="virtual-scene wall update",
        timeout=15,
    )
    time.sleep(0.9)
    if file_identity(path, 8 * 1024 * 1024)[0] != identity:
        raise RuntimeError("Virtual-scene PNG changed during presentation")


def prime_incomplete_wall(target, paths, records):
    if len(paths) != len(records) or len(records) < 2 or records[0]["sha256"] == records[-1]["sha256"]:
        raise RuntimeError("Camera request does not have a distinct incomplete prefix")
    present_image(target, paths[0], records[0])
    return records[0]["sha256"]


def verify_virtual_scene_console(target):
    output = run(
        [*target, "emu", "help", "virtualscene-image"],
        stage="virtual-scene console inspection",
        timeout=15,
    )
    usage = "Usage: virtualscene-image <wall|table> [path-to-image]"
    if usage not in output or not re.search(r"^OK\s*$", output, re.MULTILINE):
        raise RuntimeError("Installed emulator does not expose the required virtual-scene console command")
    return hashlib.sha256(output.encode()).hexdigest()


def position_virtual_scene(target, sdk, protected):
    posters = Path(sdk) / "emulator/resources/Toren1BD.posters"
    posters_identity, _ = file_identity(posters, 8 * 1024)
    if posters_identity["sha256"] != SCENE_POSTERS_SHA256:
        raise RuntimeError("Installed virtual-scene geometry differs from the verified test pose")
    help_text = run([*target, "emu", "help", "automation", "play"], stage="pose console inspection", timeout=15)
    if "play <filename>" not in help_text or not re.search(r"^OK\s*$", help_text, re.MULTILINE):
        raise RuntimeError("Installed emulator does not expose the verified pose playback command")
    activity = run([*target, "shell", "dumpsys", "activity"], stage="instrumentation ownership inspection", timeout=30)
    if "instrument" in activity.lower():
        raise RuntimeError("Existing instrumentation must finish before camera positioning")
    macro = prepare_mutable_file(OUTPUT / "wall-camera-pose.macro", protected, "camera pose")
    with macro.open("xb") as stream:
        stream.write(SCENE_POSE)
    identity, _ = file_identity(macro, 1024)
    answer = run([*target, "emu", "automation", "play", str(macro.resolve())], stage="fixed camera positioning", timeout=15)
    if not re.search(r"^OK\s*$", answer, re.MULTILINE):
        raise RuntimeError("Virtual-scene pose playback was not acknowledged")
    # The initial pose is immediate; the delay-only event reaches EOF naturally
    # when camera updates advance the emulator's automation time.
    time.sleep(0.5)
    if file_identity(macro, 1024)[0] != identity:
        raise RuntimeError("Camera pose changed during playback")
    return {
        "kind": "source-derived fixed synthetic scene pose",
        "path": str(macro.relative_to(ROOT)),
        **identity,
        "installedPosters": posters_identity,
        "playHelpSha256": hashlib.sha256(help_text.encode()).hexdigest(),
        "positionMeters": [-2.407, 1.4, 2.5447187078897957],
        "rotationXyzDegrees": [21.29143125222473, -151.72225735006722, 0.0],
        "settleSeconds": 0.5,
    }


def gradle_build_command():
    return [
        "./gradlew",
        "--offline",
        "--dependency-verification",
        "strict",
        "-PvaultNativeE2e=true",
        "assembleE2e",
        "assembleE2eAndroidTest",
    ]


def run_gradle_build(log_path):
    with Path(log_path).open("x", encoding="utf-8") as stream:
        completed = subprocess.run(
            gradle_build_command(),
            cwd=ROOT / "app/android",
            stdout=stream,
            stderr=subprocess.STDOUT,
            timeout=600,
        )
    if completed.returncode:
        raise RuntimeError("Excluded camera APK build failed")


def _exact_int(value, minimum=0):
    return type(value) is int and value >= minimum


def _validate_camera_x_runtime(value, request_frame_count):
    required = {
        "schema", "provenance", "syntheticCameraEvidence", "available",
        "productionViewClass", "viewCount", "sourcePurpose", "sourceHandle",
        "sourceToken", "sourceViewId", "sourceGeneration", "selectedHandle",
        "selectedPurpose", "selectedToken", "selectedViewId", "selectedGeneration",
        "samePhysicalCapture", "consumerEpoch", "cameraXEvents", "captureDebts",
        "selectedMailboxStatus", "selectedMailboxRevision", "selectedMailboxPhase",
        "selectedMailboxConsumed", "selectedMailboxRetired", "admissionActive",
        "unboundObserved", "cameraClosedObserved", "channelRetired", "captureUseClosed",
        "appWorkDrained", "closedAndDrained", "presentationReleased", "providerBound",
        "previewBound", "analysisBound", "hostChildCount", "streamState",
    }
    if not isinstance(value, dict) or set(value) != required:
        raise RuntimeError("Production CameraX evidence shape is not exact")
    if (
        value["schema"] != "vizor.sm25.production-camera-x-transfer.v1"
        or value["provenance"] != "production-camera-x"
        or value["syntheticCameraEvidence"] is not False
        or value["available"] is not True
        or value["productionViewClass"] != "com.keplr.vizor.vault.QrCameraView"
        or value["viewCount"] != 1
        or type(value["viewCount"]) is not int
        or value["sourcePurpose"] != "UNIFIED"
        or value["selectedPurpose"] != "SHARED_SPEND"
        or not isinstance(value["sourceHandle"], str)
        or not re.fullmatch(r"[0-9a-f]{64}", value["sourceHandle"])
        or not isinstance(value["selectedHandle"], str)
        or not re.fullmatch(r"[0-9a-f]{64}", value["selectedHandle"])
        or value["selectedHandle"] == value["sourceHandle"]
        or not _exact_int(value["sourceToken"], 1)
        or not _exact_int(value["sourceViewId"])
        or not _exact_int(value["sourceGeneration"])
        or value["selectedToken"] != value["sourceToken"]
        or type(value["selectedToken"]) is not int
        or value["selectedViewId"] != value["sourceViewId"]
        or type(value["selectedViewId"]) is not int
        or value["selectedGeneration"] != value["sourceGeneration"]
        or type(value["selectedGeneration"]) is not int
        or value["samePhysicalCapture"] is not True
        or value["consumerEpoch"] != 2
        or type(value["consumerEpoch"]) is not int
    ):
        raise RuntimeError("Production CameraX evidence did not preserve one physical capture")

    events = value["cameraXEvents"]
    if not isinstance(events, list) or len(events) != 9:
        raise RuntimeError("Production CameraX lifecycle evidence is incomplete")
    expected_names = {
        "cameraXOpen", "cameraXPreviewStreaming", "cameraXClosing",
        "captureRecordUnbound", "cameraXClosed", "captureRecordCameraClosed",
        "captureRecordAppWorkDrained", "presentationHostReleased",
        "captureRecordPresentationReleased",
    }
    if any(not isinstance(event, dict) or set(event) != {"ordinal", "name", "detail"}
           for event in events):
        raise RuntimeError("Production CameraX lifecycle event shape changed")
    if [event["ordinal"] for event in events] != list(range(1, 10)) or any(
        type(event["ordinal"]) is not int for event in events
    ):
        raise RuntimeError("Production CameraX lifecycle ordinals are not contiguous")
    by_name = {event["name"]: event for event in events
               if isinstance(event["name"], str)}
    if set(by_name) != expected_names or len(by_name) != len(events):
        raise RuntimeError("Production CameraX lifecycle events changed")
    expected_details = {
        "cameraXOpen": "OPEN",
        "cameraXPreviewStreaming": "STREAMING",
        "cameraXClosing": "CLOSING",
        "cameraXClosed": "CLOSED",
    }
    if any(event["detail"] != expected_details.get(name)
           for name, event in by_name.items()):
        raise RuntimeError("Production CameraX lifecycle details changed")
    ordinal = {name: event["ordinal"] for name, event in by_name.items()}
    if not (
        ordinal["cameraXOpen"] < ordinal["cameraXClosing"]
        and ordinal["cameraXPreviewStreaming"] < ordinal["cameraXClosing"]
        and ordinal["cameraXClosing"] < ordinal["captureRecordUnbound"]
        < ordinal["cameraXClosed"] < ordinal["captureRecordCameraClosed"]
        < ordinal["captureRecordAppWorkDrained"] < ordinal["presentationHostReleased"]
        < ordinal["captureRecordPresentationReleased"]
    ):
        raise RuntimeError("Production CameraX lifecycle order changed")

    debts = value["captureDebts"]
    debt_names = {"STARTUP", "WORKER", "NATIVE", "MAIN", "IMAGE"}
    if (not isinstance(debts, dict) or set(debts) != debt_names
            or any(type(debts[name]) is not int or debts[name] != 0 for name in debt_names)):
        raise RuntimeError("Production CameraX callback debt was not drained")
    if (
        value["selectedMailboxStatus"] != "retired"
        or value["selectedMailboxRevision"] != request_frame_count
        or type(value["selectedMailboxRevision"]) is not int
        or value["selectedMailboxPhase"] != "scanReady"
        or value["selectedMailboxConsumed"] is not True
        or value["selectedMailboxRetired"] is not True
    ):
        raise RuntimeError("Production CameraX selected mailbox was not consumed and retired")
    true_fields = {
        "unboundObserved", "cameraClosedObserved", "channelRetired", "captureUseClosed",
        "appWorkDrained", "closedAndDrained", "presentationReleased",
    }
    false_fields = {"admissionActive", "providerBound", "previewBound", "analysisBound"}
    if (any(value[name] is not True for name in true_fields)
            or any(value[name] is not False for name in false_fields)
            or value["hostChildCount"] != 0 or type(value["hostChildCount"]) is not int
            or value["streamState"] != "IDLE"):
        raise RuntimeError("Production CameraX capture resources were not fully released")


def parse_camera_result(raw):
    if len(raw.encode()) > 256 * 1024:
        raise RuntimeError("Instrumentation report exceeds its bound")
    if len(re.findall(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE)) != 1:
        failure = re.search(r"Native recovery component failed:[^\r\n]{1,512}", raw)
        raise RuntimeError(failure.group(0) if failure else "Camera instrumentation failed")
    matches = re.findall(r"^INSTRUMENTATION_RESULT: cameraPathReport=([^\r\n]{1,8192})$", raw, re.MULTILINE)
    if len(matches) != 1:
        raise RuntimeError("Missing or ambiguous bounded camera result")
    value = json.loads(matches[0])
    required = {
        "schema",
        "syntheticOnly",
        "productionFactorySelected",
        "productionViewCount",
        "injectedRequestCaptures",
        "cameraXRuntime",
        "addressCameraXCoverage",
        "requestDigest",
        "reviewHash",
        "effectHash",
        "reviewFixtureSha256",
        "frozenAfterLateFrames",
        "discardedToLockedHome",
        "reviewOwnerAbsent",
        "nativeIdle",
    }
    if not isinstance(value, dict) or set(value) != required or value["schema"] != "vault.android-camera-path.v2":
        raise RuntimeError("Camera result schema is not exact")
    if (
        value["syntheticOnly"] != [
            "vault custody", "authentication", "presented QR fixture pixels",
        ]
        or any(value[key] is not True for key in (
            "productionFactorySelected", "frozenAfterLateFrames", "discardedToLockedHome",
            "reviewOwnerAbsent", "nativeIdle",
        ))
        or value["productionViewCount"] != 1
        or type(value["productionViewCount"]) is not int
        or value["injectedRequestCaptures"] != 0
        or type(value["injectedRequestCaptures"]) is not int
        or value["addressCameraXCoverage"] is not False
    ):
        raise RuntimeError("Camera result did not preserve the production-only path")
    manifest = json.loads((ROOT / "fixtures/native-vault/manifest.json").read_text())
    request_frames = json.loads((ROOT / "fixtures/native-vault/request-frames.json").read_text())
    frames = request_frames.get("frames") if isinstance(request_frames, dict) else None
    if not isinstance(frames, list) or not 1 <= len(frames) <= 128:
        raise RuntimeError("Camera request fixture frame count is invalid")
    _validate_camera_x_runtime(value["cameraXRuntime"], len(frames))
    if value["cameraXRuntime"]["viewCount"] != value["productionViewCount"]:
        raise RuntimeError("CameraX runtime view count differs from the path report")
    review_hash = hashlib.sha256((ROOT / "fixtures/native-vault/review.json").read_bytes()).hexdigest()
    expected = {
        "requestDigest": manifest["request_digest"],
        "reviewHash": manifest["review_hash"],
        "effectHash": manifest["effect_hash"],
        "reviewFixtureSha256": review_hash,
    }
    if any(value[key] != expected[key] for key in expected):
        raise RuntimeError("Camera review binding differs from the exact original fixture")
    return value


def parse_camera_diagnostic(raw, required):
    matches = re.findall(r"^INSTRUMENTATION_STATUS: cameraDiagnostic=([^\r\n]{1,2048})$", raw, re.MULTILINE)
    if not matches:
        if required:
            raise RuntimeError("Missing bounded camera diagnostic")
        return None, None
    if len(matches) != 1:
        raise RuntimeError("Ambiguous camera diagnostic")
    value = json.loads(matches[0])
    base_keys = {
        "schema",
        "previewAvailable",
        "decodedFragmentObserved",
        "decodedFixtureIndex",
        "fixtureFragmentCount",
        "cameraClosed",
        "cameraAnalyzing",
        "runtime",
    }
    preview_keys = {"previewWidth", "previewHeight", "previewPngSha256"}
    expected_keys = set(base_keys)
    if value.get("previewAvailable") is True:
        expected_keys |= preview_keys
    if (
        set(value) != expected_keys
        or value.get("schema") != "vault.android-camera-diagnostic.v2"
        or type(value.get("previewAvailable")) is not bool
        or type(value.get("decodedFragmentObserved")) is not bool
        or type(value.get("cameraClosed")) is not bool
        or type(value.get("cameraAnalyzing")) is not bool
    ):
        raise RuntimeError("Camera diagnostic schema is not exact")
    runtime = value["runtime"]
    boolean_keys = {
        "startRequested", "admissionActive", "providerBound", "previewBound",
        "analysisBound", "viewAttached", "viewShown",
    }
    enum_values = {
        "cameraState": {"ABSENT", "PENDING_OPEN", "OPENING", "OPEN", "CLOSING", "CLOSED"},
        "streamState": {"ABSENT", "IDLE", "STREAMING"},
        "lifecycleState": {"DESTROYED", "INITIALIZED", "CREATED", "STARTED", "RESUMED"},
        "childType": {"ABSENT", "SurfaceView", "TextureView"},
    }
    integer_keys = {"viewWidth", "viewHeight", "viewVisibility", "windowVisibility"}
    if (
        not isinstance(runtime, dict)
        or set(runtime) != boolean_keys | set(enum_values) | integer_keys
        or any(type(runtime[key]) is not bool for key in boolean_keys)
        or any(type(runtime[key]) is not str or runtime[key] not in allowed for key, allowed in enum_values.items())
        or any(type(runtime[key]) is not int for key in integer_keys)
        or any(not 0 <= runtime[key] <= 16384 for key in ("viewWidth", "viewHeight"))
        or any(runtime[key] not in (0, 4, 8) for key in ("viewVisibility", "windowVisibility"))
    ):
        raise RuntimeError("Camera runtime diagnostic is invalid")
    fragment_count, fixture_index = value["fixtureFragmentCount"], value["decodedFixtureIndex"]
    if (
        type(fragment_count) is not int
        or not 2 <= fragment_count <= 128
        or type(fixture_index) is not int
        or fixture_index not in range(-2, fragment_count)
        or value["decodedFragmentObserved"] != (fixture_index != -1)
    ):
        raise RuntimeError("Camera decoded-fragment diagnostic is invalid")

    part_matches = re.findall(
        r"^INSTRUMENTATION_STATUS: cameraPreviewPngPart=([0-9]+)/([0-9]+):([A-Za-z0-9+/=]{1,24576})$",
        raw,
        re.MULTILINE,
    )
    if not value["previewAvailable"]:
        if part_matches:
            raise RuntimeError("Camera diagnostic included pixels without a preview")
        return value, None
    width, height = value["previewWidth"], value["previewHeight"]
    if (
        type(width) is not int
        or type(height) is not int
        or not 1 <= width <= 128
        or not 1 <= height <= 128
        or re.fullmatch(r"[0-9a-f]{64}", value["previewPngSha256"]) is None
    ):
        raise RuntimeError("Camera preview diagnostic dimensions are invalid")
    if not part_matches:
        raise RuntimeError("Camera preview diagnostic PNG is missing")
    totals = {int(total) for _, total, _ in part_matches}
    total = totals.pop() if len(totals) == 1 else -1
    indexed = {int(index): payload for index, _, payload in part_matches}
    if total not in range(1, 6) or len(indexed) != total or set(indexed) != set(range(total)):
        raise RuntimeError("Camera preview diagnostic PNG parts are invalid")
    try:
        png = base64.b64decode("".join(indexed[index] for index in range(total)), validate=True)
    except binascii.Error as error:
        raise RuntimeError("Camera preview diagnostic PNG is not valid base64") from error
    if not 1 <= len(png) <= 80 * 1024 or hashlib.sha256(png).hexdigest() != value["previewPngSha256"]:
        raise RuntimeError("Camera preview diagnostic PNG identity is invalid")
    if len(png) < 33 or not png.startswith(b"\x89PNG\r\n\x1a\n") or png[12:16] != b"IHDR":
        raise RuntimeError("Camera preview diagnostic is not PNG")
    if struct.unpack(">II", png[16:24]) != (width, height):
        raise RuntimeError("Camera preview diagnostic PNG dimensions differ")
    return value, png


def preserve_driver_failure(driver, raw_path, preview_path):
    raw = driver.abort()
    atomic_bytes(raw_path, raw.encode())
    diagnostic, png = parse_camera_diagnostic(raw, required=False)
    if png is not None:
        atomic_bytes(preview_path, png)
    return diagnostic


def inspect_installed(target, package, apk, evidence, aapt):
    expected_hash = file_identity(apk, 512 * 1024 * 1024)[0]["sha256"]
    badging = run([aapt, "dump", "badging", apk], stage="APK package inspection")
    if not re.search(rf"^package: name='{re.escape(package)}'", badging, re.MULTILINE):
        raise RuntimeError("Camera APK is outside the isolated package")
    run([*target, "install", "-r", apk], stage="APK installation", timeout=180)
    paths = run([*target, "shell", "pm", "path", package], stage="installed path inspection").splitlines()
    if len(paths) != 1 or re.fullmatch(r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]) is None:
        raise RuntimeError("Installed camera package has no single bounded base APK")
    remote = paths[0].removeprefix("package:")
    if evidence.is_symlink():
        raise RuntimeError("Installed APK evidence path must not be a symbolic link")
    if evidence.exists():
        details = evidence.lstat()
        if not stat.S_ISREG(details.st_mode) or details.st_nlink != 1:
            raise RuntimeError("Installed APK evidence path is not one regular file")
        evidence.unlink()
    run([*target, "pull", remote, evidence], stage="installed APK evidence copy", timeout=180)
    if file_identity(evidence, 512 * 1024 * 1024)[0]["sha256"] != expected_hash:
        raise RuntimeError("Installed camera APK differs from the selected build artifact")
    return {"package": package, "remotePath": remote, "path": str(evidence.relative_to(ROOT)), "sha256": expected_hash}


def main():
    apks = [
        ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
        ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk",
    ]
    protected = [*apks, ROOT / "fixtures/native-vault/request-frames.json"]
    pending = prepare_fresh_report(REPORT, protected)
    try:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("--serial", required=True, help="task-owned emulator-NNNN serial")
        parser.add_argument("--avd", required=True, help="expected task-owned AVD name")
        parser.add_argument("--camera-mode", required=True, choices=("virtualscene",))
        args = parser.parse_args()
        if re.fullmatch(r"emulator-[0-9]+", args.serial) is None:
            raise RuntimeError("Camera lane refuses physical or implicit devices")
        source = source_identity()
        head = run(["git", "rev-parse", "HEAD"], stage="HEAD selection").strip()
        inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
        sdk, _, aapt, _ = inspection["find_build_tools"]()
        adb = sdk / "platform-tools/adb"
        target = [adb, "-s", args.serial]
        avd_name = run([*target, "emu", "avd", "name"], stage="owned AVD inspection").splitlines()
        if not avd_name or avd_name[0].strip() != args.avd:
            raise RuntimeError("Emulator AVD does not match the explicit owner")
        if run([*target, "shell", "getprop", "ro.kernel.qemu"], stage="emulator identity").strip() != "1":
            raise RuntimeError("Camera lane target is not an emulator")
        virtual_scene_help_sha256 = verify_virtual_scene_console(target)
        if run([*target, "shell", "settings", "get", "global", "airplane_mode_on"], stage="airplane-mode inspection").strip() != "1":
            raise RuntimeError("Owned camera emulator must already be in airplane mode")
        scene_pose = position_virtual_scene(target, sdk, protected)
        build_log = prepare_mutable_file(OUTPUT / "build.log", protected, "build log")
        run_gradle_build(build_log)
        build_log_identity = file_identity(build_log, 8 * 1024 * 1024)[0]
        verify_sources(source, head)
        for apk in apks:
            file_identity(apk, 512 * 1024 * 1024)
        installed = [
            inspect_installed(target, PACKAGE, apks[0], OUTPUT / "installed-app.apk", aapt),
            inspect_installed(target, TEST_PACKAGE, apks[1], OUTPUT / "installed-test.apk", aapt),
        ]
        with zipfile.ZipFile(OUTPUT / "installed-app.apk") as archive:
            entry = archive.getinfo("assets/native-vault/request-frames.json")
            if not 1 <= entry.file_size <= 96 * 1024:
                raise RuntimeError("Installed request fragments exceed their bound")
            installed_frames = json.loads(archive.read(entry))
        generated = ROOT / "app/build/app/generated/e2eRequestQr"
        request_records, generated_manifest, source_manifest, decoded_manifest = prepare_request_pngs(
            generated, installed_frames, OUTPUT / "request-png"
        )
        wrong_path, wrong_record = prepare_wrong_png(generated, OUTPUT / "wrong-png-decode")
        run([*target, "shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"], stage="camera permission grant")

        request_paths = [ROOT / item["path"] for item in request_records]
        initial_wall_sha256 = prime_incomplete_wall(target, request_paths, request_records)
        instrumentation_output = prepare_mutable_file(
            OUTPUT / "instrumentation.txt", protected, "instrumentation output"
        )
        failure_output = prepare_mutable_file(
            OUTPUT / "instrumentation-failure.txt", protected, "failed instrumentation output"
        )
        diagnostic_preview = prepare_mutable_file(
            OUTPUT / "camera-preview.png", protected, "camera preview diagnostic"
        )

        command = [
            *target,
            "shell",
            "am",
            "instrument",
            "-r",
            "-w",
            "-e",
            "lane",
            "camera",
            TEST_PACKAGE + "/com.keplr.vizor.vault.RecoveryInstrumentation",
        ]
        driver = InstrumentationDriver(command)
        driver.wait_stage("awaiting_prefix", 90)
        prefix = list(range(len(request_paths) - 1))
        sequence = [*prefix, *reversed(prefix)]
        for index in sequence:
            present_image(target, request_paths[index], request_records[index])
        driver.assert_no_stage("native_review_observed", 1.5)
        negative_before_final = True
        present_image(target, request_paths[-1], request_records[-1])
        driver.wait_stage("native_review_observed", 20)
        driver.wait_stage("review_ready", 45)
        present_image(target, wrong_path, wrong_record)
        present_image(target, request_paths[0], request_records[0])
        driver.wait_stage("discarded", 20)
        raw = driver.finish(30)
        driver = None
        atomic_bytes(instrumentation_output, raw.encode())
        camera_diagnostic, preview_png = parse_camera_diagnostic(raw, required=True)
        preview_identity = None
        if preview_png is not None:
            atomic_bytes(diagnostic_preview, preview_png)
            preview_identity = {
                "path": str(diagnostic_preview.relative_to(ROOT)),
                **file_identity(diagnostic_preview, 80 * 1024)[0],
            }
        camera_result = parse_camera_result(raw)

        for item, apk in zip(installed, apks):
            paths = run([*target, "shell", "pm", "path", item["package"]], stage="installed APK recheck").splitlines()
            digest = run([*target, "shell", "sha256sum", item["remotePath"]], stage="installed APK hash recheck").split()
            if paths != ["package:" + item["remotePath"]] or not digest or digest[0] != item["sha256"]:
                raise RuntimeError("Installed APK identity changed during camera execution")
            if file_identity(apk, 512 * 1024 * 1024)[0]["sha256"] != item["sha256"]:
                raise RuntimeError("Selected APK identity changed during camera execution")
            if file_identity(ROOT / item["path"], 512 * 1024 * 1024)[0]["sha256"] != item["sha256"]:
                raise RuntimeError("Copied installed APK evidence changed during camera execution")
        if file_identity(ROOT / scene_pose["path"], 1024)[0] != {
            "sha256": scene_pose["sha256"], "bytes": scene_pose["bytes"]
        }:
            raise RuntimeError("Camera pose evidence changed during execution")
        verify_sources(source, head)
        report = {
            "schema": "vault.android-camera-path-evidence.v1",
            "status": "pass",
            "head": head,
            "sourceHashes": source,
            "buildInvocation": {
                "command": gradle_build_command(),
                "completed": True,
                "log": {"path": str(build_log.relative_to(ROOT)), **build_log_identity},
                "taskStateEvidence": "Gradle task execution, cache and up-to-date states remain in the build log",
            },
            "emulator": {
                "serial": args.serial,
                "avd": args.avd,
                "backCameraMode": args.camera_mode,
                "sdk": run([*target, "shell", "getprop", "ro.build.version.sdk"], stage="SDK inspection").strip(),
                "airplaneMode": True,
                "wallConsoleCommand": "adb -s <owned-emulator> emu virtualscene-image wall <absolute-public-png>",
                "virtualSceneConsoleHelpSha256": virtual_scene_help_sha256,
                "initialWallPngSha256": initial_wall_sha256,
                "scenePose": scene_pose,
            },
            "apks": installed,
            "requestPngs": request_records,
            "wrongLatePng": wrong_record,
            "manifests": {
                "generated": generated_manifest,
                "source": source_manifest,
                "visionDecoded": decoded_manifest,
            },
            "cameraResult": camera_result,
            "cameraDiagnostic": camera_diagnostic,
            "cameraPreview": preview_identity,
            "negativeBeforeFinalUniqueFragment": negative_before_final,
            "verified": [
                "production CameraX ImageProxy YUV ZXing platform-view factory selected",
                "no injected request capture or test-dispatched request frame",
                "generated public request PNGs decode to exact installed and source fragments",
                "wall starts from a known public incomplete-prefix PNG before instrumentation",
                "no native or Flutter review before the final unique original fragment",
                "exact original visible review and request/review/effect hashes after the full cycle",
                "late unrelated and original QR pixels do not alter the frozen review",
                "discard plus rendered hidden acknowledgement returns locked Home with native review idle",
                "selected, installed and post-run APK identities remain equal",
            ],
            "notEstablished": [
                "physical camera or screen-to-camera usability",
                "real Keystore or OS authentication",
                "production signing identity or official distribution provenance",
                "physical custody, device support or offline distribution",
                "runtime network isolation or device air gap",
            ],
        }
        write_report(REPORT, pending, report)
        print("Android virtual-scene CameraX request review passed; synthetic emulator evidence only.")
        print(f"Evidence: {REPORT}")
    except BaseException:
        if "driver" in locals() and driver is not None:
            try:
                preserve_driver_failure(driver, failure_output, diagnostic_preview)
            except (OSError, RuntimeError, ValueError):
                pass
        pending.unlink(missing_ok=True)
        REPORT.unlink(missing_ok=True)
        raise


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(f"Android camera-path verification failed: {error}", file=sys.stderr)
        sys.exit(1)
