#!/usr/bin/env python3
"""Reject retirement witnesses for UI scenarios the current actor does not run."""
from pathlib import Path
import runpy
import unittest

M = runpy.run_path(str(Path(__file__).with_name("verify-ios-app.py")))


class RetirementEvidenceTests(unittest.TestCase):
    def receipt(self):
        return {
            "schema": "vault.ios-retirement-app.v1",
            "syntheticOnly": True,
            "cases": ["flutterConsent", "keepBeforeApproval", "credentialBack",
                      "credentialBackRetry", "corruptVault", "freshEmptyAfterRemoval",
                      "freshRestore", "healthyVault", "noProtectedReadDuringRemoval"],
        }

    def test_current_flutter_consent_and_credential_cancellation_are_accepted(self):
        M["verify_retirement_cases"](self.receipt())

    def test_removed_native_checkbox_and_background_claims_are_rejected(self):
        receipt = self.receipt()
        receipt["cases"] = ["nativeCheckbox", "cancelledHealthy", "preconfirmBackground",
                            "corruptVault", "freshEmptyAfterRemoval", "freshRestore",
                            "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval"]
        with self.assertRaises(RuntimeError):
            M["verify_retirement_cases"](receipt)

    def test_missing_or_substituted_live_cases_are_rejected(self):
        for index in range(len(self.receipt()["cases"])):
            for replacement in (None, "preconfirmBackground"):
                receipt = self.receipt()
                if replacement is None:
                    del receipt["cases"][index]
                else:
                    receipt["cases"][index] = replacement
                with self.subTest(index=index, replacement=replacement), self.assertRaises(RuntimeError):
                    M["verify_retirement_cases"](receipt)


if __name__ == "__main__":
    unittest.main()
