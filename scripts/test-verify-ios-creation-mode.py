#!/usr/bin/env python3
"""Test creation-mode receipt validation without an Apple toolchain."""
import copy
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("creation_mode", Path(__file__).with_name("verify-ios-creation-mode.py"))
creation = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(creation)
RUN_ID, NONCE, ADDRESS = "a" * 64, "b" * 64, "public-fixture-rotated-address"


def native_records():
    fresh = {"schema": "vault.ios-create-mode-app.v1", "syntheticCustodyOnly": True,
             "runId": RUN_ID, "nonce": NONCE, "phase": "fresh", "processId": 100,
             "draftSource": "native generated draft",
             "productionCreateExercised": True, "systemKeychainExercised": False,
             "createDraftCalls": 1, "restoreDraftCalls": 0, "storeCommits": 1,
             "protectedReads": 1, "removals": 0, "signingOperations": 0,
             "authenticationEvents": [{"sequence": 1, "event": "presented"},
                                      {"sequence": 1, "event": "resolved", "source": "allow"}],
             "addressCaptures": []}
    resumed = copy.deepcopy(fresh)
    resumed.update(phase="resume", processId=101, createDraftCalls=0,
                   restoreDraftCalls=1, protectedReads=3, removals=1,
                   draftSource="native restored public BIP39 vector")
    for index in (2, 3):
        resumed["authenticationEvents"] += [
            {"sequence": index, "event": "presented"},
            {"sequence": index, "event": "resolved", "source": "allow"}]
    resumed["addressCaptures"] = [{"handle": "owned-native-handle", "name": "rotated_external",
                                   "address": ADDRESS, "stopped": True}]
    return fresh, resumed


def ui_record():
    return {"schema": "vault.ios-create-mode-ui.v1", "syntheticCustodyOnly": True,
            "productionCreateExercised": True, "wordCounts": [24],
            "challengePositions": list(range(1, 25)), "accountQrFrameCounts": [2, 2, 2],
            "cases": creation.CASES.copy()}


class CreationModeEvidenceTests(unittest.TestCase):
    def verify(self, records):
        creation.verify_native(*records, RUN_ID, NONCE, ADDRESS)

    def test_address_capture_must_match_the_expected_rotation(self):
        records = native_records()
        records[1]["addressCaptures"][0]["address"] = "other-fixture-address"
        with self.assertRaises(RuntimeError):
            self.verify(records)

    def test_accepts_distinct_native_processes_and_complete_ui(self):
        self.verify(native_records())
        creation.verify_ui(ui_record())

    def test_rejects_stale_or_misattributed_runtime(self):
        for key, value in (("runId", "c" * 64), ("nonce", "c" * 64), ("phase", "fresh"),
                           ("processId", 100), ("processId", True)):
            with self.subTest(key=key, value=value), self.assertRaises(RuntimeError):
                records = native_records()
                records[1][key] = value
                self.verify(records)

    def test_rejects_missing_draft_commit_retrieval_or_removal(self):
        for key in ("createDraftCalls", "restoreDraftCalls", "storeCommits", "protectedReads",
                    "removals", "signingOperations"):
            for index in (0, 1):
                for replacement in (None, True, -1, 30):
                    with self.subTest(key=key, phase=index, replacement=replacement), self.assertRaises(RuntimeError):
                        records = native_records()
                        records[index][key] = replacement
                        self.verify(records)

    def test_rejects_scope_inflation_and_extra_payload(self):
        for key, value in (("productionCreateExercised", False), ("systemKeychainExercised", True),
                           ("syntheticCustodyOnly", False), ("draftSource", "wrong provenance"),
                           ("recoveryWords", ["public fixture must not be in this receipt"])):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                records = native_records()
                records[0][key] = value
                self.verify(records)

    def test_rejects_missing_or_reordered_protected_retrieval_authentication(self):
        for events in ([], [{"sequence": 1, "event": "resolved", "source": "allow"}],
                       list(reversed(native_records()[1]["authenticationEvents"]))):
            with self.subTest(events=events), self.assertRaises(RuntimeError):
                records = native_records()
                records[1]["authenticationEvents"] = events
                self.verify(records)

    def test_rejects_foreign_or_unstopped_address_input(self):
        for key, value in (("address", "different"), ("stopped", False), ("handle", ""),
                           ("name", "other_account"), ("extra", "payload")):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                records = native_records()
                records[1]["addressCaptures"][0][key] = value
                self.verify(records)

    def test_rejects_incomplete_pages_challenge_and_ui_path(self):
        for key, value in (("wordCounts", [23]), ("wordCounts", [True]),
                           ("challengePositions", [1, 1, 24]), ("challengePositions", [0, 2, 4]),
                           ("challengePositions", [True, 2, 4]), ("accountQrFrameCounts", [2, 3, 2]),
                           ("accountQrFrameCounts", [0, 0, 0]), ("cases", creation.CASES[:-1]),
                           ("productionCreateExercised", False)):
            with self.subTest(key=key, value=value), self.assertRaises(RuntimeError):
                receipt = ui_record()
                receipt[key] = value
                creation.verify_ui(receipt)

    def test_manifest_selects_only_this_case_and_scrubs_other_lanes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original, selected = root / "original.xctestrun", root / "selected.xctestrun"
            original.write_bytes(plistlib.dumps({"RunnerAppUITests": {
                "EnvironmentVariables": {"KEEP": "yes", "VAULT_SIGNING_PROFILE": "stale"},
                "TestingEnvironmentVariables": {"VAULT_IOS_CREATION_NONCE": "stale"},
                "UITargetAppEnvironmentVariables": {"VAULT_TWO_APP_NAMESPACE": "stale"},
                "UITargetAppCommandLineArguments": ["old-lane"], "OnlyTestIdentifiers": ["oldTest"]}}))
            before = original.read_bytes()
            creation.inject_manifest(original, selected, RUN_ID, NONCE)
            target = plistlib.loads(selected.read_bytes())["RunnerAppUITests"]
            self.assertEqual(original.read_bytes(), before)
            self.assertEqual(target["OnlyTestIdentifiers"], [creation.REQUIRED_TEST.removesuffix("()")])
            self.assertEqual(target["UITargetAppEnvironmentVariables"], {})
            self.assertEqual(target["UITargetAppCommandLineArguments"], [])
            for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                self.assertEqual(target[key]["VAULT_IOS_CREATION_RUN_ID"], RUN_ID)
                self.assertEqual(target[key]["VAULT_IOS_CREATION_NONCE"], NONCE)
                self.assertNotIn("VAULT_SIGNING_PROFILE", target[key])
            with self.assertRaises(RuntimeError):
                creation.inject_manifest(original, selected, RUN_ID, NONCE)


if __name__ == "__main__":
    unittest.main()
