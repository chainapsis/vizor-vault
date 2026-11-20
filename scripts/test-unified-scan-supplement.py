#!/usr/bin/env python3
"""Host regressions for the bounded F1 runtime supplement evidence."""
import copy
import hashlib
import json
import re
import tempfile
from unittest.mock import patch
from pathlib import Path
import runpy
import unittest

M = runpy.run_path(str(Path(__file__).with_name("verify-unified-scan-supplement.py")))


class UnifiedSupplementTests(unittest.TestCase):
    @staticmethod
    def android_common(index):
        return {
            "cameraAuthorized": True,
            "evidenceScope": "synthetic_logical_capture",
            "origin": "unified",
            "neutralFragments": 1,
            "physicalToken": index + 1,
            "physicalGeneration": index,
            "physicalViewId": index + 11,
            "sourceHandle": f"{index + 1:064x}",
            "viewCount": 1,
            "bindCount": 1,
            "startCount": 1,
            "replacementViewAttempted": False,
        }

    @staticmethod
    def android_close(hidden):
        return {
            "closedCount": 1,
            "syntheticPumpWasRunning": True,
            "syntheticCoordinatorStopResult": "CLOSED",
            "captureCloseRequested": True,
            "syntheticLogicalClosureOrder": M["ANDROID"]["SYNTHETIC_LOGICAL_CLOSE_ORDER"].copy(),
            "appWorkDrained": True,
            "hiddenAdoptionObserved": hidden,
            "presentationAckExact": True,
            "presentationReleased": True,
            "hostReleasedAfterAck": True,
        }

    def android_address(self, index):
        value = {**self.android_common(index), **self.android_close(True)}
        value.update({
            "selection": "address",
            "firstFragmentReinjected": False,
            "samePhysicalAdmission": True,
            "selectedHandle": f"{index + 101:064x}",
            "selectedPurpose": "RECEIVE_ADDRESS",
            "selectedToken": value["physicalToken"],
            "selectedViewId": value["physicalViewId"],
            "selectedGeneration": value["physicalGeneration"],
        })
        return value

    def android_unknown(self, index):
        return {**self.android_common(index), **self.android_close(False),
                "unsupportedObserved": True, "retiredWithoutSelection": True}

    @staticmethod
    def android_snapshot(records):
        return {
            "schema": "vizor.sm25.synthetic-logical-capture.v2",
            "physicalCameraEvidence": False,
            "activeCapture": False,
            "captureCount": len(records),
            "allReleased": True,
            "syntheticCaptureResourcesReleased": True,
            "records": copy.deepcopy(records),
        }

    def android(self):
        rows = [self.android_address(index) for index in range(3)]
        rows.append(self.android_unknown(3))
        cases = []
        for index, (name, title) in enumerate(zip(M["CASES"], M["TITLES"])):
            native = {"ownerPresent": False, "passivePresent": False,
                      "addressOwnerPresent": False,
                      "capture": self.android_snapshot(rows[:index + 1])}
            cases.append({"case": name, "visibleTitle": title, "native": native})
        final = {"ownerPresent": False, "passivePresent": False,
                 "addressOwnerPresent": False, "capture": self.android_snapshot(rows)}
        return {"schema": "vizor.android-unified-scan-supplement.v2",
                "provenance": "synthetic-logical-capture", "cameraXCoverage": "none",
                "addressCameraXCoverage": False, "cases": cases,
                "unknownCancelled": True, "settingsAndNetworkEnabled": True,
                "additionalProtectedReads": 0, "finalNative": final,
                "syntheticLogicalHandoffs": rows}

    @staticmethod
    def ios_base(index):
        return {
            "cameraAuthorized": True,
            "evidenceScope": "synthetic_logical_capture",
            "physicalCameraEvidence": False,
            "neutralFragments": 1,
            "captureInstalled": True,
            "captureToken": index + 1,
            "captureViewId": index + 11,
            "captureGeneration": index,
            "sourceEpoch": 1,
            "sourceHandle": f"{index + 1:064x}",
        }

    def ios_address(self, index):
        value = self.ios_base(index)
        value.update({
            "logicalLifecycleOrder": [
                "captureInstalled", "sourceFenced", "captureClosedAppDrained",
                "syntheticCameraClosed", "nativePrefixConsumed",
                "nativeSelectionAckAccepted", "terminalAddressRenderedHiddenAcknowledged",
                "captureRootReleased",
            ],
            "sourceFenced": True,
            "captureFactsClosed": True,
            "wasRunning": True,
            "closedCount": 1,
            "stopConfirmed": True,
            "stopEvidence": "CLOSED",
            "hiddenAdoptionObserved": True,
            "selection": "address",
            "terminalCapture": True,
            "selectedAckObserved": True,
            "firstFragmentReinjected": False,
            "selectedHandle": f"{index + 101:064x}",
            "rootReleased": True,
            "releasedCaptureToken": value["captureToken"],
            "captureConsumerAtRelease": "source_terminal_address",
        })
        return value

    def ios_unknown(self, index):
        value = self.ios_base(index)
        value.update({
            "logicalLifecycleOrder": [
                "captureInstalled", "unsupportedObserved", "captureClosedAppDrained",
                "unselectedSourceRenderedHiddenAcknowledged", "captureRootReleased",
            ],
            "unsupportedObserved": True,
            "captureFactsClosed": True,
            "wasRunning": True,
            "rootReleased": True,
            "releasedCaptureToken": value["captureToken"],
            "captureConsumerAtRelease": "source_unselected",
        })
        return value

    def ios(self):
        exit_row = {
            "additionalProtectedReads": 0,
            "addressOwnerPresent": False,
            "cameraOwnerPresent": False,
            "canonicalOwnerPresent": False,
            "sharedOwnerPresent": False,
            "unifiedOwnerPresent": False,
            "unifiedPassivePresent": False,
            "vaultBusy": False,
        }
        return {
            "schema": "vault.ios-unified-scan-supplement.v2",
            "syntheticOnly": M["IOS"]["SUPPLEMENT_SYNTHETIC_ONLY"],
            "cameraAuthorization": 3,
            "unifiedHandoffs": [self.ios_address(index) for index in range(3)]
                + [self.ios_unknown(3)],
            "unifiedExits": [exit_row.copy() for _ in range(5)],
        }

    def test_captured_ios_schema_matches_the_actual_native_writer_branch(self):
        writer = (Path(__file__).resolve().parents[1] / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        captured = self.ios()
        self.assertIn('IOSUnifiedScanE2E.supplement ? "vault.ios-unified-scan-supplement.v2"', writer)
        self.assertIn("let current = record.currentConsumer", writer)
        self.assertIn("let terminal = record.terminalSource", writer)
        self.assertIn("if current.purpose == .requestReview", writer)
        self.assertIn("terminal?.purpose == .unifiedAddress", writer)
        self.assertIn("current.purpose == .unifiedRequestCandidate && terminal == nil", writer)
        self.assertIn('["captureConsumerAtRelease"] = "source_terminal_address"', writer)
        self.assertIn('["captureConsumerAtRelease"] = "source_unselected"', writer)
        self.assertEqual(captured["schema"], "vault.ios-unified-scan-supplement.v2")
        M["validate_ios"](captured)
        for other in ["vault.ios-app-review.v1", "vault.ios-signing-round-app-e2e.v2", None]:
            wrong = copy.deepcopy(captured); wrong["schema"] = other
            with self.assertRaises(RuntimeError): M["validate_ios"](wrong)

    def test_manifest_contents_are_hashed_before_actual_receipt_validation(self):
        # Reuse the central gate's synthetic valid receipt components; execute
        # both real load_manifest and real validate_receipt, not mock APIs.
        gate_tests = runpy.run_path(str(Path(__file__).with_name("test-verify-signing-ui-gate.py")))
        fixture_class = gate_tests["SigningUiGateTest"]
        fixture_class.setUpClass()
        fixture = fixture_class(); fixture.setUp()
        gate = M["GATE"]
        manifest = Path(__file__).with_name("signing-ui-cases.json")
        _, cases = gate["load_manifest"](manifest)
        case = cases["ios-ordinary-completion"]
        result = copy.deepcopy(fixture.result)
        result["build"].update(appSha256="5" * 64, testArtifactSha256="6" * 64)
        result["completion"]["installedArtifactsSha256"] = "b" * 64
        sha = lambda value: hashlib.sha256(gate["canonical"](value)).hexdigest()
        adapter = fixture.ios_adapter_receipt(case)
        adapter["invocations"][0]["resultSha256"] = sha(result)
        receipt = {
            "schema": "vizor.signing-ui-execution-receipt.v1", "caseId": case["id"],
            "source": fixture.identity, "manifestSha256": gate["digest"](manifest),
            "adapter": {"command": gate["adapter_command"](
                case, Path("/tmp/output"), fixture.adapter_arguments(case)),
                "exitCode": 0, "startedNs": 1, "finishedNs": 2,
                "receiptSha256": sha(adapter), "receipt": adapter},
            "invocations": [{"id": "ordinary", "resultSha256": sha(result), "result": result}],
        }
        M["validate_manifest_receipt"](receipt, manifest, fixture.identity)
        bad = copy.deepcopy(receipt); bad["manifestSha256"] = gate["load_manifest"](manifest)[0]
        with self.assertRaises(gate["GateError"]):
            M["validate_manifest_receipt"](bad, manifest, fixture.identity)
        bad = copy.deepcopy(receipt); bad["manifestSha256"] = "0" * 64
        with self.assertRaises(gate["GateError"]):
            M["validate_manifest_receipt"](bad, manifest, fixture.identity)
        bad = copy.deepcopy(receipt); bad["source"]["head"] = "9" * 40
        with self.assertRaises(gate["GateError"]):
            M["validate_manifest_receipt"](bad, manifest, fixture.identity)

    def test_current_authority_requires_clean_source_and_every_fresh_case(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            with self.assertRaises(RuntimeError):
                M["current_authority"](directory, {"dirty": True})
            # Missing fresh receipts must fail, never fall back to archived builds.
            with self.assertRaises(OSError):
                M["current_authority"](directory, {"dirty": False})

    def test_current_authority_checks_all_six_against_one_identity(self):
        identity = {"head": "1" * 40, "tree": "2" * 40, "filesSha256": "3" * 64, "dirty": False}
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary); (directory / "receipts").mkdir()
            _, definitions = M["GATE"]["load_manifest"](Path(__file__).with_name("signing-ui-cases.json"))
            for case_id in definitions:
                (directory / "receipts" / (case_id + ".json")).write_text(json.dumps({"caseId": case_id}))
            # The real loader/digest integration is tested above with the actual
            # validator. Here isolate orchestration: all six must use one source.
            globals_ = M["current_authority"].__globals__
            with patch.dict(globals_, validate_manifest_receipt=lambda receipt, manifest, source:
                            self.assertEqual(source, identity)):
                result = M["current_authority"](directory, identity)
            self.assertEqual(set(result["receiptSha256"]), set(definitions))
            self.assertEqual(result["buildSource"], identity)
            self.assertEqual(result["runnerSource"], identity)
            self.assertNotIn("acceptedBuildSource", result)

    def test_android_requires_address_ui_native_release_and_usable_settings(self):
        good = self.android(); M["validate_android"](good)
        for change in (lambda x: x["cases"].pop(), lambda x: x["finalNative"].update(passivePresent=True),
                       lambda x: x.update(settingsAndNetworkEnabled=False),
                       lambda x: x["syntheticLogicalHandoffs"][0].update(firstFragmentReinjected=True),
                       lambda x: x["syntheticLogicalHandoffs"][1].update(hiddenAdoptionObserved=False),
                       lambda x: x["syntheticLogicalHandoffs"][3].update(unsupportedObserved=False)):
            bad = copy.deepcopy(good); change(bad)
            with self.assertRaises(RuntimeError): M["validate_android"](bad)

    def test_ios_requires_all_exit_witnesses_and_actual_neutral_handoff(self):
        good = self.ios(); M["validate_ios"](good)
        for change in (lambda x: x["unifiedExits"].pop(), lambda x: x.update(cameraAuthorization=0),
                       lambda x: x["unifiedExits"][2].update(addressOwnerPresent=True),
                       lambda x: x["unifiedExits"][3].update(unifiedOwnerPresent=True),
                       lambda x: x["unifiedExits"][4].update(additionalProtectedReads=1),
                       lambda x: x["unifiedHandoffs"][0].update(selectedAckObserved=False),
                       lambda x: x["unifiedHandoffs"][1].update(captureConsumerAtRelease="selected_request"),
                       lambda x: x["unifiedHandoffs"][3].update(captureConsumerAtRelease="source_terminal_address"),
                       lambda x: x["unifiedHandoffs"][3].update(unsupportedObserved=False)):
            bad = copy.deepcopy(good); change(bad)
            with self.assertRaises(RuntimeError): M["validate_ios"](bad)


if __name__ == "__main__":
    unittest.main()
