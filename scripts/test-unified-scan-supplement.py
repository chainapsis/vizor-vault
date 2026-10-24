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
    def android(self):
        zero = {"ownerPresent": False, "passivePresent": False, "addressOwnerPresent": False}
        rows = [{"cameraAuthorized": True, "neutralFragments": 1, "closedCount": 1,
                 "stopEvidence": "CLOSED", "hiddenAdoptionObserved": True, "selection": "address",
                 "firstFragmentReinjected": False} for _ in range(3)]
        rows.append({"cameraAuthorized": True, "neutralFragments": 1, "closedCount": 1,
                     "stopEvidence": "CLOSED", "unsupportedObserved": True, "retiredWithoutSelection": True})
        return {"schema": "vizor.android-unified-scan-supplement.v1",
                "cases": [{"case": name, "visibleTitle": title, "native": zero.copy()}
                          for name, title in zip(M["CASES"], M["TITLES"])],
                "unknownCancelled": True, "settingsAndNetworkEnabled": True,
                "additionalProtectedReads": 0, "finalNative": zero.copy(), "handoffs": rows}

    def ios(self):
        # Exact public native projection captured by the accepted c865 build.
        # Full evidence SHA256: 3eea384331a10ec94c04aa2df033d6a4c41d5e8cc883e0f9caef14d43916cc4d
        return json.loads(r'''
{
  "schema": "seal.ios-app-review.v1",
  "cameraAuthorization": 3,
  "unifiedHandoffs": [
    {
      "cameraAuthorized": true,
      "closedCount": 1,
      "firstFragmentReinjected": false,
      "hiddenAdoptionObserved": true,
      "neutralFragments": 1,
      "selectedAckObserved": true,
      "selection": "address",
      "stopConfirmed": true,
      "stopEvidence": "CLOSED"
    },
    {
      "cameraAuthorized": true,
      "closedCount": 1,
      "firstFragmentReinjected": false,
      "hiddenAdoptionObserved": true,
      "neutralFragments": 1,
      "selectedAckObserved": true,
      "selection": "address",
      "stopConfirmed": true,
      "stopEvidence": "CLOSED"
    },
    {
      "cameraAuthorized": true,
      "closedCount": 1,
      "firstFragmentReinjected": false,
      "hiddenAdoptionObserved": true,
      "neutralFragments": 1,
      "selectedAckObserved": true,
      "selection": "address",
      "stopConfirmed": true,
      "stopEvidence": "CLOSED"
    },
    {
      "cameraAuthorized": true,
      "neutralFragments": 1,
      "unsupportedObserved": true
    }
  ],
  "unifiedExits": [
    {
      "additionalProtectedReads": 0,
      "addressOwnerPresent": false,
      "cameraOwnerPresent": false,
      "canonicalOwnerPresent": false,
      "sharedOwnerPresent": false,
      "unifiedOwnerPresent": false,
      "unifiedPassivePresent": false,
      "vaultBusy": false
    },
    {
      "additionalProtectedReads": 0,
      "addressOwnerPresent": false,
      "cameraOwnerPresent": false,
      "canonicalOwnerPresent": false,
      "sharedOwnerPresent": false,
      "unifiedOwnerPresent": false,
      "unifiedPassivePresent": false,
      "vaultBusy": false
    },
    {
      "additionalProtectedReads": 0,
      "addressOwnerPresent": false,
      "cameraOwnerPresent": false,
      "canonicalOwnerPresent": false,
      "sharedOwnerPresent": false,
      "unifiedOwnerPresent": false,
      "unifiedPassivePresent": false,
      "vaultBusy": false
    },
    {
      "additionalProtectedReads": 0,
      "addressOwnerPresent": false,
      "cameraOwnerPresent": false,
      "canonicalOwnerPresent": false,
      "sharedOwnerPresent": false,
      "unifiedOwnerPresent": false,
      "unifiedPassivePresent": false,
      "vaultBusy": false
    },
    {
      "additionalProtectedReads": 0,
      "addressOwnerPresent": false,
      "cameraOwnerPresent": false,
      "canonicalOwnerPresent": false,
      "sharedOwnerPresent": false,
      "unifiedOwnerPresent": false,
      "unifiedPassivePresent": false,
      "vaultBusy": false
    }
  ]
}
''')

    def test_captured_ios_schema_matches_the_actual_native_writer_branch(self):
        writer = (Path(__file__).resolve().parents[1] / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        match = re.search(r'sharedRouteCase == nil \? "([^"]+)" : "seal\.ios-shared-route-app-e2e\.v2"', writer)
        self.assertIsNotNone(match)
        captured = self.ios()
        self.assertEqual(captured["schema"], match.group(1))
        M["validate_ios"](captured)
        for other in ["seal.ios-app-e2e.v1", "seal.ios-signing-round-app-e2e.v1", None]:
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
                       lambda x: x["handoffs"][0].update(firstFragmentReinjected=True),
                       lambda x: x["handoffs"][1].update(hiddenAdoptionObserved=False),
                       lambda x: x["handoffs"][3].update(unsupportedObserved=False)):
            bad = copy.deepcopy(good); change(bad)
            with self.assertRaises(RuntimeError): M["validate_android"](bad)

    def test_ios_requires_all_exit_witnesses_and_actual_neutral_handoff(self):
        good = self.ios(); M["validate_ios"](good)
        for change in (lambda x: x["unifiedExits"].pop(), lambda x: x.update(cameraAuthorization=0),
                       lambda x: x["unifiedExits"][2].update(addressOwnerPresent=True),
                       lambda x: x["unifiedExits"][3].update(unifiedOwnerPresent=True),
                       lambda x: x["unifiedExits"][4].update(additionalProtectedReads=1),
                       lambda x: x["unifiedHandoffs"][0].update(selectedAckObserved=False),
                       lambda x: x["unifiedHandoffs"][3].update(unsupportedObserved=False)):
            bad = copy.deepcopy(good); change(bad)
            with self.assertRaises(RuntimeError): M["validate_ios"](bad)


if __name__ == "__main__":
    unittest.main()
