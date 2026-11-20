#!/usr/bin/env python3
"""Pure-Python tests for the iOS cold-entry evidence verifier."""

import copy
import importlib.util
import os
from pathlib import Path
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("verify-ios-cold-entry-e2e.py")
SPEC = importlib.util.spec_from_file_location("verify_ios_cold_entry_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
cold = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cold)


def actual_evidence():
    return {
        "schema": "vault.ios-presentation-preferences-e2e.v1",
        "syntheticCustodyOnly": True,
        "events": [
            {"kind": "process", "phase": "fresh"},
            {"kind": "accountName", "operation": "read", "value": None},
            {"kind": "process", "phase": "resume"},
            {"kind": "viewing", "action": "begin", "status": 0},
            {"kind": "custody", "action": "cold-pending", "protectedReads": 1,
             "authenticationPresented": 1, "authenticationResolved": 0, "viewingStatus": 4},
            {"kind": "viewing", "action": "prepare", "status": 0},
            {"kind": "viewing", "action": "commit", "status": 0},
            {"kind": "custody", "action": "cold-ready", "protectedReads": 1,
             "authenticationPresented": 1, "authenticationResolved": 1, "viewingStatus": 0},
            {"kind": "accountName", "operation": "read", "value": None},
            {"kind": "custody", "action": "resume-ready", "protectedReads": 1,
             "authenticationPresented": 1, "authenticationResolved": 1, "viewingStatus": 0},
        ],
    }


class ColdEntryEvidenceTests(unittest.TestCase):
    def test_build_command_pins_one_explicit_testnet_network(self):
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = cold.build_command("simulator", Path("build"))
        self.assertEqual(
            [str(value) for value in command if str(value).startswith("VAULT_E2E_FIXTURE_NETWORK=")],
            ["VAULT_E2E_FIXTURE_NETWORK=" + cold.TESTNET_FIXTURE_NETWORK],
        )
        self.assertEqual(len(cold.verify_build_command(command)), 64)

    def test_build_command_rejects_missing_or_inherited_network(self):
        command = cold.build_command("simulator", Path("build"))
        without_network = [value for value in command if not str(value).startswith("VAULT_E2E_FIXTURE_NETWORK=")]
        with self.assertRaisesRegex(RuntimeError, "one exact Testnet"):
            cold.verify_build_command(without_network)
        inherited_mainnet = without_network + [
            "VAULT_E2E_FIXTURE_NETWORK=U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"
        ]
        with self.assertRaisesRegex(RuntimeError, "one exact Testnet"):
            cold.verify_build_command(inherited_mainnet)

    def test_source_identity_covers_native_crates_and_network_parser(self):
        identity = cold.source_identity()
        self.assertIn("crates/vault-mobile/src/lib.rs", identity)
        self.assertIn("scripts/read-fixture-network.py", identity)

    def test_accepts_one_cold_read_and_no_resume_read(self):
        cold.verify_native_evidence(actual_evidence())

    def test_rejects_counter_status_and_order_drift(self):
        cases = []
        extra_read = actual_evidence()
        extra_read["events"][-1]["protectedReads"] = 2
        cases.append(extra_read)
        not_ready = actual_evidence()
        not_ready["events"][-1]["viewingStatus"] = 14
        cases.append(not_ready)
        bool_counter = actual_evidence()
        bool_counter["events"][4]["protectedReads"] = True
        cases.append(bool_counter)
        reordered = actual_evidence()
        reordered["events"][4], reordered["events"][7] = reordered["events"][7], reordered["events"][4]
        cases.append(reordered)
        for evidence in cases:
            with self.subTest(evidence=evidence), self.assertRaises(RuntimeError):
                cold.verify_native_evidence(copy.deepcopy(evidence))


if __name__ == "__main__":
    unittest.main()
