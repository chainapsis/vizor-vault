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
    frames = [f"ur:vv-round-request/{name}/{index:04d}" for index in range(parts)]
    value = {
        "schema": "seal.source-part-carrier.v1", "syntheticOnly": True, "urType": "vv-round-request",
        "frames": frames, "primarySourceParts": parts, "fragmentDataBytes": data_bytes,
    }
    return json.dumps(value, indent=2).encode()


class AndroidSourcePartTests(unittest.TestCase):
    def evidence(self):
        cases = []
        for index, (identifier, parts, delivered, accepted) in enumerate((
            ("at_source_limit", 180, 180, True),
            ("over_source_limit", 181, 1, False),
            ("recovery_request", 83, 83, True),
        )):
            cases.append({
                "id": identifier,
                "terminal": "review_cancelled" if accepted else "resource_limit_rejected",
                "sourceParts": parts, "deliveredFrames": delivered,
                "ownerHandle": f"{index + 1:064x}", "freshOwner": True,
                "nativeResponsesValidated": True, "uiObserved": True,
                "roundReviewHeaderValidated": accepted, "legacySpendReviewCalls": 0,
                "resourceLimitError": not accepted, "resourceLimitCopy": not accepted,
                "reviewMatchedExpected": accepted,
                "requestOwnersAfter": 0, "cameraOwnersAfter": 0,
                "cameraStarts": 1, "cameraStops": 1,
                "reviewProtectedReads": 0,
                "reviewNativeCalls": int(accepted),
                "signProtectedReads": 0, "finishCalls": 0, "renderCalls": 0,
                "responseRetained": False, "frameRetained": False, "cleanupFault": False,
            })
        return {
            "schema": "vault.android-source-part-boundary.v1",
            "syntheticCustodyOnly": True, "decodedFramesInjected": True,
            "fixtureSchema": "seal.source-part-boundary-fixtures.v2",
            "sourceBuilder": "public-testnet-account-export-orchard-transparent-signing-round-v1",
            "accountCommitment": API["ACCOUNT_COMMITMENT"], "requestSha256": API["REQUEST_SHA256"],
            "reviewOracleSha256": API["REVIEW_ORACLE_SHA256"],
            "sameCanonicalRequestForEveryCarrier": True,
            "callbackKind": "native_camera_frame", "cases": cases,
        }

    def test_exact_app_evidence_contract_passes(self):
        self.assertEqual(API["verify_evidence"](self.evidence()), self.evidence())

    def test_first_frame_rejection_and_cleanup_are_mandatory(self):
        for mutate in (
            lambda value: value["cases"][1].__setitem__("deliveredFrames", 181),
            lambda value: value["cases"][1].__setitem__("resourceLimitError", False),
            lambda value: value["cases"][1].__setitem__("resourceLimitCopy", False),
            lambda value: value["cases"][1].__setitem__("reviewProtectedReads", 1),
            lambda value: value["cases"][2].__setitem__("requestOwnersAfter", 1),
            lambda value: value["cases"][0].__setitem__("reviewNativeCalls", 0),
            lambda value: value["cases"][1].__setitem__("reviewNativeCalls", 1),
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

    def test_neutral_limit_rejection_observes_home_without_a_request_close(self):
        source = (ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt").read_text()
        lane = source.split("private fun runSourcePartBoundary(", 1)[1].split("\n    private fun", 1)[0]
        scan = lane.split('stage = "source-part boundary ${scenario.wireName} scan"', 1)[1]
        rejection = scan.split("if (scenario == SourcePartBoundaryScenario.OVER_SOURCE_LIMIT) {", 1)[1].split("} else {", 1)[0]
        self.assertIn(
            '"This request exceeds the supported limits. Return to Vizor Wallet to prepare a new request."',
            rejection,
        )
        self.assertIn("awaitAppFaultRetired(activity)", rejection)
        self.assertIn("awaitSharedSpendHome()", rejection)
        self.assertLess(rejection.index("awaitFlutter("), rejection.index("awaitSharedSpendHome()"))
        self.assertNotIn("clickFlutter(", rejection)
        home = source.split("private fun awaitSharedSpendHome(", 1)[1].split("\n    private fun", 1)[0]
        self.assertIn('awaitReachableHomeActions()', home)
        actions = source.split("private fun awaitReachableHomeActions()", 1)[1].split("\n    private fun", 1)[0]
        self.assertIn(
            'for (id in listOf(FlutterControlId.HOME_CONNECT_WALLET, FlutterControlId.ACTION_SCAN_REQUEST))',
            actions,
        )
        self.assertIn('awaitFlutterActions(id)', actions)
        self.assertIn('check(found)', actions)
        self.assertIn('check(flutterScreenNode(FlutterScreenId.HOME)?.isVisibleToUser == true)', actions)
        self.assertNotIn('awaitFlutterActions("Scan request", "Connect a wallet app")', home)
        self.assertIn("activity.lastInventoryState == VaultInventoryState.LOCKED", home)
        self.assertIn('runtime.getInt("ownerCount") == 0', home)
        self.assertIn('!runtime.getBoolean("cleanupFault")', home)

    def test_cleanup_poll_reuses_await_main_dispatch(self):
        source = (ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt").read_text()
        await_body = source.split("private fun await(predicate:", 1)[1].split("\n    private fun", 1)[0]
        self.assertIn("mainNow { done = predicate() }", await_body)
        self.assertIn("repeat(300)", await_body)
        self.assertIn("Thread.sleep(50)", await_body)
        lane = source.split("private fun runSourcePartBoundary(", 1)[1].split("\n    private fun", 1)[0]
        witness = lane.index("val captures = activity.unifiedCaptures.sourcePartsSnapshot()")
        poll = lane[lane.rfind("await {", 0, witness):lane.index("val runtime = mainValue", witness)]
        self.assertTrue(poll.startswith("await {"))
        self.assertNotRegex(
            poll, r"\b(?:mainValue|mainNow|runOnMainSync)\s*(?:\{|\()",
            "await already runs its predicate on Main; the cleanup poll must not dispatch Main again",
        )
        for condition in (
            "captures.length() == 1",
            'captures.getJSONObject(0).optBoolean("capturePresentationReleased")',
            '!activity.unifiedRuntimeDiagnostic().getBoolean("ownerPresent")',
            'activity.appFaultRuntimeDiagnostic().getInt("cameraOwnersAfter") == 0',
        ):
            self.assertIn(condition, poll)

    def test_gradle_and_adapter_keep_the_lane_isolated_and_use_the_shared_parser(self):
        gradle = (ROOT / "app/android/app/build.gradle.kts").read_text()
        activity = (ROOT / "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EMainActivity.kt").read_text()
        view = (ROOT / "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EReviewQrView.kt").read_text()
        instrumentation = (ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt").read_text()
        self.assertIn('providers.gradleProperty("vaultSourcePartBoundaryE2e")', gradle)
        conditional = gradle.split("if (sourcePartBoundaryE2e.get()) {", 1)[1]
        self.assertIn("addGeneratedSourceDirectory", conditional)
        self.assertIn('"source-part-boundary-fixtures"', gradle)
        self.assertIn("CameraFramePolicy.nativePayload", view)
        self.assertIn("activity.dispatchCameraFrame(consumer, payload)", view)
        self.assertNotIn("NativeBridge.call(payload)", view)
        self.assertNotIn("boundaryErrorCaptured", view)
        self.assertIn("response?.let { recordFrameResult(index + 1, it) }", view)
        self.assertIn("try { receiveResponse(index, consumer, response) }", view)
        error_path = view.split("private fun receiveResponse", 1)[1].split("val sharedFinal", 1)[0]
        self.assertEqual(error_path.count("recordResponse(response, true)"), 1)
        self.assertIn("captureRecord.noteFailure(reason)", error_path)
        self.assertIn("activity.cancelCaptureConsumer(captureRecord, consumer, reason)", error_path)
        self.assertIn("captureRecord.close", error_path)
        self.assertIn("if (activity.intakeBudgetInput == null && activity.byteBoundaryInput == null", view)
        self.assertIn("check(activity.intakeBudgetInput == null && activity.byteBoundaryInput == null)", view)
        self.assertIn("fun sourcePartsSnapshot()", view)
        rebound = view.split("private fun sourcePartRebound", 1)[1].split("fun sourcePartFrameResult", 1)[0]
        self.assertIn("check(record === activeRecord)", rebound)
        self.assertIn("record.selectedMailbox).read(binding", rebound)
        self.assertIn('snapshot["revision"] == 1', rebound)
        self.assertIn('progress["uniqueFragments"] == 1', rebound)
        self.assertIn("binding.captureGeneration == record.source.admission.generation", rebound)
        self.assertIn("binding.consumerEpoch == record.consumerEpoch", rebound)
        self.assertIn("activity.unifiedCaptures.sourcePartFrameResult(captureRecord, ordinal, bytes)", view)
        release = view.split("private fun sourcePartReleased", 1)[1].split("fun viewCreated", 1)[0]
        self.assertIn('checkNotNull(record.failure).name.lowercase(Locale.ROOT)', release)
        self.assertIn('evidence.put("finalMailbox", JSONObject(checkNotNull(snapshot)))', release)
        self.assertIn("val weakRecord = WeakReference(record)", release)
        self.assertIn('released.closedAndDrained', release)
        self.assertIn('released.presentationReleased', release)
        self.assertIn('released.hasCleanupFault', release)
        self.assertIn("weakRecord.clear()", release)
        self.assertIn("sourcePartBoundaryScenario", activity)
        self.assertIn('lane == "source-part-boundary"', instrumentation)
        boundary = instrumentation.split("private fun runSourcePartBoundary", 1)[1].split("private fun awaitAppFaultRetired", 1)[0]
        self.assertIn("activity.unifiedCaptures.sourcePartsSnapshot()", boundary)
        self.assertNotIn("activity.requestCaptures.snapshot()", boundary)
        self.assertIn('neutral.getInt("ordinal") == 1', boundary)
        self.assertIn('neutral.getJSONObject("progress").getInt("uniqueFragments") == 1', boundary)
        self.assertIn('response.getInt("ordinal") == index + 2', boundary)
        self.assertIn('check(tails.length() == delivered - 1)', boundary)
        final_tail = boundary.split("if (index == tails.length() - 1) {", 1)[1].split("} else {", 1)[0]
        self.assertIn('check(response.getInt("uniqueFragments") == delivered)', final_tail)
        self.assertIn('check(response.getInt("expectedFragments") == delivered)', final_tail)
        self.assertNotIn("== 0", final_tail)
        self.assertIn('completed.getInt("revision") == delivered && completed.getBoolean("consumed")', boundary)
        self.assertIn('completed.getString("phase") == "scanReady"', boundary)
        self.assertIn('neutral.getString("failure") == "resource_limit"', boundary)
        self.assertIn('check(tails.length() == 0)', boundary)
        self.assertIn('!capture.has("selectedHandle")', boundary)
        self.assertIn('check(capture.getBoolean("captureClosedAndDrained"))', boundary)
        self.assertIn('check(capture.getBoolean("capturePresentationReleased"))', boundary)
        self.assertIn('check(!capture.getBoolean("captureCleanupFault"))', boundary)
        self.assertIn('check(!unified.getBoolean("ownerPresent"))', boundary)
        self.assertIn('runtime.getInt("cameraOwnersAfter") == 0', boundary)
        self.assertIn('expectedClosure.forEachIndexed', boundary)
        self.assertIn('Return to Vizor Wallet to prepare a new request.', boundary)
        self.assertIn('awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review transactions")', boundary)
        self.assertIn("activity::signingRoundReviewSnapshot", boundary)
        self.assertIn('runtime.getInt("reviewNativeCalls") == if (accepted) 1 else 0', boundary)
        self.assertNotIn('awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review migration")', boundary)
        self.assertNotIn('awaitFlutter("Review transactions")', boundary)
        self.assertNotIn('awaitFlutter("Review migration")', boundary)



if __name__ == "__main__":
    unittest.main()
