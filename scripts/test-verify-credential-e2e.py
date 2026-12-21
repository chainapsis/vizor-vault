#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wallet_journeys as journeys


class Credentials(unittest.TestCase):
    def test_cold_reopen_is_mandatory(self):
        for case in ("passcode-change", "password-change", "passcode-change-durable-lock"):
            self.assertIn(case, journeys.CREDENTIALS)
            first, second = journeys.phases(case)
            self.assertEqual(first, case)
            self.assertEqual(second, case.removesuffix("-durable-lock") + "-reopen")
            with self.assertRaises(RuntimeError):
                journeys.check_android(second, f"INSTRUMENTATION_RESULT: coverageCase={case}\nINSTRUMENTATION_CODE: -1")

    def test_policy_cycle_is_a_single_process(self):
        case = "biometric-policy-cycle"
        self.assertEqual(journeys.CREDENTIALS[case], "testWalletJourneyBiometricPolicyCycle")
        self.assertEqual(journeys.phases(case), (case,))


if __name__ == "__main__":
    unittest.main()
