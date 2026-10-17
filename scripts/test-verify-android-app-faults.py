#!/usr/bin/env python3

import importlib.util
from pathlib import Path
import unittest


MODULE_PATH = Path(__file__).with_name("verify-android-app-faults.py")
SPEC = importlib.util.spec_from_file_location("verify_android_app_faults", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def valid_case(case_id):
    return {
        "id": case_id,
        "terminal": MODULE.TERMINALS[case_id],
        "uiObserved": True,
        "requestOwnersAfter": 0,
        "cameraOwnersAfter": 0,
        "reviewProtectedReads": 1 if case_id in {
            "wrong_account_request", "valid_a_review_cancel",
        } else 0,
        "signProtectedReads": 0,
        "finishCalls": 0,
        "renderCalls": 0,
        "responseRetained": False,
        "frameRetained": False,
        "staleCallbackAccepted": False,
        "replacementOwnerPreserved": True,
        "cleanupFault": False,
    }


def valid_evidence():
    return {
        "schema": "seal.android-app-faults.v2",
        "syntheticCustodyOnly": True,
        "fixtureSchema": "vizor.app-fault-fixtures.v2",
        "cases": [valid_case(case_id) for case_id in MODULE.CASE_ORDER],
    }


def valid_manifest():
    names = {
        "valid-current-request": (10, "accepted-current-testnet-platform-e2e"),
        "wrong-account-request": (10, "rejected"),
        "wrong-network-request": (10, "rejected"),
        "malformed-envelope": (None, "rejected"),
    }
    return {
        "schema": "vizor.app-fault-fixtures.v2",
        "synthetic": True,
        "publicTestMaterialOnly": True,
        "coverage": {
            "signerBoundary": [{
                "name": name,
                "lane": "signer",
                "messageKind": kind,
                "directNativeOnly": False,
                "appQrTransportEligible": True,
                "productAdmission": admission,
                "frameCount": 2,
                "maximumFrameBytes": 100,
                "framesJsonBytes": 300,
            } for name, (kind, admission) in names.items()],
        },
    }


class AndroidAppFaultVerifierTest(unittest.TestCase):
    def test_accepts_exact_subset(self):
        value = valid_evidence()
        self.assertIs(MODULE.verify_evidence(value), value)

    def test_rejects_signing_or_owner_leak(self):
        for field in ("requestOwnersAfter", "cameraOwnersAfter", "signProtectedReads", "finishCalls"):
            with self.subTest(field=field):
                value = valid_evidence()
                value["cases"][0][field] = 1
                with self.assertRaises(RuntimeError):
                    MODULE.verify_evidence(value)

    def test_rejects_case_reorder_and_transport_leak(self):
        reordered = valid_evidence()
        reordered["cases"] = list(reversed(reordered["cases"]))
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(reordered)
        leaked = valid_evidence()
        leaked["cases"][0]["frames"] = ["ur:bytes/example"]
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(leaked)

    def test_rejects_missing_review_read_control(self):
        value = valid_evidence()
        value["cases"][-1]["reviewProtectedReads"] = 0
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence(value)

    def test_manifest_keeps_only_app_transport_eligible_a_positive(self):
        value = valid_manifest()
        cases = MODULE.verify_fixture_manifest(value)
        self.assertEqual(
            cases["valid-current-request"]["productAdmission"],
            "accepted-current-testnet-platform-e2e",
        )
        invalid = valid_manifest()
        invalid["coverage"]["signerBoundary"][1]["directNativeOnly"] = True
        with self.assertRaises(RuntimeError):
            MODULE.verify_fixture_manifest(invalid)


if __name__ == "__main__":
    unittest.main()
