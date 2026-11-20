#!/usr/bin/env python3
"""Reject unrelated, skipped or ambiguously typed app test evidence."""
import copy
import json
import os
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch

LANE = runpy.run_path(str(Path(__file__).with_name("verify-ios-app.py")))
ADDRESS_LANE = runpy.run_path(str(Path(__file__).with_name("verify-android-recovery.py")))


class AppEvidenceTests(unittest.TestCase):
    def test_basic_build_selects_fixture_network_over_inherited_defines(self):
        network = runpy.run_path(str(Path(__file__).with_name("read-fixture-network.py")))["fixture_network"]
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = LANE["build_command"]("owned-simulator", Path("owned-build"))
        definitions = [part.removeprefix("VAULT_E2E_FIXTURE_NETWORK=") for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")]
        self.assertEqual(len(definitions), 1)
        self.assertEqual(network(definitions[0], require_explicit=True), "testnet")
        self.assertIn("VAULT_APP_BUNDLE_IDENTIFIER=" + LANE["PACKAGE"], command)
        self.assertIn("platform=iOS Simulator,id=owned-simulator", command)

    def setUp(self):
        self.device = {"deviceId": "owned-simulator", "platform": "iOS Simulator"}
        self.counts = {"passedTests": 1, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
        self.summary = {**self.counts, "result": "Passed", "totalTestCount": 1,
                        "devicesAndConfigurations": [{**self.counts, "device": self.device}]}
        self.case = {"nodeType": "Test Case", "nodeIdentifier": LANE["REQUIRED_TEST"], "result": "Passed"}
        self.tests = {"devices": [self.device], "testNodes": [{"nodeType": "Test Plan", "children": [self.case]}]}

    def verify(self, summary=None, tests=None):
        LANE["verify_test_result"](summary or self.summary, tests or self.tests, "owned-simulator")

    def test_exact_pass(self):
        self.verify()

    def test_explicit_test_identifier_preserves_specialized_callers(self):
        expected = "AppFlowUITests/testSpecializedFlow()"
        tests = copy.deepcopy(self.tests)
        tests["testNodes"][0]["children"][0]["nodeIdentifier"] = expected
        LANE["verify_test_result"](self.summary, tests, "owned-simulator", expected)

    def test_basic_authentication_ownership_is_exact(self):
        sources = [
            "allow",
            "deny", "allow",
            "deny", "allow", "allow", "allow", "corruptFixture",
        ]
        events = []
        for sequence, source in enumerate(sources, start=1):
            events += [
                {"sequence": sequence, "event": "presented"},
                {"sequence": sequence, "event": "resolved", "source": source},
            ]
        LANE["verify_authentication_events"](events)
        for changed in (
            events[:-1],
            list(reversed(events)),
            [{**event, "sequence": 1} if index == 2 else event for index, event in enumerate(events)],
            [{**event, "source": "allow"} if event.get("source") == "corruptFixture" else event for event in events],
        ):
            with self.assertRaises(RuntimeError):
                LANE["verify_authentication_events"](changed)

    def test_undelivered_scan_cleanup_requires_one_explicit_success(self):
        line = "INSTRUMENTATION_RESULT: undeliveredScanStartCleanup=true\n"
        ADDRESS_LANE["verify_undelivered_scan_cleanup"](line)
        for evidence in ("", line + line, line.replace("true", "false"), line.replace("true", "1")):
            with self.subTest(evidence=evidence):
                with self.assertRaises(RuntimeError):
                    ADDRESS_LANE["verify_undelivered_scan_cleanup"](evidence)

    def test_native_retirement_requires_complete_cases_and_no_protected_reads(self):
        valid = {"schema": "vault.android-native-retirement.v1", "syntheticOnly": True,
                 "cases": ["nativeCheckbox", "cancel", "preconfirmBackground", "corruptVault", "committedActivityRecreation", "terminalReplay", "staleCancel", "healthyVault"],
                 "protectedReadsBefore": 17, "protectedReadsAfter": 17,
                 "verifiedRemovals": 2, "preconfirmBytesUnchanged": True}
        ADDRESS_LANE["verify_native_retirement_cases"](valid)
        for field, value in (("protectedReadsBefore", True), ("protectedReadsAfter", 18),
                             ("verifiedRemovals", True), ("verifiedRemovals", 1),
                             ("preconfirmBytesUnchanged", 1), ("syntheticOnly", 1),
                             ("cases", valid["cases"][:-1])):
            with self.subTest(field=field, value=value):
                altered = copy.deepcopy(valid); altered[field] = value
                with self.assertRaises(RuntimeError):
                    ADDRESS_LANE["verify_native_retirement_cases"](altered)

    def test_flutter_retirement_requires_exact_complete_app_evidence(self):
        valid = {"schema": "vault.android-retirement-app.v1", "syntheticOnly": True,
                 "cases": ["cancelledHealthy", "corruptVault", "freshEmptyAfterRemoval", "freshRestore", "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval"],
                 "verifiedRemovals": 2, "freshEmptyInventories": 2,
                 "protectedReadsDuringRemoval": 0, "preconfirmBytesUnchanged": True}
        ADDRESS_LANE["verify_flutter_retirement_cases"](valid)
        for field, value in (("verifiedRemovals", True), ("verifiedRemovals", 1),
                             ("freshEmptyInventories", 1), ("protectedReadsDuringRemoval", False),
                             ("protectedReadsDuringRemoval", 1), ("syntheticOnly", 1),
                             ("preconfirmBytesUnchanged", False), ("cases", valid["cases"][:-1])):
            with self.subTest(field=field, value=value):
                altered = copy.deepcopy(valid); altered[field] = value
                with self.assertRaises(RuntimeError):
                    ADDRESS_LANE["verify_flutter_retirement_cases"](altered)

    def test_different_or_additional_test_is_rejected(self):
        for mutation in ("different", "additional", "skipped", "missing"):
            with self.subTest(mutation=mutation):
                tests = copy.deepcopy(self.tests)
                cases = tests["testNodes"][0]["children"]
                if mutation == "different":
                    cases[0]["nodeIdentifier"] = "UnrelatedTests/testSmoke()"
                elif mutation == "additional":
                    cases.append(copy.deepcopy(self.case))
                elif mutation == "skipped":
                    cases[0]["result"] = "Skipped"
                else:
                    cases.clear()
                with self.assertRaises(RuntimeError):
                    self.verify(tests=tests)

    def test_other_device_or_platform_is_rejected(self):
        for field, value in (("deviceId", "user-device"), ("platform", "iOS")):
            for surface in ("summary", "tests"):
                with self.subTest(field=field, surface=surface):
                    summary, tests = copy.deepcopy((self.summary, self.tests))
                    device = summary["devicesAndConfigurations"][0]["device"] if surface == "summary" else tests["devices"][0]
                    device[field] = value
                    with self.assertRaises(RuntimeError):
                        self.verify(summary, tests)

    def test_failed_skipped_missing_or_boolean_count_is_rejected(self):
        for key, value in (("failedTests", 1), ("skippedTests", 1), ("expectedFailures", 1), ("passedTests", 0), ("passedTests", True)):
            for surface in ("summary", "device"):
                with self.subTest(key=key, value=value, surface=surface):
                    summary = copy.deepcopy(self.summary)
                    record = summary if surface == "summary" else summary["devicesAndConfigurations"][0]
                    record[key] = value
                    with self.assertRaises(RuntimeError):
                        self.verify(summary=summary)

    def test_wrong_or_boolean_custody_counts_are_rejected_before_capture_verification(self):
        evidence = {"schema": "vault.ios-app-review.v1", "captures": [], "addressCaptures": [], "nativeCreations": True,
                    "protectedReads": 8, "corruptFixtureReads": 1, "cameraAuthorization": 3,
                    "retirementReceipts": [], "retirementEmptyObservations": [],
                    "postFaultCustody": {"inspections": 2, "inventory": "locked", "expectationPresent": True, "recordIsCorruptFixture": True}}
        for key, value in (("nativeCreations", True), ("nativeCreations", 0), ("nativeCreations", 1),
                           ("protectedReads", True), ("protectedReads", 7), ("protectedReads", 9),
                           ("corruptFixtureReads", True), ("corruptFixtureReads", 0), ("corruptFixtureReads", 2),
                           ("cameraAuthorization", True), ("cameraAuthorization", 0)):
            invalid = {**evidence, "nativeCreations": 2, key: value}
            with self.subTest(key=key, value=value), patch.object(runpy, "run_path", side_effect=AssertionError("Count rejection must precede capture verification")), self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](invalid)

    def test_empty_non_list_evidence_is_rejected(self):
        evidence = {"schema": "vault.ios-app-review.v1", "captures": [], "addressCaptures": [],
                    "sharedSpendEvents": [], "sharedSpendCameraStops": [], "sharedSpendRenderEvents": [],
                    "authenticationEvents": [], "nativeCreations": 2, "protectedReads": 8,
                    "corruptFixtureReads": 1, "cameraAuthorization": 3, "retirementReceipts": [],
                    "retirementEmptyObservations": [], "postFaultCustody": {}}
        for key in ("captures", "addressCaptures", "authenticationEvents", "retirementReceipts"):
            invalid = copy.deepcopy(evidence); invalid[key] = {}
            with self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](invalid)

    def test_ios_retirement_requires_unchanged_cancel_exact_removal_and_fresh_empty_receipts(self):
        receipts = [{"status": "removed" if i >= 2 else "cancelled", "protectedReadsBefore": [7, 7, 8, 8][i],
                     "protectedReadsAfter": [7, 7, 8, 8][i], "removalsBefore": [0, 0, 0, 1][i],
                     "removalsAfter": [0, 0, 1, 2][i], "creations": [1, 1, 1, 2][i],
                     "preconfirmBytesUnchanged": i < 2, "custodyAbsent": i >= 2, "expectationAbsent": i >= 2} for i in range(4)]
        observations = [{"removals": i, "protectedReads": 8, "creations": i,
                         "expectationAbsent": True, "custodyAbsent": True} for i in range(1, 3)]
        LANE["verify_retirement_receipts"](receipts, observations)
        for index, key, value in ((0, "preconfirmBytesUnchanged", False), (0, "removalsAfter", 1),
                                  (1, "protectedReadsAfter", 8), (2, "custodyAbsent", False),
                                  (2, "expectationAbsent", 1), (3, "creations", 1), (3, "removalsAfter", True),
                                  (0, "status", "absent"), (3, "extra", True)):
            changed = copy.deepcopy(receipts); changed[index][key] = value
            with self.subTest(index=index, key=key), self.assertRaises(RuntimeError):
                LANE["verify_retirement_receipts"](changed, observations)
        for altered in (receipts[:-1], list(reversed(receipts)), receipts + [receipts[-1]]):
            with self.assertRaises(RuntimeError): LANE["verify_retirement_receipts"](altered, observations)
        for index, key, value in ((0, "removals", 2), (1, "creations", 1), (0, "protectedReads", True),
                                  (1, "expectationAbsent", 1), (1, "custodyAbsent", False)):
            changed = copy.deepcopy(observations); changed[index][key] = value
            with self.subTest(index=index, key=key), self.assertRaises(RuntimeError):
                LANE["verify_retirement_receipts"](receipts, changed)
        with self.assertRaises(RuntimeError): LANE["verify_retirement_receipts"](receipts, observations[:1])

    def test_ios_retirement_ui_cases_reject_missing_or_reordered_native_intent(self):
        value = {"schema": "vault.ios-retirement-app.v1", "syntheticOnly": True,
                 "cases": ["nativeCheckbox", "cancelledHealthy", "preconfirmBackground", "corruptVault", "freshEmptyAfterRemoval",
                           "freshRestore", "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval"]}
        LANE["verify_retirement_cases"](value)
        for changed in ({**value, "syntheticOnly": 1}, {**value, "cases": value["cases"][:-1]},
                        {**value, "cases": list(reversed(value["cases"]))}, {**value, "extra": True}):
            with self.assertRaises(RuntimeError): LANE["verify_retirement_cases"](changed)

    def test_post_guidance_custody_requires_real_boolean_presence_and_two_fresh_inspections(self):
        valid = {"inspections": 2, "inventory": "locked", "expectationPresent": True, "recordIsCorruptFixture": True}
        LANE["verify_post_fault_custody"](valid)
        for field, value in (("inspections", True), ("inspections", 1), ("inspections", 3), ("inventory", "empty"),
                             ("expectationPresent", 1), ("expectationPresent", False),
                             ("recordIsCorruptFixture", 1), ("recordIsCorruptFixture", False), ("extra", True)):
            with self.subTest(field=field, value=value), self.assertRaises(RuntimeError):
                LANE["verify_post_fault_custody"]({**valid, field: value})

    def test_custody_fault_cases_require_preserved_custody_and_complete_order(self):
        valid = {"schema": "vault.custody-fault-ui.v1", "syntheticOnly": True, "fault": "corrupt", "custodyRetained": True,
                 "cases": ["protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide", "exposureGuide", "background", "back"]}
        ADDRESS_LANE["verify_custody_fault_cases"](valid)
        for mutation in ("missing", "reorder", "numeric_scope", "numeric_retained", "deleted", "extra", "other_fault"):
            cases = copy.deepcopy(valid)
            if mutation == "missing": cases["cases"].pop()
            elif mutation == "reorder": cases["cases"].reverse()
            elif mutation == "numeric_scope": cases["syntheticOnly"] = 1
            elif mutation == "numeric_retained": cases["custodyRetained"] = 1
            elif mutation == "deleted": cases["custodyRetained"] = False
            elif mutation == "extra": cases["repair"] = True
            else: cases["fault"] = "unavailable"
            with self.subTest(mutation=mutation), self.assertRaises(RuntimeError):
                ADDRESS_LANE["verify_custody_fault_cases"](cases)

    def test_native_file_removal_evidence_requires_all_cases_and_marker_last_order(self):
        valid = {"schema": "vault.android-vault-removal-files.v1", "syntheticOnly": True,
                 "trace": ["files-open", "ciphertext-delete", "key-delete", "key-absence", "ciphertext-absence", "marker-delete", "files-absence", "key-absence", "files-close"],
                 "cases": ["complete", "partial", "unsafeTemporary", "malformedMarker", "noDirectoryCreation", "staleOwner", "neighborPreserved"]}
        ADDRESS_LANE["verify_vault_removal_cases"](valid)
        for mutation in ("schema", "numeric_scope", "missing_case", "reordered", "missing_verification", "extra"):
            cases = copy.deepcopy(valid)
            if mutation == "schema": cases["schema"] = "other"
            elif mutation == "numeric_scope": cases["syntheticOnly"] = 1
            elif mutation == "missing_case": cases["cases"].pop()
            elif mutation == "reordered": cases["trace"][1], cases["trace"][5] = cases["trace"][5], cases["trace"][1]
            elif mutation == "missing_verification": cases["trace"].pop(3)
            else: cases["extra"] = True
            with self.subTest(mutation=mutation), self.assertRaises(RuntimeError):
                ADDRESS_LANE["verify_vault_removal_cases"](cases)

    def test_phrase_pages_cases_and_synthetic_marker_are_strict(self):
        valid = {"syntheticOnly": True,
                 "cases": ["denied", "allWords", "hide", "background"],
                 "wordCounts": [24]}
        LANE["verify_phrase_cases"](valid)
        for mutation in ("missing", "reorder", "bool_count", "short_page", "marker", "words"):
            cases = copy.deepcopy(valid)
            if mutation == "missing": cases["cases"].pop()
            elif mutation == "reorder": cases["cases"].reverse()
            elif mutation == "bool_count": cases["wordCounts"][0] = True
            elif mutation == "short_page": cases["wordCounts"][0] = 23
            elif mutation == "marker": cases["syntheticOnly"] = 1
            else: cases["words"] = []
            with self.subTest(mutation=mutation), self.assertRaises(RuntimeError):
                LANE["verify_phrase_cases"](cases)

    def test_address_capture_requires_exact_vector_order_distinct_handles_and_real_boolean_stop(self):
        fixture = json.loads((ADDRESS_LANE["ROOT"] / "fixtures/native-vault/receive-addresses.json").read_text())
        cases = {item["name"]: item for item in fixture["cases"]}
        names = ["rotated_external", "rotated_external", "internal_change", "other_account"]
        valid = [{"name": name, "address": cases[name]["address"], "handle": f"{index + 1:064x}", "stopped": True}
                 for index, name in enumerate(names)]
        ADDRESS_LANE["verify_native_address_captures"](valid)
        for mutation in ("missing", "reorder", "duplicate", "zero", "address", "numeric_stop", "not_stopped", "extra"):
            captures = copy.deepcopy(valid)
            if mutation == "missing": captures.pop()
            elif mutation == "reorder": captures.reverse()
            elif mutation == "duplicate": captures[1]["handle"] = captures[0]["handle"]
            elif mutation == "zero": captures[0]["handle"] = "0" * 64
            elif mutation == "address": captures[2]["address"] = cases["rotated_external"]["address"]
            elif mutation == "numeric_stop": captures[0]["stopped"] = 1
            elif mutation == "not_stopped": captures[0]["stopped"] = False
            else: captures[0]["result"] = "external"
            with self.subTest(mutation=mutation), self.assertRaises(RuntimeError):
                ADDRESS_LANE["verify_native_address_captures"](captures)

    def test_address_qr_input_must_contain_every_original_decoded_case(self):
        cases = json.loads((ADDRESS_LANE["ROOT"] / "fixtures/native-vault/receive-addresses.json").read_text())["cases"]
        valid = {"schema": "vault.receive-qr-decoded.v1", "syntheticOnly": True,
                 "decoder": "macOS Vision QR software raster", "cases": cases}
        ADDRESS_LANE["verify_address_qr_input"](valid)
        for mutation in ("missing", "reorder", "substitution", "numeric_synthetic", "extra"):
            decoded = copy.deepcopy(valid)
            if mutation == "missing": decoded["cases"].pop()
            elif mutation == "reorder": decoded["cases"].reverse()
            elif mutation == "substitution": decoded["cases"][0]["address"] = decoded["cases"][1]["address"]
            elif mutation == "numeric_synthetic": decoded["syntheticOnly"] = 1
            else: decoded["verified"] = True
            with self.subTest(mutation=mutation), self.assertRaises(RuntimeError):
                ADDRESS_LANE["verify_address_qr_input"](decoded)


if __name__ == "__main__":
    unittest.main()
