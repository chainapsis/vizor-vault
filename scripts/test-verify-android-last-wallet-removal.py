#!/usr/bin/env python3
"""Reject incorrect or synthetic witnesses for the kept last-removal lane."""
import copy
import runpy
from pathlib import Path
import unittest

MODULE = runpy.run_path(str(Path(__file__).with_name("verify-android-last-wallet-removal.py")))


class LastRemovalEvidenceTest(unittest.TestCase):
    def value(self, phase="reopen"):
        return {"phase": phase, "pid": 42, "namespace": "h1-test",
                "inventory": {"version": 1, "state": "empty", "recoveryEligible": False},
                "viewingStatus": 14, "realAndroidKeyStore": True, "securityLevel": 0,
                "productHardwarePolicyAccepted": False, "testOnlySoftwareAdmission": True,
                "retainedRootProfile": "android-tee", "rootRecordUnchanged": True,
                "walletProfile": None, "ordinarySetup": False,
                "homeOpened": False, "coldPINAccepted": False}

    def test_empty_reopen_cannot_reuse_a_wallet_profile(self):
        row = dict(self.value(), walletProfile="android-tee")
        with self.assertRaises(ValueError):
            MODULE["validate_metadata"](row, "reopen", "h1-test")

    def test_canonical_empty_map_is_accepted(self):
        MODULE["validate_metadata"](self.value(), "reopen", "h1-test")

    def test_old_product_map_and_false_native_witnesses_are_rejected(self):
        base = self.value()
        variants = []
        for name, value in [("profile", "android-tee"), ("recoveryEligible", True), ("version", True)]:
            changed = copy.deepcopy(base)
            changed["inventory"][name] = value
            variants.append(changed)
        for name, value in [("realAndroidKeyStore", False), ("productHardwarePolicyAccepted", True),
                            ("testOnlySoftwareAdmission", False), ("securityLevel", False),
                            ("pid", True), ("viewingStatus", 0), ("namespace", "other"),
                            ("phase", "remove"), ("words", "must never be an evidence field")]:
            variants.append(dict(base, **{name: value}))
        for value in variants:
            with self.subTest(field=value), self.assertRaises(ValueError):
                MODULE["validate_metadata"](value, "reopen", "h1-test")

    def test_completed_setup_and_cold_open_require_the_retained_root_profile(self):
        for phase in ("create", "restore", "create-again", "open-restored", "open-created"):
            row = dict(self.value(phase),
                inventory={"version": 1, "state": "locked", "recoveryEligible": True,
                           "profile": "android-tee"},
                viewingStatus=0, walletProfile="android-tee", homeOpened=True,
                ordinarySetup=phase in ("create", "restore", "create-again"),
                coldPINAccepted=phase in ("open-restored", "open-created"))
            MODULE["validate_metadata"](row, phase, "h1-test")
            for field, value in (("rootRecordUnchanged", False),
                                 ("retainedRootProfile", "android-strongbox"),
                                 ("walletProfile", "android-strongbox"),
                                 ("homeOpened", False), ("homeOpened", 1)):
                with self.subTest(phase=phase, field=field), self.assertRaises(ValueError):
                    MODULE["validate_metadata"](dict(row, **{field: value}), phase, "h1-test")

    def test_all_phases_require_distinct_processes_in_order(self):
        rows = [dict(self.value(phase), pid=index + 1) for index, phase in enumerate(MODULE["PHASES"])]
        MODULE["validate_processes"](rows)
        duplicate = copy.deepcopy(rows)
        duplicate[1]["pid"] = duplicate[0]["pid"]
        for invalid in [rows[:2], rows[::-1], duplicate]:
            with self.subTest(rows=invalid), self.assertRaises(ValueError):
                MODULE["validate_processes"](invalid)


if __name__ == "__main__":
    unittest.main()
