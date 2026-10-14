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


SCRIPT = Path(__file__).with_name("two-app-independent-batch-e2e.py")
SPEC = importlib.util.spec_from_file_location("two_app_independent_batch_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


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

    def test_request_cycle_helper_rejects_invalid_input_without_late_state(self):
        active = object.__new__(MODULE.Run)
        with self.assertRaisesRegex(RuntimeError, "request cycle"):
            active.capture_companion_request_cycle([], 0)
        with self.assertRaisesRegex(RuntimeError, "request cycle"):
            active.capture_companion_request_cycle(["not-a-ur"], 0)

    def test_request_cycle_helper_accepts_pixel_observation_without_late_state(self):
        with tempfile.TemporaryDirectory() as directory:
            active = object.__new__(MODULE.Run)
            active.output = Path(directory)
            active.online = "owned-simulator"
            expected = ["ur:bytes/lpadamcs"]

            def fake_run_before(name, command, deadline, cwd=MODULE.ROOT):
                if name.startswith("request-pixel-decode"):
                    Path(command[-1]).write_text(MODULE.json.dumps({"frames": expected}))

            active.run_before = fake_run_before
            self.assertEqual(
                active.capture_companion_request_cycle(expected, time.monotonic() + 2),
                expected,
            )
            self.assertEqual(
                MODULE.read_json(active.output / "request-pixel-cycle.json")["frames"],
                expected,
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
