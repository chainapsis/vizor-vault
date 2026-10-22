#!/usr/bin/env python3
import json
import runpy
import unittest
from pathlib import Path

MODULE = runpy.run_path(str(Path(__file__).with_name("read-fixture-network.py")))
fixture_network = MODULE["fixture_network"]
verify_runtime_network_entry = MODULE["verify_runtime_network_entry"]


class FixtureNetworkTest(unittest.TestCase):
    def test_plain_public_fixture_selection(self):
        for network in ("mainnet", "testnet"):
            self.assertEqual(fixture_network(network, require_explicit=True), network)
        self.assertEqual(fixture_network(""), "testnet")

    def test_build_defines_and_ambiguous_values_are_rejected(self):
        for value in ("", "MAINNET", "mainnet,testnet", "VAULT_E2E_FIXTURE_NETWORK=mainnet", "dGVzdG5ldA==", "x" * 16385):
            with self.subTest(value=value[:32]), self.assertRaises(ValueError):
                fixture_network(value, require_explicit=True)

    def test_runtime_entry_requires_the_actual_settings_transition(self):
        for network in ("mainnet", "testnet"):
            value = {"coldNetwork": "mainnet", "fixtureNetwork": network,
                     "observedRuntimeNetwork": network,
                     "selectedThroughSettings": network == "testnet"}
            raw = "INSTRUMENTATION_RESULT: runtimeNetworkEntry=" + json.dumps(value) + "\n"
            self.assertEqual(verify_runtime_network_entry(raw, network), value)
            for key, bad in [("coldNetwork", "testnet"), ("observedRuntimeNetwork", "other"),
                             ("selectedThroughSettings", 1 if network == "testnet" else 0)]:
                changed = dict(value, **{key: bad})
                with self.subTest(network=network, key=key), self.assertRaises(RuntimeError):
                    verify_runtime_network_entry("INSTRUMENTATION_RESULT: runtimeNetworkEntry=" + json.dumps(changed), network)
            for bad in ("", raw + raw):
                with self.assertRaises(RuntimeError):
                    verify_runtime_network_entry(bad, network)


if __name__ == "__main__":
    unittest.main()
