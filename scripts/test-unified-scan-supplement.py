#!/usr/bin/env python3
"""Host regressions for the bounded F1 runtime supplement evidence."""
import copy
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
