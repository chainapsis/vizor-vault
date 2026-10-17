#!/usr/bin/env python3
"""Focused unit tests for the shared-route app evidence verifier."""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "shared_route_app_e2e", ROOT / "scripts/verify-shared-route-app-e2e.py",
)
lane = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = lane
SPEC.loader.exec_module(lane)
CASE = "ordinary-transparent-external-testnet"
HANDLE = "11" * 32
OPERATION = "22" * 32
REVIEW_HASH = "33" * 32


def capture(parts: int) -> list[dict]:
    responses = [{"status": "partial"} for _ in range(parts - 1)]
    responses.append({"status": "sharedSpendAccepted", "handle": HANDLE})
    return [{"handle": HANDLE, "responses": responses}]


def auth() -> list[dict]:
    return [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "allow"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "allow"},
    ]


class SharedRouteEvidenceTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.fixture, cls.review, cls.parts = lane.fixture(CASE)
        cls.response = b"public synthetic response"

    def test_ios_accepts_one_bound_native_owner(self) -> None:
        events = []
        for ordinal in range(1, self.parts):
            events.append({"id": "aa" * 32, "phase": "scanProgress", "result": {
                "uniqueFragments": ordinal, "expectedFragments": self.parts, "remainingMs": 119000,
            }})
        events.extend([
            {"id": "aa" * 32, "phase": "scanReady", "result": {
                "handle": HANDLE, "remainingMs": 118000,
            }},
            {"id": "aa" * 32, "phase": "review", "result": {
                "profile": "transparent_operation_v1",
                "binding": {"profile": "transparent_operation_v1", "handle": HANDLE,
                            "operationDigest": OPERATION, "reviewHash": REVIEW_HASH},
                "review": self.review, "remainingMs": 117000,
            }},
            {"id": "aa" * 32, "phase": "revoked", "result": {}},
        ])
        evidence = {
            "schema": "seal.ios-app-review.v1", "captures": capture(self.parts),
            "addressCaptures": [], "sharedSpendEvents": events,
            "sharedSpendCameraStops": [{"handle": HANDLE, "wasRunning": True, "confirmed": True}],
            "sharedSpendRenderEvents": [],
            "authenticationEvents": auth(), "nativeCreations": 1, "protectedReads": 2,
            "corruptFixtureReads": 0, "postFaultCustody": {}, "cameraAuthorization": 3,
            "retirementReceipts": [], "retirementEmptyObservations": [],
        }
        result = lane.verify_ios(evidence, self.review, self.parts, self.response)
        self.assertEqual(result["responseSha256"], lane.sha256(self.response))

    def test_android_accepts_exact_review_and_exported_response(self) -> None:
        envelope = {"ok": True, "handle": HANDLE, "profile": "transparent_operation_v1",
                    "operationDigest": OPERATION, "reviewHash": REVIEW_HASH, "review": self.review}
        visibility = {
            "presentationKind": self.review["presentation_kind"],
            "amountZat": self.review["amount_zat"], "totalFeeZat": self.review["total_fee_zat"],
            "totalDebitZat": self.review["total_debit_zat"],
            "transactionCount": self.review["transaction_count"],
            "recipientAddress": self.review["recipient"]["address"], "reviewSha256": "44" * 32,
        }
        evidence = {
            "schema": "seal.android-shared-route-app-e2e.v1",
            "syntheticOnly": ["vault custody", "authentication", "decoded camera frames"],
            "captures": capture(self.parts),
            "cameraStops": [{"handle": HANDLE, "wasRunning": True, "confirmed": True}],
            "authenticationEvents": auth(), "protectedReads": 2,
            "reviewPacketHex": json.dumps(envelope, separators=(",", ":")).encode().hex(),
            "responseHex": self.response.hex(),
            "responseMatrices": {"version": 1, "frames": [
                {"index": 0, "count": 1, "size": 21, "modules": "0" * (21 * 21)},
            ]},
            "assistiveApproval": True, "case": CASE, "network": "testnet",
            "profile": "transparent_operation_v1", "reviewVisibility": visibility,
            "responsePath": "/synthetic/response.cbor", "responseBytes": len(self.response),
            "responseSha256": lane.sha256(self.response), "responseHiddenOwnerCount": 0,
            "returnedHome": True, "oneUseOwnerRetired": True,
            "originalPcztResponseVerification": "pending-host-verifier",
        }
        result = lane.verify_android(evidence, self.review, self.parts, self.response)
        self.assertEqual(result["handle"], HANDLE)

    def test_android_shielding_omits_absent_recipient(self) -> None:
        _, review, parts = lane.fixture("shield-ephemeral-testnet")
        envelope = {"ok": True, "handle": HANDLE, "profile": "transparent_operation_v1",
                    "operationDigest": OPERATION, "reviewHash": REVIEW_HASH, "review": review}
        visibility = {
            "presentationKind": review["presentation_kind"],
            "amountZat": review["amount_zat"], "totalFeeZat": review["total_fee_zat"],
            "totalDebitZat": review["total_debit_zat"],
            "transactionCount": review["transaction_count"], "reviewSha256": "44" * 32,
        }
        evidence = {
            "schema": "seal.android-shared-route-app-e2e.v1",
            "syntheticOnly": ["vault custody", "authentication", "decoded camera frames"],
            "captures": capture(parts),
            "cameraStops": [{"handle": HANDLE, "wasRunning": True, "confirmed": True}],
            "authenticationEvents": auth(), "protectedReads": 2,
            "reviewPacketHex": json.dumps(envelope, separators=(",", ":")).encode().hex(),
            "responseHex": self.response.hex(),
            "responseMatrices": {"version": 1, "frames": [
                {"index": 0, "count": 1, "size": 21, "modules": "0" * (21 * 21)},
            ]},
            "assistiveApproval": True, "case": "shield-ephemeral-testnet", "network": "testnet",
            "profile": "transparent_operation_v1", "reviewVisibility": visibility,
            "responsePath": "/synthetic/response.cbor", "responseBytes": len(self.response),
            "responseSha256": lane.sha256(self.response), "responseHiddenOwnerCount": 0,
            "returnedHome": True, "oneUseOwnerRetired": True,
            "originalPcztResponseVerification": "pending-host-verifier",
        }
        result = lane.verify_android(evidence, review, parts, self.response)
        self.assertEqual(result["handle"], HANDLE)

        evidence["reviewVisibility"]["recipientAddress"] = None
        with self.assertRaisesRegex(RuntimeError, "exact route facts"):
            lane.verify_android(evidence, review, parts, self.response)

    def test_rejects_review_from_another_route(self) -> None:
        _, other, _ = lane.fixture("shield-ephemeral-testnet")
        with self.assertRaisesRegex(RuntimeError, "committed transparent-operation review"):
            evidence = {
                "schema": "seal.ios-app-review.v1", "captures": capture(self.parts),
                "addressCaptures": [], "sharedSpendEvents": [
                    {"id": "aa" * 32, "phase": "scanProgress", "result": {
                        "uniqueFragments": 1, "expectedFragments": self.parts,
                    }},
                    {"id": "aa" * 32, "phase": "scanProgress", "result": {
                        "uniqueFragments": 2, "expectedFragments": self.parts,
                    }},
                    {"id": "aa" * 32, "phase": "scanReady", "result": {"handle": HANDLE}},
                    {"id": "aa" * 32, "phase": "review", "result": {
                        "profile": "transparent_operation_v1",
                        "binding": {"profile": "transparent_operation_v1", "handle": HANDLE,
                                    "operationDigest": OPERATION, "reviewHash": REVIEW_HASH},
                        "review": other, "remainingMs": 1,
                    }},
                    {"id": "aa" * 32, "phase": "revoked", "result": {}},
                ],
                "sharedSpendCameraStops": [{"handle": HANDLE, "wasRunning": True, "confirmed": True}],
                "sharedSpendRenderEvents": [],
                "authenticationEvents": auth(), "nativeCreations": 1, "protectedReads": 2,
                "corruptFixtureReads": 0, "postFaultCustody": {}, "cameraAuthorization": 3,
                "retirementReceipts": [], "retirementEmptyObservations": [],
            }
            lane.verify_ios(evidence, self.review, self.parts, self.response)


if __name__ == "__main__":
    unittest.main()
