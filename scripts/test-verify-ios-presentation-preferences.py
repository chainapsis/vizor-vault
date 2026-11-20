#!/usr/bin/env python3
"""Pure-Python tests for the iOS presentation-preferences evidence verifier."""

import copy
import importlib.util
from pathlib import Path
import unittest


SCRIPT = Path(__file__).with_name("verify-ios-presentation-preferences.py")
SPEC = importlib.util.spec_from_file_location("verify_ios_presentation_preferences", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
presentation = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(presentation)


def actual_evidence():
    def qr(action, idle, state, *, boost=None):
        event = {
            "kind": "qr",
            "action": action,
            "brightness": 0.5,
            "idleTimerDisabled": idle,
            "activationState": state,
            "windowVisible": True,
        }
        if boost is not None:
            event["boostBrightnessRequested"] = boost
        return event

    return {
        "schema": "vault.ios-presentation-preferences-e2e.v1",
        "syntheticCustodyOnly": True,
        "events": [
            {"kind": "process", "phase": "fresh"},
            {"kind": "accountName", "operation": "read", "value": None},
            {"kind": "accountName", "operation": "write", "value": "Field signer"},
            {"kind": "process", "phase": "resume"},
            {"kind": "accountName", "operation": "read", "value": "Field signer"},
            qr("effectsBegin", True, 0, boost=True),
            qr("manualBrightness", True, 0),
            qr("effectsEnd", False, 0),
            qr("effectsBegin", True, 0, boost=True),
            qr("effectsEnd", False, 0),
            qr("inactive", False, 0),
            qr("background", False, 2),
            {"kind": "accountName", "operation": "read", "value": "Field signer"},
        ],
    }


class PresentationEvidenceTests(unittest.TestCase):
    def test_accepts_actual_callback_order_and_scene_states(self):
        presentation.verify_native_evidence(actual_evidence())

    def test_accepts_foreground_inactive_during_will_resign(self):
        evidence = actual_evidence()
        evidence["events"][9]["activationState"] = 1
        evidence["events"][10]["activationState"] = 1
        presentation.verify_native_evidence(evidence)

    def test_rejects_missing_or_wrong_background_and_lifetime_changes(self):
        cases = {}

        missing_background = actual_evidence()
        del missing_background["events"][11]
        cases["missing background"] = missing_background

        wrong_background = actual_evidence()
        wrong_background["events"][11]["activationState"] = 1
        cases["wrong background state"] = wrong_background

        still_idle = actual_evidence()
        still_idle["events"][11]["idleTimerDisabled"] = True
        cases["background still idle-disabled"] = still_idle

        reordered = actual_evidence()
        reordered["events"][10], reordered["events"][11] = (
            reordered["events"][11], reordered["events"][10]
        )
        cases["reordered lifecycle"] = reordered

        for label, evidence in cases.items():
            with self.subTest(label=label), self.assertRaises(RuntimeError):
                presentation.verify_native_evidence(copy.deepcopy(evidence))


if __name__ == "__main__":
    unittest.main()
