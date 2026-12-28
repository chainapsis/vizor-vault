#!/usr/bin/env python3
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wallet_journeys as journeys


class Lifecycle(unittest.TestCase):
    def test_requires_both_drains(self):
        case = "signing-round-lifetime"
        self.assertEqual(journeys.instrument(case), ["-e", "lane", case])
        evidence = dict(reviewBackgroundOwnerAbsent=True, responseBackgroundOwnerAbsent=True,
                        doneRetainedResponse=True, signedCases=[{}])
        def verify():
            journeys.check_android(case, "INSTRUMENTATION_RESULT: signingRoundLifetimeEvidence="
                                    + json.dumps(evidence) + "\nINSTRUMENTATION_CODE: -1")
        verify()
        for field in ("reviewBackgroundOwnerAbsent", "responseBackgroundOwnerAbsent"):
            evidence[field] = False
            with self.assertRaises(RuntimeError):
                verify()
            evidence[field] = True

    def test_exposure_is_not_background(self):
        self.assertNotEqual(journeys.LIFECYCLE["setup-words-exposure"], journeys.LIFECYCLE["lifecycle-interruption"])


if __name__ == "__main__":
    unittest.main()
