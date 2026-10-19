#!/usr/bin/env python3
"""Test iOS dice-creation evidence validation without an Apple toolchain."""
import copy
import importlib.util
import json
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
            "draftSource": "native generated draft behind synthetic dice roll-count observations",
            "productionDiceMixExercised": False, "systemKeychainExercised": False,
            "createCalls": 1, "diceCount": 50, "finishCalls": 1,
            "storeCommits": 1, "protectedReads": 1, "removals": 0,
            "authenticationEvents": [{"sequence": 1, "event": "presented"},
                                     {"sequence": 1, "event": "resolved", "source": "allow"}],
            "addressCaptures": []}


def ui_record():
    return {"schema": "seal.ios-dice-create-ui.v1", "syntheticCustodyOnly": True,
            "publicFinalVector": False, "productionDiceMixExercised": False,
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

    def test_result_settling_retries_a_changed_sample_then_accepts_stability(self):
        snapshots = iter(({"a": "1"}, {"a": "2", "b": "3"},
                          {"a": "2", "b": "3"}))
        clock = iter((0.0, 0.1, 0.2, 0.3, 0.4))
        observed, history = dice.settle_tree_hashes(
            Path("unused"), interval=1, timeout=10,
            sample=lambda _: next(snapshots), sleep=lambda _: None,
            monotonic=lambda: next(clock))
        self.assertEqual(observed, {"a": "2", "b": "3"})
        self.assertEqual(history[1]["deltaFromPrevious"], {
            "a": {"expected": "1", "observed": "2"},
            "b": {"expected": None, "observed": "3"}})
        self.assertEqual(history[2]["deltaFromPrevious"], {})

    def test_result_settling_rejects_a_tree_that_never_stabilizes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            count = iter(range(100))
            clock = iter((0.0, 0.1, 1.1))
            record = root / "settling.json"
            with self.assertRaisesRegex(RuntimeError, "did not settle"):
                dice.settle_tree_hashes(
                    Path("unused"), interval=1, timeout=1, record=record,
                    sample=lambda _: {"a": str(next(count))}, sleep=lambda _: None,
                    monotonic=lambda: next(clock))
            evidence = json.loads(record.read_text())
            self.assertEqual(evidence["samples"], [
                {"sample": 1, "hashes": {"a": "0"}, "deltaFromPrevious": {}},
                {"sample": 2, "hashes": {"a": "1"},
                 "deltaFromPrevious": {
                     "a": {"expected": "0", "observed": "1"}}},
            ])

    def test_result_settling_rejects_an_equal_sample_captured_after_deadline(self):
        clock = iter((0.0, 0.1, 1.1))
        with self.assertRaisesRegex(RuntimeError, "did not settle"):
            dice.settle_tree_hashes(
                Path("unused"), interval=1, timeout=1,
                sample=lambda _: {"a": "fixed"}, sleep=lambda _: None,
                monotonic=lambda: next(clock))

    def test_final_tree_mismatch_names_input_and_persists_exact_diff(self):
        for label, filename in (("Test runner", "Runner"),
                                ("Test result", "database.sqlite3")):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                evidence_tree = root / "evidence"
                evidence_tree.mkdir()
                changed = evidence_tree / filename
                changed.write_bytes(b"before")
                expected = dice.tree_hashes(evidence_tree)
                changed.write_bytes(b"after")
                diagnostic = root / "diff.json"
                with self.assertRaisesRegex(RuntimeError, f"{label} changed"):
                    dice.require_tree_unchanged(
                        label, evidence_tree, expected, diagnostic)
                self.assertEqual(
                    json.loads(diagnostic.read_text())["diff"][filename],
                    {"expected": expected[filename], "observed": dice.sha(changed)})

    def test_analysis_copy_initially_matches_the_sealed_raw_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            raw, analysis = root / "raw.xcresult", root / "analysis.xcresult"
            raw.mkdir()
            (raw / "Info.plist").write_bytes(b"raw result")
            expected = dice.tree_hashes(raw)
            self.assertEqual(dice.copy_analysis_tree(raw, analysis, expected), expected)
            self.assertEqual(dice.tree_hashes(raw), expected)

    def test_raw_result_mutation_is_attributed_without_changing_analysis(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            raw, analysis = root / "raw.xcresult", root / "analysis.xcresult"
            raw.mkdir()
            (raw / "Info.plist").write_bytes(b"raw result")
            expected = dice.tree_hashes(raw)
            analysis_expected = dice.copy_analysis_tree(raw, analysis, expected)
            (raw / "database.sqlite3").write_bytes(b"reader cache in wrong tree")
            with self.assertRaisesRegex(RuntimeError, "Raw test result changed"):
                dice.require_tree_unchanged(
                    "Raw test result", raw, expected, root / "raw-diff.json")
            self.assertEqual(dice.tree_hashes(analysis), analysis_expected)

    def test_analysis_result_mutation_is_attributed_without_changing_raw(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            raw, analysis = root / "raw.xcresult", root / "analysis.xcresult"
            raw.mkdir()
            (raw / "Info.plist").write_bytes(b"raw result")
            raw_expected = dice.tree_hashes(raw)
            analysis_expected = dice.copy_analysis_tree(raw, analysis, raw_expected)
            (analysis / "database.sqlite3").write_bytes(b"expected reader cache")
            with self.assertRaisesRegex(RuntimeError, "Analysis test result changed"):
                dice.require_tree_unchanged(
                    "Analysis test result", analysis, analysis_expected,
                    root / "analysis-diff.json")
            self.assertEqual(dice.tree_hashes(raw), raw_expected)

    def test_analysis_derivation_accepts_only_the_proven_reader_cache(self):
        raw = {"Info.plist": "info", "Data/blob": "blob"}
        self.assertEqual(dice.validate_analysis_derivation(raw, raw.copy()), {})
        with_cache = {**raw, "database.sqlite3": "cache"}
        self.assertEqual(dice.validate_analysis_derivation(raw, with_cache), {
            "database.sqlite3": {"expected": None, "observed": "cache"}})

    def test_analysis_derivation_rejects_changed_deleted_or_unexpected_files(self):
        raw = {"Info.plist": "info", "Data/blob": "blob"}
        cases = {
            "changed original": {**raw, "Info.plist": "replacement"},
            "deleted original": {"Info.plist": "info"},
            "unexpected addition": {**raw, "reader.tmp": "extra"},
            "changed original cache": {"Info.plist": "info",
                                       "Data/blob": "blob",
                                       "database.sqlite3": "cache-a"},
        }
        # Once a cache belongs to the raw tree, changing it is an original-file change.
        raw_with_cache = {**raw, "database.sqlite3": "cache-a"}
        cases["changed original cache"] = {**raw_with_cache,
                                           "database.sqlite3": "cache-b"}
        for name, analysis in cases.items():
            with self.subTest(name=name), self.assertRaisesRegex(
                    RuntimeError, "Unexpected analysis result change"):
                dice.validate_analysis_derivation(
                    raw_with_cache if name == "changed original cache" else raw,
                    analysis)

    def test_raw_source_change_after_analysis_copy_is_caught_immediately(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            raw, analysis = root / "raw.xcresult", root / "analysis.xcresult"
            raw.mkdir()
            source = raw / "Info.plist"
            source.write_bytes(b"raw result")
            expected = dice.tree_hashes(raw)
            dice.copy_analysis_tree(raw, analysis, expected)
            source.write_bytes(b"changed during copy boundary")
            with self.assertRaisesRegex(
                    RuntimeError, "Raw test result after analysis copy changed"):
                dice.require_tree_unchanged(
                    "Raw test result after analysis copy", raw, expected,
                    root / "raw-post-copy-diff.json")


if __name__ == "__main__":
    unittest.main()
