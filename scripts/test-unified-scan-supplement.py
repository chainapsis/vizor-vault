#!/usr/bin/env python3
"""Host regressions for the bounded F1 runtime supplement evidence."""
import copy
import hashlib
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
        rows = [{"cameraAuthorized": True, "neutralFragments": 1, "closedCount": 1,
                 "stopConfirmed": True, "stopEvidence": "CLOSED", "hiddenAdoptionObserved": True,
                 "selectedAckObserved": True, "selection": "address", "firstFragmentReinjected": False}
                for _ in range(3)]
        rows.append({"cameraAuthorized": True, "neutralFragments": 1, "unsupportedObserved": True})
        zero = {key: False for key in ["canonicalOwnerPresent", "addressOwnerPresent", "sharedOwnerPresent",
                                     "unifiedOwnerPresent", "unifiedPassivePresent", "cameraOwnerPresent", "vaultBusy"]}
        zero["additionalProtectedReads"] = 0
        return {"schema": "seal.ios-app-e2e.v1", "cameraAuthorization": 3,
                "unifiedHandoffs": rows, "unifiedExits": [zero.copy() for _ in range(5)]}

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
        bad = copy.deepcopy(receipt); bad["source"]["head"] = "9" * 40
        with self.assertRaises(gate["GateError"]):
            M["validate_manifest_receipt"](bad, manifest, fixture.identity)

    def test_runner_can_only_differ_in_the_two_explicit_tooling_files(self):
        identity = {"dirty": False}
        M["validate_runner_boundary"](identity, M["ACCEPTED_BUILD"]["tree"], M["RUNNER_ONLY_PATHS"])
        for dirty, tree, paths in [
            (True, M["ACCEPTED_BUILD"]["tree"], M["RUNNER_ONLY_PATHS"]),
            (False, "0" * 40, M["RUNNER_ONLY_PATHS"]),
            (False, M["ACCEPTED_BUILD"]["tree"], M["RUNNER_ONLY_PATHS"] | {"app/lib/main.dart"}),
            (False, M["ACCEPTED_BUILD"]["tree"], {"scripts/verify-unified-scan-supplement.py"}),
        ]:
            with self.assertRaises(RuntimeError):
                M["validate_runner_boundary"]({"dirty": dirty}, tree, paths)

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
