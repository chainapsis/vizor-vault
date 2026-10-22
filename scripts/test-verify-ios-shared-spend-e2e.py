#!/usr/bin/env python3
import os
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-shared-spend-e2e.py"))


class SharedSpendBuildCommandTests(unittest.TestCase):
    def test_build_command_pins_one_explicit_testnet_network(self):
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = LANE["build_command"]("simulator", Path("build"))
        self.assertEqual(
            [str(value) for value in command if str(value).startswith("VAULT_E2E_FIXTURE_NETWORK=")],
            ["VAULT_E2E_FIXTURE_NETWORK=" + LANE["TESTNET_FIXTURE_NETWORK"]],
        )
        self.assertEqual(len(LANE["verify_build_command"](command)), 64)

    def test_build_command_rejects_missing_or_inherited_network(self):
        command = LANE["build_command"]("simulator", Path("build"))
        without_network = [value for value in command if not str(value).startswith("VAULT_E2E_FIXTURE_NETWORK=")]
        with self.assertRaisesRegex(RuntimeError, "one exact Testnet"):
            LANE["verify_build_command"](without_network)
        inherited_mainnet = without_network + ["VAULT_E2E_FIXTURE_NETWORK=U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"]
        with self.assertRaisesRegex(RuntimeError, "one exact Testnet"):
            LANE["verify_build_command"](inherited_mainnet)


if __name__ == "__main__":
    unittest.main()
