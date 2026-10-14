#!/usr/bin/env python3
"""Focused host contract tests for the independent-batch two-app runner."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import tempfile
import time
import os
import sys
import unittest
from unittest import mock


SCRIPT = Path(__file__).with_name("two-app-independent-batch-e2e.py")
SPEC = importlib.util.spec_from_file_location("two_app_independent_batch_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)
MULTIPLE_SCRIPT = Path(__file__).with_name("two-app-multiple-recipient-e2e.py")
MULTIPLE_SPEC = importlib.util.spec_from_file_location(
    "two_app_multiple_recipient_e2e", MULTIPLE_SCRIPT
)
assert MULTIPLE_SPEC is not None and MULTIPLE_SPEC.loader is not None
MULTIPLE_MODULE = importlib.util.module_from_spec(MULTIPLE_SPEC)
MULTIPLE_SPEC.loader.exec_module(MULTIPLE_MODULE)
ACQUISITION_MODULES = (MODULE, MULTIPLE_MODULE)


class IndependentBatchContractTest(unittest.TestCase):
    namespace = "0123456789abcdef"
    response_hash = "ab" * 32
    frames = [
        "ur:bytes/1-3/lpadamcs",
        "ur:bytes/2-3/oeadgdst",
        "ur:bytes/3-3/axhdclao",
    ]
    screenshot_hashes = ["11" * 32, "22" * 32, "33" * 32]

    def response(self):
        return {
            "schema": "vizor.offline-independent-batch-response.v1",
            "syntheticOnly": True,
            "namespace": "vizor.offline-independent-batch",
            "profile": MODULE.PROFILE,
            "source": "actual-signer-app-pixels",
            "responseSha256": self.response_hash,
            "screenshotSha256s": self.screenshot_hashes,
            "frames": self.frames,
        }

    def checkpoint(self, db_path: Path):
        return {
            "schema": "vizor.offline-independent-batch-checkpoint-ready.v1",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "profile": MODULE.PROFILE,
            "operationUuid": "00000000-0000-4000-8000-000000000001",
            "dbPath": str(db_path),
            "batchId": "01" * 32,
            "batchDigest": "02" * 32,
            "reviewHash": "03" * 32,
            "items": [
                {
                    "index": index,
                    "operationUuid": f"00000000-0000-4000-8000-{index + 2:012d}",
                    "requestId": f"{10 + index:02x}" * 32,
                    "requestDigest": f"{20 + index:02x}" * 32,
                    "itemReviewHash": f"{30 + index:02x}" * 32,
                    "effectHash": f"{40 + index:02x}" * 32,
                }
                for index in range(3)
            ],
        }

    def test_response_requires_exact_ordered_three_frame_pixel_evidence(self):
        self.assertEqual(
            MODULE.validate_response_handoff(self.response(), self.response_hash),
            (self.frames, self.screenshot_hashes),
        )
        changes = []
        reordered = self.response()
        reordered["frames"] = [self.frames[1], self.frames[0], self.frames[2]]
        changes.append(reordered)
        duplicate_hash = self.response()
        duplicate_hash["screenshotSha256s"] = [self.screenshot_hashes[0]] * 3
        changes.append(duplicate_hash)
        extra = self.response()
        extra["decodedBytes"] = 100
        changes.append(extra)
        for value in changes:
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                MODULE.validate_response_handoff(value, self.response_hash)

    def test_checkpoint_requires_parent_and_three_distinct_bound_children(self):
        with tempfile.TemporaryDirectory() as directory:
            db_path = Path(directory) / "wallet.db"
            value = self.checkpoint(db_path)
            self.assertEqual(
                MODULE.validate_checkpoint_ready(value, self.namespace, db_path),
                value["items"],
            )
            for mutate in ("missing", "reordered", "duplicate"):
                changed = self.checkpoint(db_path)
                if mutate == "missing":
                    changed["items"].pop()
                elif mutate == "reordered":
                    changed["items"][0], changed["items"][1] = changed["items"][1], changed["items"][0]
                else:
                    changed["items"][1]["operationUuid"] = changed["items"][0]["operationUuid"]
                with self.subTest(mutate=mutate), self.assertRaises(RuntimeError):
                    MODULE.validate_checkpoint_ready(changed, self.namespace, db_path)

    def test_pczt_batch_round_trip_rejects_partial_child_container(self):
        values = [b"first", b"second", b"third"]
        encoded = MODULE.encode_pczt_batch(values)
        self.assertTrue(encoded.startswith(b"VLB1\x03\x00\x00\x00"))
        child = b"VLB1\x01\x00\x00\x00" + (5).to_bytes(4, "little") + b"first"
        self.assertEqual(MODULE.decode_single_pczt_batch(child), b"first")
        with self.assertRaises(RuntimeError):
            MODULE.encode_pczt_batch(values[:2])
        with self.assertRaises(RuntimeError):
            MODULE.decode_single_pczt_batch(child[:-1])

    def test_fixture_memo_requires_actual_zero_padding(self):
        prefix = "Transaction 1".encode()
        self.assertTrue(
            MODULE.fixture_memo_matches((prefix + b"\x00" * 20).hex(), "Transaction 1")
        )
        self.assertFalse(
            MODULE.fixture_memo_matches((prefix + b"\xf6" * 20).hex(), "Transaction 1")
        )
        self.assertFalse(
            MODULE.fixture_memo_matches((prefix + b"\x00" * 19 + b"x").hex(), "Transaction 1")
        )

    def request_pixel_fixture(self, root: Path, module=MODULE):
        exchange = root / "exchange"
        output = root / "output"
        exchange.mkdir()
        output.mkdir()
        frames = self.frames
        entries = []
        for index, frame in enumerate(frames, 1):
            filename = f"request-frame-{index:03}.png"
            png = (
                b"\x89PNG\r\n\x1a\n"
                + (13).to_bytes(4, "big")
                + b"IHDR"
                + (780).to_bytes(4, "big")
                + (1688).to_bytes(4, "big")
                + bytes([8, 2, 0, 0, 0])
                + bytes([index]) * 4
            )
            (exchange / filename).write_bytes(png)
            entries.append(
                {
                    "index": index,
                    "frame": frame,
                    "file": filename,
                    "sha256": module.hashlib.sha256(png).hexdigest(),
                    "bytes": len(png),
                }
            )
        manifest = {
            "schema": "vizor.offline-request-pixel-cycle.v1",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "profile": module.PROFILE,
            "source": "actual-companion-rendered-repaint-boundary",
            "pixelRatio": 2.0,
            "logicalWidth": 390.0,
            "logicalHeight": 844.0,
            "frameCount": len(frames),
            "frames": entries,
        }
        (exchange / "request-pixel-cycle.json").write_text(
            module.json.dumps(manifest)
        )
        active = object.__new__(module.Run)
        active.namespace = self.namespace
        active.output = output
        active.require_running = lambda children, expected: None
        return active, exchange, output, frames, manifest

    def test_request_pixel_started_gate_and_deadline_are_exact(self):
        for module in ACQUISITION_MODULES:
            valid = {
                "schema": "vizor.offline-request-pixel-started.v1",
                "syntheticOnly": True,
                "namespace": self.namespace,
                "profile": module.PROFILE,
            }
            with self.subTest(profile=module.PROFILE, case="positive"):
                module.validate_request_pixel_started(valid, self.namespace)
                with mock.patch.object(module.time, "monotonic", return_value=100.0):
                    self.assertEqual(module.request_time_remaining(119.0), 19.0)
            invalid = []
            for key, value in (
                ("schema", "wrong.v1"),
                ("syntheticOnly", False),
                ("namespace", "fedcba9876543210"),
                ("profile", "wrong_profile"),
            ):
                changed = dict(valid)
                changed[key] = value
                invalid.append(changed)
            extra = dict(valid)
            extra["startedAt"] = 100
            invalid.append(extra)
            for changed in invalid:
                with self.subTest(profile=module.PROFILE, gate=changed):
                    with self.assertRaises(RuntimeError):
                        module.validate_request_pixel_started(changed, self.namespace)
            for now in (119.0, 120.0):
                with self.subTest(profile=module.PROFILE, expired=now):
                    with mock.patch.object(module.time, "monotonic", return_value=now):
                        with self.assertRaisesRegex(RuntimeError, "19 seconds"):
                            module.request_time_remaining(119.0)

    def test_request_file_wait_uses_one_absolute_deadline(self):
        for module in ACQUISITION_MODULES:
            with tempfile.TemporaryDirectory() as directory:
                request = Path(directory) / "request.json"
                request.write_text(module.json.dumps({"ready": True}))
                active = object.__new__(module.Run)
                active.require_running = lambda children, expected: None
                with self.subTest(profile=module.PROFILE, case="positive"):
                    with mock.patch.object(
                        module.time, "monotonic", side_effect=[100.0, 100.0]
                    ):
                        self.assertEqual(
                            active.wait_request_file_before(request, (), 119.0),
                            {"ready": True},
                        )
                with self.subTest(profile=module.PROFILE, case="expired before read"):
                    with mock.patch.object(
                        module.time, "monotonic", return_value=119.0
                    ):
                        with self.assertRaisesRegex(RuntimeError, "19 seconds"):
                            active.wait_request_file_before(request, (), 119.0)
                with self.subTest(profile=module.PROFILE, case="expired after read"):
                    with mock.patch.object(
                        module.time, "monotonic", side_effect=[100.0, 119.0]
                    ):
                        with self.assertRaisesRegex(RuntimeError, "19 seconds"):
                            active.wait_request_file_before(request, (), 119.0)

    def test_android_request_write_is_bounded_and_never_renames_short_input(self):
        data = b'{"frames":["ur:bytes/lpadamcs"]}\n'
        for module in ACQUISITION_MODULES:
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)

                def captured_script(exchange):
                    exchange.mkdir()
                    active = object.__new__(module.Run)
                    active.android_exchange = str(exchange)
                    active.adb_target = [Path("adb"), "-s", "owned-emulator"]
                    completed = module.subprocess.CompletedProcess([], 0, b"", b"")
                    with (
                        mock.patch.object(
                            module.time,
                            "monotonic",
                            side_effect=[100.0, 100.0],
                        ),
                        mock.patch.object(
                            module.subprocess, "run", return_value=completed
                        ) as run,
                    ):
                        active.write_android("request.json", data, deadline=119.0)
                    command = run.call_args.args[0]
                    self.assertEqual(
                        command,
                        [
                            "adb",
                            "-s",
                            "owned-emulator",
                            "shell",
                            "-T",
                            "run-as",
                            module.SIGNER_PACKAGE,
                            "sh",
                            "-c",
                            command[-1],
                        ],
                    )
                    self.assertEqual(run.call_args.kwargs["input"], data)
                    self.assertEqual(run.call_args.kwargs["timeout"], 19.0)
                    script = module.shlex.split(command[-1])
                    self.assertEqual(len(script), 1)
                    self.assertIn(f"head -c {len(data)}", script[0])
                    self.assertIn(f'\" -eq {len(data)}', script[0])
                    return script[0]

                with self.subTest(profile=module.PROFILE, case="exact input"):
                    exchange = root / "exact"
                    script = captured_script(exchange)
                    result = module.subprocess.run(
                        ["sh", "-c", script],
                        input=data,
                        stdout=module.subprocess.PIPE,
                        stderr=module.subprocess.PIPE,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual((exchange / "request.json").read_bytes(), data)
                    self.assertFalse((exchange / "request.json.pending").exists())

                with self.subTest(profile=module.PROFILE, case="short input"):
                    exchange = root / "short"
                    script = captured_script(exchange)
                    result = module.subprocess.run(
                        ["sh", "-c", script],
                        input=data[:-1],
                        stdout=module.subprocess.PIPE,
                        stderr=module.subprocess.PIPE,
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse((exchange / "request.json").exists())
                    self.assertEqual(
                        (exchange / "request.json.pending").read_bytes(), data[:-1]
                    )

    def test_android_absence_check_preserves_remote_shell_script_and_rejects_links(self):
        for module in ACQUISITION_MODULES:
            with tempfile.TemporaryDirectory() as directory:
                exchange = Path(directory) / "exchange"
                exchange.mkdir()
                remote = exchange / "native-response.cbor"
                active = object.__new__(module.Run)
                active.android_exchange = str(exchange)
                active.adb_target = [Path("adb"), "-s", "owned-emulator"]
                completed = module.subprocess.CompletedProcess([], 0, b"", b"")
                with mock.patch.object(
                    module.subprocess, "run", return_value=completed
                ) as run:
                    active.require_android_absent(remote.name)
                script = f"test ! -e '{remote}' && test ! -L '{remote}'"
                command = run.call_args.args[0]
                self.assertEqual(
                    command,
                    [
                        "adb",
                        "-s",
                        "owned-emulator",
                        "shell",
                        "-T",
                        "run-as",
                        module.SIGNER_PACKAGE,
                        "sh",
                        "-c",
                        module.shlex.quote(script),
                    ],
                )
                self.assertEqual(run.call_args.kwargs["timeout"], 10)
                self.assertEqual(module.shlex.split(command[-1]), [script])

                def check(expected):
                    result = module.subprocess.run(
                        ["sh", "-c", script],
                        stdout=module.subprocess.PIPE,
                        stderr=module.subprocess.PIPE,
                    )
                    self.assertEqual(
                        result.returncode == 0,
                        expected,
                        result.stderr,
                    )

                with self.subTest(profile=module.PROFILE, state="absent"):
                    check(True)
                with self.subTest(profile=module.PROFILE, state="regular file"):
                    remote.write_bytes(b"response")
                    check(False)
                    remote.unlink()
                with self.subTest(profile=module.PROFILE, state="valid symlink"):
                    target = exchange / "target"
                    target.write_bytes(b"response")
                    os.symlink(target, remote)
                    check(False)
                    remote.unlink()
                    target.unlink()
                with self.subTest(profile=module.PROFILE, state="dangling symlink"):
                    os.symlink(exchange / "missing-target", remote)
                    check(False)
                    remote.unlink()

    def test_request_cycle_helper_rejects_invalid_native_input(self):
        for module in ACQUISITION_MODULES:
            with self.subTest(profile=module.PROFILE):
                active = object.__new__(module.Run)
                with self.assertRaisesRegex(RuntimeError, "request cycle"):
                    active.acquire_companion_request_cycle(Path("."), [], 0)
                with self.assertRaisesRegex(RuntimeError, "request cycle"):
                    active.acquire_companion_request_cycle(
                        Path("."), ["not-a-ur"], 0
                    )

    def test_request_cycle_accepts_exact_app_rendered_pngs_and_decodes_each(self):
        for module in ACQUISITION_MODULES:
            with self.subTest(profile=module.PROFILE), tempfile.TemporaryDirectory() as directory:
                active, exchange, output, frames, manifest = self.request_pixel_fixture(
                    Path(directory), module
                )
                decoded_inputs = []

                def fake_run_before(name, command, deadline, cwd=module.ROOT):
                    index = int(name.rsplit("-", 1)[1])
                    self.assertEqual(Path(command[0]), output / "qr-decoder")
                    self.assertEqual(
                        Path(command[1]), output / f"request-frame-{index:03}.png"
                    )
                    decoded_inputs.append(Path(command[1]))
                    Path(command[-1]).write_text(
                        module.json.dumps(
                            {
                                "decoder": "macOS Vision actual app screenshot",
                                "frames": [frames[index - 1]],
                                "height": 1688,
                                "synthetic": True,
                                "width": 780,
                            }
                        )
                    )

                active.run_before = fake_run_before
                evidence = active.acquire_companion_request_cycle(
                    exchange, frames, time.monotonic() + 2
                )
                self.assertEqual(evidence["source"], manifest["source"])
                self.assertEqual(evidence["frameCount"], len(frames))
                self.assertEqual(evidence["frames"], manifest["frames"])
                copied_manifest = output / "request-pixel-cycle.json"
                self.assertTrue(copied_manifest.is_file())
                self.assertEqual(
                    module.hashlib.sha256(copied_manifest.read_bytes()).hexdigest(),
                    evidence["manifestSha256"],
                )
                self.assertEqual(len(decoded_inputs), len(frames))
                for entry in manifest["frames"]:
                    self.assertEqual(
                        (output / entry["file"]).read_bytes(),
                        (exchange / entry["file"]).read_bytes(),
                    )

    def test_request_cycle_rejects_incomplete_reordered_or_unowned_evidence(self):
        def replace_with_symlink(exchange, manifest):
            frame = exchange / manifest["frames"][0]["file"]
            outside = exchange.parent / "outside.png"
            outside.write_bytes(frame.read_bytes())
            frame.unlink()
            frame.symlink_to(outside)

        def replace_with_hardlink(exchange, manifest):
            frame = exchange / manifest["frames"][0]["file"]
            outside = exchange.parent / "outside.png"
            outside.write_bytes(frame.read_bytes())
            frame.unlink()
            os.link(outside, frame)

        mutations = {
            "missing entry": lambda exchange, manifest: manifest["frames"].pop(),
            "duplicate entry": lambda exchange, manifest: manifest["frames"].__setitem__(
                1, dict(manifest["frames"][0])
            ),
            "reordered": lambda exchange, manifest: manifest["frames"].reverse(),
            "hash": lambda exchange, manifest: manifest["frames"][0].__setitem__(
                "sha256", "00" * 32
            ),
            "path escape": lambda exchange, manifest: manifest["frames"][0].__setitem__(
                "file", "../request-frame-001.png"
            ),
            "source": lambda exchange, manifest: manifest.__setitem__(
                "source", "host-rendered-qr"
            ),
            "namespace": lambda exchange, manifest: manifest.__setitem__(
                "namespace", "fedcba9876543210"
            ),
            "profile": lambda exchange, manifest: manifest.__setitem__(
                "profile", "wrong_profile"
            ),
            "count": lambda exchange, manifest: manifest.__setitem__(
                "frameCount", len(manifest["frames"]) - 1
            ),
            "dimensions": lambda exchange, manifest: manifest.__setitem__(
                "logicalWidth", 0.0
            ),
            "boolean index": lambda exchange, manifest: manifest["frames"][0].__setitem__(
                "index", True
            ),
            "non-string hash": lambda exchange, manifest: manifest["frames"][0].__setitem__(
                "sha256", 7
            ),
            "missing png": lambda exchange, manifest: (
                exchange / manifest["frames"][0]["file"]
            ).unlink(),
            "symlink png": replace_with_symlink,
            "hard-linked png": replace_with_hardlink,
        }
        for module in ACQUISITION_MODULES:
            for label, mutate in mutations.items():
                with (
                    self.subTest(profile=module.PROFILE, label=label),
                    tempfile.TemporaryDirectory() as directory,
                ):
                    active, exchange, _, frames, manifest = self.request_pixel_fixture(
                        Path(directory), module
                    )
                    mutate(exchange, manifest)
                    (exchange / "request-pixel-cycle.json").write_text(
                        module.json.dumps(manifest)
                    )
                    active.run_before = lambda *args, **kwargs: self.fail(
                        "decoder must not run for invalid acquisition evidence"
                    )
                    with self.assertRaises(RuntimeError):
                        active.acquire_companion_request_cycle(
                            exchange, frames, time.monotonic() + 2
                        )

    def test_request_cycle_rejects_decoder_failure_and_non_exact_decode(self):
        for module in ACQUISITION_MODULES:
            for mode in (
                "failure",
                "missing decoder",
                "wrong decoder",
                "extra key",
                "size mismatch",
                "wrong frame",
                "multiple frames",
            ):
                with (
                    self.subTest(profile=module.PROFILE, mode=mode),
                    tempfile.TemporaryDirectory() as directory,
                ):
                    active, exchange, _, frames, _ = self.request_pixel_fixture(
                        Path(directory), module
                    )

                    def fake_run_before(name, command, deadline, cwd=module.ROOT):
                        if mode == "failure":
                            raise RuntimeError("Vision decoder failed")
                        value = {
                            "decoder": "macOS Vision actual app screenshot",
                            "frames": [frames[0]],
                            "height": 1688,
                            "synthetic": True,
                            "width": 780,
                        }
                        if mode == "missing decoder":
                            del value["decoder"]
                        elif mode == "wrong decoder":
                            value["decoder"] = "host QR renderer"
                        elif mode == "extra key":
                            value["confidence"] = 1.0
                        elif mode == "size mismatch":
                            value["width"] = 781
                        elif mode == "wrong frame":
                            value["frames"] = ["ur:bytes/incorrect"]
                        if mode == "multiple frames":
                            value["frames"].append(frames[1])
                        Path(command[-1]).write_text(
                            module.json.dumps(value)
                        )

                    active.run_before = fake_run_before
                    expected_error = (
                        "Vision decoder failed"
                        if mode == "failure"
                        else "pixels differ"
                        if mode in ("wrong frame", "multiple frames")
                        else "dimensions differ"
                        if mode == "size mismatch"
                        else "decoder envelope"
                    )
                    with self.assertRaisesRegex(RuntimeError, expected_error):
                        active.acquire_companion_request_cycle(
                            exchange, frames, time.monotonic() + 2
                        )

    def test_expected_failure_runner_requires_real_rejection(self):
        with tempfile.TemporaryDirectory() as directory:
            active = object.__new__(MODULE.Run)
            active.output = Path(directory)
            active.environment = dict(os.environ)
            active.report = {"commands": []}
            active.save = lambda: None
            active.run_expect_failure(
                "rejected-substitution", [sys.executable, "-c", "raise SystemExit(3)"]
            )
            self.assertEqual(active.report["commands"][0]["exitCode"], 3)
            with self.assertRaisesRegex(RuntimeError, "unexpectedly accepted"):
                active.run_expect_failure(
                    "accepted-substitution", [sys.executable, "-c", "raise SystemExit(0)"]
                )

    def test_receipt_requires_ordered_three_child_adoption_and_parent_ack(self):
        checkpoint = self.checkpoint(Path("/tmp/wallet.db"))
        verification = {
            "items": [
                {"txid": f"{50 + index:02x}" * 32} for index in range(3)
            ]
        }
        fixture = {
            "fixture_id": "vizor-offline-independent-batch-bip39-entropy-zero-e2e-v1",
            "lightwalletd_url": "http://127.0.0.1:12345",
        }
        receipt = {
            "schema": "vizor.offline-independent-batch-receipt.v1",
            "syntheticOnly": True,
            "localOnly": True,
            "namespace": self.namespace,
            "profile": MODULE.PROFILE,
            "fixtureId": fixture["fixture_id"],
            "operationUuid": checkpoint["operationUuid"],
            "batchDigest": checkpoint["batchDigest"],
            "reviewHash": checkpoint["reviewHash"],
            "itemCount": 3,
            "responseFrameCount": 3,
            "responseSha256": self.response_hash,
            "responseScreenshotSha256s": self.screenshot_hashes,
            "lightwalletdUrl": fixture["lightwalletd_url"],
            "allAdoptedBeforeParentAck": True,
            "parentAcknowledged": True,
            "outboxAbsentAfterAck": True,
            "transientOwnerRetired": True,
            "durableBatchRecoveredBeforeSubmit": True,
            "originalSubstitutionRejected": True,
            "items": [
                {
                    "index": index,
                    "operationUuid": checkpoint["items"][index]["operationUuid"],
                    "txid": verification["items"][index]["txid"],
                    "status": "broadcasted",
                    "nativeHistoryObserved": True,
                }
                for index in range(3)
            ],
        }
        MODULE.validate_receipt(
            receipt, self.namespace, checkpoint, verification, self.response_hash,
            self.screenshot_hashes, fixture
        )
        receipt["items"][1]["status"] = "submitted"
        with self.assertRaises(RuntimeError):
            MODULE.validate_receipt(
                receipt, self.namespace, checkpoint, verification, self.response_hash,
                self.screenshot_hashes, fixture
            )


if __name__ == "__main__":
    unittest.main()
