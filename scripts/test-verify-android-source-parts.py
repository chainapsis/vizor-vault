#!/usr/bin/env python3
"""Host-only contract tests for the Android source-part boundary verifier."""

import copy
import hashlib
import json
from pathlib import Path
import runpy
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[1]
API = runpy.run_path(str(ROOT / "scripts/verify-android-source-parts.py"))


def carrier(name, parts, data_bytes):
    frames = [f"ur:bytes/{name}/{index:04d}" for index in range(parts)]
    value = {
        "schema": "seal.source-part-carrier.v1", "syntheticOnly": True,
        "frames": frames, "primarySourceParts": parts, "fragmentDataBytes": data_bytes,
    }
    return json.dumps(value, indent=2).encode()


class AndroidSourcePartTests(unittest.TestCase):
    def evidence(self):
        cases = []
        for index, (identifier, parts, delivered, accepted) in enumerate((
            ("at_source_limit", 128, 128, True),
            ("over_source_limit", 129, 1, False),
            ("recovery_request", 104, 104, True),
        )):
            cases.append({
                "id": identifier,
                "terminal": "review_cancelled" if accepted else "resource_limit_rejected",
                "sourceParts": parts, "deliveredFrames": delivered,
                "ownerHandle": f"{index + 1:064x}", "freshOwner": True,
                "nativeResponsesValidated": True, "uiObserved": True,
                "resourceLimitError": not accepted, "resourceLimitCopy": not accepted,
                "reviewMatchedExpected": accepted,
                "requestOwnersAfter": 0, "cameraOwnersAfter": 0,
                "cameraStarts": 1, "cameraStops": 1,
                "reviewProtectedReads": 1 if accepted else 0,
                "reviewNativeCalls": 1 if accepted else 0,
                "signProtectedReads": 0, "finishCalls": 0, "renderCalls": 0,
                "responseRetained": False, "frameRetained": False, "cleanupFault": False,
            })
        return {
            "schema": "seal.android-source-part-boundary.v1",
            "syntheticCustodyOnly": True, "decodedFramesInjected": True,
            "fixtureSchema": "seal.source-part-boundary-fixtures.v1",
            "sourceCase": "test-immediate-17", "requestSha256": API["REQUEST_SHA256"],
            "expectedReviewSha256": API["REVIEW_SHA256"],
            "sameCanonicalRequestForEveryCarrier": True,
            "callbackKind": "native_camera_frame", "cases": cases,
        }

    def test_exact_app_evidence_contract_passes(self):
        self.assertEqual(API["verify_evidence"](self.evidence()), self.evidence())

    def test_first_frame_rejection_and_cleanup_are_mandatory(self):
        for mutate in (
            lambda value: value["cases"][1].__setitem__("deliveredFrames", 129),
            lambda value: value["cases"][1].__setitem__("resourceLimitError", False),
            lambda value: value["cases"][1].__setitem__("resourceLimitCopy", False),
            lambda value: value["cases"][1].__setitem__("reviewProtectedReads", 1),
            lambda value: value["cases"][2].__setitem__("requestOwnersAfter", 1),
            lambda value: value["cases"][0].__setitem__("finishCalls", 1),
            lambda value: value["cases"][0].__setitem__("reviewMatchedExpected", False),
            lambda value: value["cases"][2].__setitem__(
                "ownerHandle", value["cases"][0]["ownerHandle"],
            ),
        ):
            evidence = self.evidence()
            mutate(evidence)
            with self.assertRaises(RuntimeError):
                API["verify_evidence"](evidence)

    def test_transport_material_is_forbidden_from_evidence(self):
        evidence = self.evidence()
        evidence["cases"][0]["frames"] = ["ur:bytes/secret"]
        with self.assertRaisesRegex(RuntimeError, "shape|transport"):
            API["verify_evidence"](evidence)

    def test_apk_must_contain_only_exact_generated_fixture_files(self):
        files = {"manifest.json": b"manifest", "request.cbor": b"request"}
        with tempfile.TemporaryDirectory() as temporary:
            apk = Path(temporary) / "app.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                for name, value in files.items():
                    archive.writestr("assets/source-part-boundary/" + name, value)
            API["verify_apk"](apk, files)
            with zipfile.ZipFile(apk, "a") as archive:
                archive.writestr("assets/source-part-boundary/unexpected", b"x")
            with self.assertRaisesRegex(RuntimeError, "inventory"):
                API["verify_apk"](apk, files)

    def test_gradle_and_adapter_keep_the_lane_isolated_and_use_the_shared_parser(self):
        gradle = (ROOT / "app/android/app/build.gradle.kts").read_text()
        activity = (ROOT / "app/android/app/src/e2e/kotlin/com/chainapsis/seal/E2EMainActivity.kt").read_text()
        view = (ROOT / "app/android/app/src/e2e/kotlin/com/chainapsis/seal/E2EReviewQrView.kt").read_text()
        instrumentation = (ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/chainapsis/seal/RecoveryInstrumentation.kt").read_text()
        self.assertIn('providers.gradleProperty("sealSourcePartBoundaryE2e")', gradle)
        conditional = gradle.split("if (sourcePartBoundaryE2e.get()) {", 1)[1]
        self.assertIn("addGeneratedSourceDirectory", conditional)
        self.assertIn('"source-part-boundary-fixtures"', gradle)
        self.assertIn("CameraFramePolicy.nativePayload", view)
        self.assertIn("activity.dispatchCameraFrame(admission, payload)", view)
        self.assertNotIn("NativeBridge.call(payload)", view)
        self.assertIn("val boundaryErrorCaptured = response?.let", view)
        self.assertIn("if (!boundaryErrorCaptured) recordResponse", view)
        self.assertIn("if (activity.intakeBudgetInput == null && activity.byteBoundaryInput == null) captures.response", view)
        self.assertIn("sourcePartBoundaryScenario", activity)
        self.assertIn('lane == "source-part-boundary"', instrumentation)
        self.assertIn('response.getInt("uniqueFragments") == 0', instrumentation)
        self.assertIn('response.getInt("expectedFragments") == 0', instrumentation)
        self.assertIn('response.getInt("uniqueFragments") == index + 1', instrumentation)
        self.assertIn('response.getString("error") == "resource_limit"', instrumentation)
        self.assertIn('capture.getJSONObject("final").getString("error") == "resource_limit"', instrumentation)
        self.assertIn(
            'This request exceeds the supported limits. Return to Vizor to prepare a new request.',
            instrumentation,
        )


if __name__ == "__main__":
    unittest.main()
