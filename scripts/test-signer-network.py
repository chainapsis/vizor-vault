#!/usr/bin/env python3
"""Check strict native selection from Flutter's encoded build input."""

import base64
import importlib.util
from pathlib import Path
import unittest

module_path = Path(__file__).with_name("read-signer-network.py")
spec = importlib.util.spec_from_file_location("signer_network", module_path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def encoded(value: str) -> str:
    return base64.b64encode(value.encode()).decode()


class SignerNetworkTests(unittest.TestCase):
    def test_default_keeps_the_frozen_testnet_lane(self):
        self.assertEqual(module.signer_network(""), "testnet")
        self.assertEqual(module.signer_network(encoded("OTHER_INPUT=value")), "testnet")

    def test_one_explicit_input_selects_the_same_native_network(self):
        for network in ("mainnet", "testnet"):
            defines = ",".join((encoded("OTHER_INPUT=value"), encoded(f"SEAL_SIGNER_NETWORK={network}")))
            self.assertEqual(module.signer_network(defines), network)

    def test_release_requires_explicit_selection(self):
        for defines in ("", encoded("OTHER_INPUT=value")):
            with self.assertRaises(ValueError):
                module.signer_network(defines, require_explicit=True)
        self.assertEqual(module.signer_network(encoded("SEAL_SIGNER_NETWORK=mainnet"), require_explicit=True), "mainnet")

    def test_unknown_or_duplicate_network_is_rejected(self):
        for value in ("", "main", "Mainnet", "regtest", "mainnet\n"):
            with self.assertRaises(ValueError):
                module.signer_network(encoded(f"SEAL_SIGNER_NETWORK={value}"))
        for second in ("mainnet", "testnet"):
            with self.assertRaises(ValueError):
                module.signer_network(
                    encoded("SEAL_SIGNER_NETWORK=mainnet") + "," + encoded(f"SEAL_SIGNER_NETWORK={second}")
                )

    def test_malformed_and_unbounded_flags_never_select_a_network(self):
        for value in ("?", "a", encoded("SEAL_SIGNER_NETWORK"), "x" * (16 * 1024 + 1), ",".join([encoded("A=B")] * 65)):
            with self.assertRaises(ValueError):
                module.signer_network(value)


if __name__ == "__main__":
    unittest.main()
