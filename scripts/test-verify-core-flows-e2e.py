#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wallet_journeys as journeys


class CoreFlows(unittest.TestCase):
    def test_hidden_requires_a_signed_case(self):
        self.assertIn("hidden", journeys.instrument("hidden-wallet"))
        with self.assertRaises(RuntimeError):
            journeys.check_android("hidden-wallet", "INSTRUMENTATION_CODE: -1")

    def test_surviving_wallet_reopens_without_reset(self):
        self.assertEqual(journeys.phases("multi-wallet-lifecycle"),
                         ("multi-wallet-lifecycle", "multi-wallet-reopen"))
        self.assertEqual(len(set(journeys.CORE.values())), 4)


if __name__ == "__main__":
    unittest.main()
