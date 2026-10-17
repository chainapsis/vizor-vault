#!/usr/bin/env python3
"""Test iOS dice-creation evidence validation without an Apple toolchain."""
import copy
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location(
    "dice_creation", Path(__file__).with_name("verify-ios-dice-creation.py"))
dice = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(dice)
RUN_ID, NONCE = "a" * 64, "b" * 64


def native_record():
    return {"schema": "seal.ios-dice-create-app.v1", "syntheticCustodyOnly": True,
            "runId": RUN_ID, "nonce": NONCE,
            "draftSource": "native restore of public BIP39 vector behind a dice UI adapter",
            "productionDiceMixExercised": False, "systemKeychainExercised": False,
            "createCalls": 1, "diceCount": 50, "finishCalls": 1,
            "storeCommits": 1, "protectedReads": 1, "removals": 0,
            "authenticationEvents": [{"sequence": 1, "event": "presented"},
                                     {"sequence": 1, "event": "resolved", "source": "allow"}],
            "addressCaptures": []}


def ui_record():
    return {"schema": "seal.ios-dice-create-ui.v1", "syntheticCustodyOnly": True,
            "publicFinalVector": True, "productionDiceMixExercised": False,
            "basePageCounts": [6, 6, 6, 6], "walletPageCounts": [6, 6, 6, 6],
            "diceRollsBeforeMix": 50, "challengePositions": [1, 8, 24],
            "accountQrFrames": 3, "setupOrigin": "created", "cases": dice.CASES.copy()}


class DiceCreationEvidenceTests(unittest.TestCase):
    def test_accepts_complete_public_ui_and_native_receipts(self):
        dice.verify_native(native_record(), RUN_ID, NONCE)
        dice.verify_ui(ui_record())

    def test_rejects_entropy_or_custody_scope_inflation(self):
        for key, value in (("productionDiceMixExercised", True),
                           ("systemKeychainExercised", True),
                           ("syntheticCustodyOnly", False),
                           ("draftSource", "production dice"),
                           ("secretWords", ["must not be recorded"])):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                record = native_record(); record[key] = value
                dice.verify_native(record, RUN_ID, NONCE)

    def test_rejects_wrong_counts_authentication_or_stale_identity(self):
        for key, value in (("runId", "c" * 64), ("nonce", "c" * 64),
                           ("createCalls", 0), ("diceCount", 49), ("finishCalls", 0),
                           ("storeCommits", True), ("protectedReads", 2), ("removals", 1),
                           ("authenticationEvents", []), ("addressCaptures", [{}])):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                record = native_record(); record[key] = value
                dice.verify_native(record, RUN_ID, NONCE)

    def test_rejects_incomplete_ui_or_misrepresented_mix(self):
        for key, value in (("basePageCounts", [6, 6, 6]),
                           ("walletPageCounts", [6, True, 6, 6]),
                           ("diceRollsBeforeMix", 49),
                           ("challengePositions", [1, 1, 24]),
                           ("accountQrFrames", 7), ("setupOrigin", "restored"),
                           ("productionDiceMixExercised", True),
                           ("cases", dice.CASES[:-1])):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                record = ui_record(); record[key] = value
                dice.verify_ui(record)

    def test_manifest_selects_only_dice_case_and_scrubs_other_lanes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original, selected = root / "original.xctestrun", root / "selected.xctestrun"
            original.write_bytes(plistlib.dumps({"RunnerAppUITests": {
                "EnvironmentVariables": {"KEEP": "yes", "SEAL_SIGNING_PROFILE": "stale"},
                "TestingEnvironmentVariables": {"SEAL_IOS_DICE_NONCE": "stale"},
                "UITargetAppEnvironmentVariables": {"SEAL_TWO_APP_NAMESPACE": "stale"},
                "UITargetAppCommandLineArguments": ["old-lane"], "OnlyTestIdentifiers": ["oldTest"]}}))
            before = original.read_bytes()
            dice.inject_manifest(original, selected, RUN_ID, NONCE)
            target = plistlib.loads(selected.read_bytes())["RunnerAppUITests"]
            self.assertEqual(original.read_bytes(), before)
            self.assertEqual(target["OnlyTestIdentifiers"], [dice.REQUIRED_TEST.removesuffix("()")])
            self.assertEqual(target["UITargetAppEnvironmentVariables"], {})
            self.assertEqual(target["UITargetAppCommandLineArguments"], [])
            for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                self.assertEqual(target[key]["SEAL_IOS_DICE_RUN_ID"], RUN_ID)
                self.assertEqual(target[key]["SEAL_IOS_DICE_NONCE"], NONCE)
                self.assertNotIn("SEAL_SIGNING_PROFILE", target[key])
            with self.assertRaises(RuntimeError):
                dice.inject_manifest(original, selected, RUN_ID, NONCE)

    def test_input_replaced_after_precheck_withholds_pass_report(self):
        for name in ("native.json", "ui.json", "oracle.cbor", "decoded.json", "helper.py"):
            with self.subTest(input=name), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                dependency = root / name
                dependency.write_bytes(b"checked input")
                expected = {dependency: dice.sha(dependency)}
                dice.verify_file_hashes(expected)
                dependency.write_bytes(b"replacement after precheck")
                report = root / "report.json"
                report.write_text("previous receipt")
                with self.assertRaisesRegex(RuntimeError, "Verification input changed"):
                    dice.publish_checked_report(
                        report, {"status": "pass"},
                        lambda: dice.verify_file_hashes(expected))
                self.assertEqual(report.read_text(), "previous receipt")
                self.assertEqual(list(root.glob(".dice-create-report-*")), [])

    def test_checked_report_is_complete_and_atomic_when_inputs_stay_fixed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            dependency = root / "oracle.cbor"
            dependency.write_bytes(b"checked input")
            expected = {dependency: dice.sha(dependency)}
            report = root / "unique-run" / "report.json"
            report.parent.mkdir()
            dice.publish_checked_report(
                report, {"status": "pass"},
                lambda: dice.verify_file_hashes(expected))
            self.assertEqual(report.read_text(), '{\n  "status": "pass"\n}\n')
            self.assertEqual(list(report.parent.glob(".dice-create-report-*")), [])

    def test_failed_atomic_replace_does_not_leave_a_pass_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            destination = root / "report.json"
            destination.mkdir()
            with self.assertRaises(OSError):
                dice.publish_checked_report(destination, {"status": "pass"}, lambda: None)
            self.assertTrue(destination.is_dir())
            self.assertEqual(list(destination.iterdir()), [])
            self.assertEqual(list(root.glob(".dice-create-report-*")), [])

    def test_runner_has_no_mutable_shared_report_alias(self):
        source = Path(dice.__file__).read_text()
        self.assertNotIn('(output / "report.json")', source)
        self.assertNotIn("shutil.copyfile(current / \"report.json\"", source)


if __name__ == "__main__":
    unittest.main()
