#!/usr/bin/env python3
import runpy
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import wallet_journeys as journeys


class SettingsTest(unittest.TestCase):
    def test_exact_receipt(self):
        case = "account-alias"
        ok = f"INSTRUMENTATION_RESULT: coverageCase={case}\nINSTRUMENTATION_CODE: -1\n"
        journeys.check_android(case, ok)
        for raw in (ok * 2, ok.replace(case, "policy-readback"), ok.replace("-1", "0"),
                    ok + "INSTRUMENTATION_FAILED: aborted", "", ok + "shortMsg=crash"):
            with self.assertRaises(RuntimeError):
                journeys.check_android(case, raw)

    def test_no_physical_targets(self):
        for os, flag in (("android", "--serial"), ("ios", "--destination")):
            path = HERE / f"settings-ui-{os}.py"
            with patch.object(sys, "argv", [str(path), flag, "physical"]), self.assertRaises(SystemExit) as error:
                runpy.run_path(str(path), run_name="__main__")
            self.assertEqual(error.exception.code, 2)

    def test_inventory(self):
        self.assertEqual(set(journeys.SETTINGS), {"account-alias", "biometric-enrollment", "policy-readback"})
        self.assertEqual(len(set(journeys.SETTINGS.values())), 3)


if __name__ == "__main__":
    unittest.main()
