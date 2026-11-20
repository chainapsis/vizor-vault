#!/usr/bin/env python3
"""Pure verifier mutation tests for the iOS signing-fault lane."""
import copy
import importlib.util
import json
from pathlib import Path
import plistlib
import sys
import tempfile
from types import SimpleNamespace
import unittest

SCRIPT = Path(__file__).with_name("verify-ios-signing-fault-e2e.py")
spec = importlib.util.spec_from_file_location("ios_signing_fault_verifier", SCRIPT)
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)


def evidence(case):
    counters = dict(zip(verifier.COUNTERS, verifier.EXPECTED_COUNTERS[case]))
    sources = verifier.EXPECTED_AUTH_SOURCES[case]
    auth = []
    for sequence, source in enumerate(sources, 1):
        auth += [{"sequence": sequence, "event": "presented"},
                 {"sequence": sequence, "event": "resolved", "source": source}]
    def snapshot(witness, owner, phase, *, response=False, frames=False, camera=False, busy=False):
        return {"witness": witness, "source": "NativeBridge.appE2ERuntimeSnapshot",
                "sharedOwner": owner, "sharedPhase": phase,
                "responseLeaseRetained": response, "framesRetained": frames,
                "cleanupFault": False, "cameraOwner": camera, "vaultBusy": busy}
    snapshots = []
    if "held_sign" in case:
        snapshots.append(snapshot("held", True, "authorizing", busy=True))
    if case != "camera_permission_denied":
        if case == "consumed_lease_replay":
            snapshots.append(snapshot(
                "responseVisible", True, "responded", response=True, frames=True))
        snapshots.append(snapshot("retiring", True, "retiring"))
        if case == "consumed_lease_replay":
            snapshots.append(snapshot("responseClosed", False, None))
        if case not in {"custody_missing_at_sign", "custody_corrupt_at_sign"}:
            snapshots.append(snapshot("replacementAccepted", True, "scanning", camera=True))
    snapshots.append(snapshot("drained", False, None))
    item = {
        "id": case, "terminal": verifier.TERMINALS[case],
        "actualEventSequence": list(verifier.REQUIRED_EVENTS[case]),
        "exactUiStrings": verifier.EXPECTED_UI[case],
        "permissionDialog": case == "camera_permission_denied",
        "actualCameraAuthorizationStatus": 2 if case == "camera_permission_denied" else 3,
        "inputFramesSha256": (None if case == "camera_permission_denied"
                              else verifier.VALID_FRAMES_SHA256),
        "oldCompletionAffectedReplacement": False if case == "background_held_sign_completion" else None,
        "configuredDeadlineMs": 120000 if case == "expired_held_sign_completion" else None,
        "releasedAfterDeadline": case == "expired_held_sign_completion",
        "replayStatus": 6 if case == "consumed_lease_replay" else None,
        "replayResponseBytes": 0 if case == "consumed_lease_replay" else None,
        "heldPhase": 8 if "held_sign" in case else None,
        "heldNativeRemainingMs": 120000 if "held_sign" in case else None,
        "heldElapsedMs": 120250 if case == "expired_held_sign_completion" else (500 if case == "background_held_sign_completion" else None),
        "runtimeSnapshots": snapshots,
        "finishDeliveryObservations": ([{
            "source": "IOSSharedSpendCoordinator.finishProtected.completion",
            "stage": "callback", "primaryOwner": True,
            "accepted": case == "expired_held_sign_completion",
            "outcome": "failure",
        }] if "held_sign" in case else []),
        "authenticationEvents": auth,
    }
    item.update(counters)
    return {"schema": "vault.ios-signing-faults.v1", "syntheticCustodyOnly": True,
            "osInvalidationCoverage": "unavailable", "runId": "a" * 64,
            "nonce": "b" * 64, "case": item}


class VerifyEvidenceTests(unittest.TestCase):
    def test_accepts_all_exact_cases(self):
        for case in verifier.CASE_ORDER:
            with self.subTest(case=case): verifier.verify_case_evidence(evidence(case), case, "a" * 64)

    def rejected(self, case, mutation):
        value = evidence(case); mutation(value)
        with self.assertRaises(RuntimeError): verifier.verify_case_evidence(value, case, "a" * 64)

    def test_rejects_missing_extra_and_reordered_events(self):
        case = "background_held_sign_completion"
        self.rejected(case, lambda x: x["case"]["actualEventSequence"].pop())
        self.rejected(case, lambda x: x["case"].__setitem__("extra", True))
        self.rejected(case, lambda x: x["case"].__setitem__("actualEventSequence", list(reversed(x["case"]["actualEventSequence"]))))

    def test_rejects_counter_status_and_auth_forgery(self):
        self.rejected("sign_auth_denied", lambda x: x["case"].__setitem__("signNativeCalls", 1))
        self.rejected("consumed_lease_replay", lambda x: x["case"].__setitem__("replayStatus", 0))
        self.rejected("review_auth_denied", lambda x: x["case"]["authenticationEvents"][1].__setitem__("source", "allow"))

    def test_rejects_missing_wrong_or_typed_camera_authorization(self):
        self.rejected("camera_permission_denied", lambda x: x["case"].pop("actualCameraAuthorizationStatus"))
        self.rejected("camera_permission_denied", lambda x: x["case"].__setitem__("actualCameraAuthorizationStatus", 3))
        self.rejected("review_auth_denied", lambda x: x["case"].__setitem__("actualCameraAuthorizationStatus", 2))
        self.rejected("sign_auth_denied", lambda x: x["case"].__setitem__("actualCameraAuthorizationStatus", True))
        self.rejected("sign_auth_denied", lambda x: x["case"].__setitem__("inputFramesSha256", "0" * 64))
        self.rejected("camera_permission_denied", lambda x: x["case"].__setitem__(
            "inputFramesSha256", verifier.VALID_FRAMES_SHA256))

    def test_rejects_forged_deadline_and_late_completion(self):
        self.rejected("expired_held_sign_completion", lambda x: x["case"].__setitem__("heldElapsedMs", 120249))
        self.rejected("expired_held_sign_completion", lambda x: x["case"].__setitem__("releasedAfterDeadline", False))
        self.rejected("background_held_sign_completion", lambda x: x["case"].__setitem__("oldCompletionAffectedReplacement", True))
        self.rejected("background_held_sign_completion", lambda x: x["case"]["finishDeliveryObservations"][0].__setitem__("accepted", True))
        self.rejected("expired_held_sign_completion", lambda x: x["case"]["finishDeliveryObservations"][0].__setitem__("accepted", False))
        self.rejected("expired_held_sign_completion", lambda x: x["case"]["finishDeliveryObservations"][0].__setitem__("outcome", "success"))
        self.rejected("expired_held_sign_completion", lambda x: x["case"]["finishDeliveryObservations"][0].__setitem__("outcome", "expired"))
        self.rejected("expired_held_sign_completion", lambda x: x["case"]["finishDeliveryObservations"].pop())
        self.rejected("expired_held_sign_completion", lambda x: x["case"].__setitem__(
            "actualEventSequence", ["inputFramesFullOwner", "signNativeSuccess",
                                    "finishResponseHeld", "expiredResponseRejected",
                                    "finishResponseReleased", "inputFramesFirstFragmentOwner"]))

    def test_rejects_incomplete_owner_drain_and_sensitive_material(self):
        self.rejected("response_render_rejected", lambda x: x["case"]["runtimeSnapshots"][-1].__setitem__("vaultBusy", True))
        self.rejected("response_render_rejected", lambda x: x["case"].__setitem__("payload", "secret"))
        self.rejected("consumed_lease_replay", lambda x: x["case"]["runtimeSnapshots"][-1].__setitem__("responseLeaseRetained", True))

    def test_rejects_missing_or_forged_actual_observation(self):
        self.rejected("sign_auth_denied", lambda x: x["case"].__setitem__("runtimeSnapshots", []))
        self.rejected("sign_auth_denied", lambda x: x["case"]["runtimeSnapshots"][-1].__setitem__("source", "constant"))
        self.rejected("sign_auth_denied", lambda x: x["case"]["runtimeSnapshots"][0].__setitem__("sharedPhase", "reviewing"))

    def test_rejects_missing_or_forged_replay_response_observation(self):
        self.rejected("consumed_lease_replay", lambda x: x["case"]["runtimeSnapshots"].__setitem__(
            slice(None), [item for item in x["case"]["runtimeSnapshots"]
                          if item["witness"] != "responseVisible"]))
        self.rejected("consumed_lease_replay", lambda x: x["case"]["runtimeSnapshots"].__setitem__(
            slice(None), [item for item in x["case"]["runtimeSnapshots"]
                          if item["witness"] != "responseClosed"]))
        self.rejected("consumed_lease_replay", lambda x: next(
            item for item in x["case"]["runtimeSnapshots"]
            if item["witness"] == "responseVisible").__setitem__("sharedPhase", "retiring"))
        self.rejected("consumed_lease_replay", lambda x: next(
            item for item in x["case"]["runtimeSnapshots"]
            if item["witness"] == "responseClosed").__setitem__("responseLeaseRetained", True))
        self.rejected("consumed_lease_replay", lambda x: x["case"].__setitem__(
            "runtimeSnapshots", list(reversed(x["case"]["runtimeSnapshots"]))))

    def test_rejects_replacement_witness_after_typed_custody_fault(self):
        for case in ("custody_missing_at_sign", "custody_corrupt_at_sign"):
            self.rejected(case, lambda x: x["case"]["runtimeSnapshots"].insert(-1, {
                "witness": "replacementAccepted", "source": "NativeBridge.appE2ERuntimeSnapshot",
                "sharedOwner": True, "sharedPhase": "scanning",
                "responseLeaseRetained": False, "framesRetained": False,
                "cleanupFault": False, "cameraOwner": True, "vaultBusy": False,
            }))

    def test_rejects_boolean_as_integer(self):
        self.rejected("review_auth_denied", lambda x: x["case"].__setitem__("reviewKeyLoadAttempts", True))


class OutputBoundaryTests(unittest.TestCase):
    def test_manifest_injects_exact_selector_run_id_and_nonce(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / "RunnerAppE2E_test.xctestrun"
            destination = root / "RunnerAppE2E_test-signing-fault-camera.xctestrun"
            manifest = {
                "RunnerAppUITests": {
                    "TestHostPath": "__TESTROOT__/RunnerAppUITests-Runner.app",
                    "UITargetAppPath": "__TESTROOT__/Runner.app",
                    "EnvironmentVariables": {"KEEP": "runner", "VAULT_IOS_SIGNING_FAULT_RUN_ID": "stale"},
                    "TestingEnvironmentVariables": {"KEEP_TEST": "runner", "VAULT_IOS_SIGNING_FAULT_NONCE": "stale"},
                    "UITargetAppEnvironmentVariables": {"KEEP_APP": "app", "VAULT_IOS_SIGNING_FAULT_RUN_ID": "stale"},
                    "OnlyTestIdentifiers": ["Other/test"],
                    "SkipTestIdentifiers": ["AppFlowUITests/testIOSSigningFaultBatch"],
                    "UITargetAppCommandLineArguments": ["--stale"],
                },
                "__xctestrun_metadata__": {"FormatVersion": 1},
            }
            original.write_bytes(plistlib.dumps(manifest))
            run_id, nonce = "a" * 64, "b" * 64
            original_hash, effective_hash = verifier.inject_test_manifest(
                original, destination, verifier.CAMERA_SELECTOR, run_id, nonce)
            self.assertEqual(original_hash, verifier.sha256(original.read_bytes()))
            self.assertEqual(effective_hash, verifier.sha256(destination.read_bytes()))
            target = plistlib.loads(destination.read_bytes())["RunnerAppUITests"]
            self.assertEqual(target["OnlyTestIdentifiers"], [
                "AppFlowUITests/testIOSSigningFaultCameraPermissionDenied"])
            self.assertNotIn("SkipTestIdentifiers", target)
            for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                self.assertEqual(target[key]["VAULT_IOS_SIGNING_FAULT_RUN_ID"], run_id)
                self.assertEqual(target[key]["VAULT_IOS_SIGNING_FAULT_NONCE"], nonce)
            self.assertNotIn("VAULT_IOS_SIGNING_FAULT_RUN_ID", target["UITargetAppEnvironmentVariables"])
            self.assertNotIn("VAULT_IOS_SIGNING_FAULT_NONCE", target["UITargetAppEnvironmentVariables"])
            self.assertEqual(target["TestHostPath"], "__TESTROOT__/RunnerAppUITests-Runner.app")
            self.assertEqual(target["UITargetAppPath"], "__TESTROOT__/Runner.app")
            self.assertEqual(target["UITargetAppCommandLineArguments"], [])

    def test_manifest_copy_is_same_parent_fresh_and_command_does_not_build(self):
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as other:
            root = Path(directory)
            original = root / "RunnerAppE2E_test.xctestrun"
            original.write_bytes(plistlib.dumps({
                "RunnerAppUITests": {}, "__xctestrun_metadata__": {"FormatVersion": 1}}))
            run_id, nonce = "a" * 64, "b" * 64
            outside = Path(other) / "effective.xctestrun"
            with self.assertRaisesRegex(RuntimeError, "new and beside"):
                verifier.inject_test_manifest(
                    original, outside, verifier.BATCH_SELECTOR, run_id, nonce)
            existing = root / "existing.xctestrun"; existing.write_text("occupied")
            with self.assertRaisesRegex(RuntimeError, "new and beside"):
                verifier.inject_test_manifest(
                    original, existing, verifier.BATCH_SELECTOR, run_id, nonce)
            result = root / "result.xcresult"
            command = verifier.test_command(
                original, "12345678-1234-1234-1234-123456789ABC",
                verifier.BATCH_SELECTOR, result)
            self.assertEqual(command[:4], ["xcodebuild", "test-without-building", "-xctestrun", original])
            self.assertNotIn("test", command)
            self.assertNotIn("build-for-testing", command)
            self.assertIn("-only-testing:" + verifier.BATCH_SELECTOR, command)

    def test_full_and_replay_execution_scopes_are_exact(self):
        cases, selectors = verifier.execution_scope(None)
        self.assertEqual(cases, verifier.CASE_ORDER)
        self.assertEqual(selectors, (
            (verifier.CAMERA_SELECTOR, "camera", 900),
            (verifier.BATCH_SELECTOR, "batch", 1800),
        ))
        cases, selectors = verifier.execution_scope("consumed_lease_replay")
        self.assertEqual(cases, ("consumed_lease_replay",))
        self.assertEqual(selectors, ((verifier.REPLAY_SELECTOR, "replay", 900),))
        with self.assertRaises(RuntimeError):
            verifier.execution_scope("expired_held_sign_completion")

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / "RunnerAppE2E_test.xctestrun"
            destination = root / "RunnerAppE2E_test-signing-fault-replay.xctestrun"
            original.write_bytes(plistlib.dumps({
                "RunnerAppUITests": {}, "__xctestrun_metadata__": {"FormatVersion": 1}}))
            verifier.inject_test_manifest(
                original, destination, verifier.REPLAY_SELECTOR, "a" * 64, "b" * 64)
            target = plistlib.loads(destination.read_bytes())["RunnerAppUITests"]
            self.assertEqual(target["OnlyTestIdentifiers"], [
                "AppFlowUITests/testIOSSigningFaultConsumedLeaseReplay"])

    def test_finish_delivery_observation_is_linked_to_coordinator_guard(self):
        source = """
        finishProtected(review.binding, current.deadline, current.storageOwner) { result in
          let deliveryAccepted = self.operation === current && current.phase == .authorizing
          IOSSigningFaultE2E.observeFinishDelivery(
            id: current.id, accepted: deliveryAccepted, succeeded: deliverySucceeded)
          guard deliveryAccepted else {
          switch self.phase(lease, expected: 8) {
          IOSSigningFaultE2E.observeFinishPhaseRejection(
            id: current.id, code: self.sharedErrorCode(failure))
          response.close(); self.retire(current, failure); return
        """
        adapter = """
        let result = call()
        finishResponsesHeld += 1
        finishResponsesReleased += 1; record("finishResponseReleased")
        return result
        selected == "expired_held_sign_completion" && code == "expired"
        record("expiredResponseRejected")
        case "error":
          record("someOtherError")
        case "revoked":
          if selected == "review_auth_denied" && id == primaryOwner {
            record("reviewAuthenticationRevoked")
          } else if selected == "sign_auth_denied" && id == primaryOwner {
            record("signAuthenticationRevoked")
          }
        default:
        subdirectory: "vault-app-e2e/intake-faults/valid-current-request"
        info.st_size == 8265 && info.st_size <= 96 * 1024
        digest == "0a5d8c85701879714ac77c122c5fff048827a8e896c50d8f800e853dbf4f0be8"
        frames.count == 5 && frames.allSatisfy
        inputFramesSha256 = digest
        record("inputFramesFullOwner")
        record("inputFramesFirstFragmentOwner")
        return [frames[0]]
        selected == "consumed_lease_replay"
        !replayResponseVisible && !replayResponseClosed
        value.sharedOwner && value.sharedPhase == "responded"
        value.responseLeaseRetained && value.framesRetained
        replayResponseVisible = true
        record("firstResponseVisible")
        replayResponseVisible && !replayResponseClosed
        !value.sharedOwner && value.sharedPhase == nil
        !value.responseLeaseRetained && !value.framesRetained
        replayResponseClosed = true
        terminal = "response_acknowledged"
        record("firstResponseDisplayedAndClosed")
        precondition(raw.hasPrefix(prefix))
        CFNotificationName("\(prefix)\(action)-written" as CFString)
        """
        consumer = """
        IOSSigningFaultE2E.cameraInput(owner: admission.handle)
        admission.purpose == .requestReview && signingInput == nil
        IOSAppE2E.configureIntakeFault(admission: admission)
        if let signingInput {
        frames = signingInput
        fixture = "request-frames"
        """
        ui = """
        XCTAssertEqual(scenario, "consumed_lease_replay")
        waitForScreen(identifier: "vault.screen.response", expectedText: "Step 2 of 2")
        let responseQr = waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
        XCTAssertTrue(responseQr.label.hasPrefix("Signed response QR frame "))
        try captureSigningFaultObservation("response-visible")
        tap(identifier: "vault.response.done")
        waitForLockedHome()
        try captureSigningFaultObservation("response-closed")
        try proveSigningFaultReplacement(fromHome: true)
        let prefix = "com.keplr.vizor.vault.signing-fault.\(runId).\(nonce)."
        DarwinSignal(test: self, name: prefix + action + "-written")
        DarwinSignal.post(prefix + action)
        """
        verifier.verify_producer_linkage(source, adapter, consumer, ui)
        for original, replacement in (
            ('XCTAssertTrue(responseQr.label.hasPrefix("Signed response QR frame "))', ''),
            ('Signed response QR frame ', 'Account QR frame '),
            ('vault.qr.response.frame.', 'vault.qr.account.frame.'),
        ):
            with self.subTest(response_witness=replacement):
                self.assertIn(original, ui)
                with self.assertRaises(RuntimeError):
                    verifier.verify_producer_linkage(
                        source, adapter, consumer, ui.replace(original, replacement))
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source.replace(
                "IOSSigningFaultE2E.observeFinishDelivery(", "observeSomethingElse("), adapter, consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source.replace(
                "guard deliveryAccepted else {", "guard accepted else {"), adapter, consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter.replace(
                "finishResponsesReleased += 1", "finishResponsesReleased -= 1"), consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter.replace(
                'selected == "review_auth_denied" && id == primaryOwner',
                'selected == "review_auth_denied"'), consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter.replace(
                'case "error":\n          record("someOtherError")',
                'case "error":\n          if selected == "review_auth_denied" && id == primaryOwner {\n'
                '            record("reviewAuthenticationRevoked")\n          }').replace(
                '          if selected == "review_auth_denied" && id == primaryOwner {\n'
                '            record("reviewAuthenticationRevoked")\n          } else if',
                '          if'), consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter, consumer.replace(
                "IOSSigningFaultE2E.cameraInput(owner: admission.handle)", "legacyInput()"), ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter, consumer.replace(
                "admission.purpose == .requestReview && signingInput == nil",
                "admission.purpose == .requestReview"), ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter, consumer.replace(
                "frames = signingInput", "frames = legacyFrames"), ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter, consumer.replace(
                'fixture = "request-frames"',
                "IOSSigningFaultE2E.cameraOwnerBegan()\nfixture = \"request-frames\""), ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter.replace(
                "frames.count == 5", "frames.count == 6"), consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter.replace(
                'value.sharedOwner && value.sharedPhase == "responded"',
                'value.sharedPhase == "responded"'), consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter + '\nterminal = "response_acknowledged"',
                                             consumer, ui)
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter, consumer, ui.replace(
                'try captureSigningFaultObservation("response-visible")', "observeSelectedCase()"))
        with self.assertRaises(RuntimeError):
            verifier.verify_producer_linkage(source, adapter, consumer, ui.replace(
                'try captureSigningFaultObservation("response-closed")', "observeRenderCall()"))

    def test_main_rejects_resource_manifest_symlink_before_validation(self):
        original_argv = sys.argv
        original_verify_source = verifier.verify_source
        original_verify_linkage = verifier.verify_producer_linkage
        original_claim_output = verifier.claim_output
        original_validate = verifier.validate_owned_simulator
        validated = []
        try:
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                target = root / "manifest.json"
                target.write_text("{}")
                link = root / "manifest-link.json"
                link.symlink_to(target)
                verifier.verify_source = lambda *_: None
                verifier.verify_producer_linkage = lambda: None
                verifier.claim_output = lambda _: root
                verifier.validate_owned_simulator = lambda *args: validated.append(args)
                sys.argv = [str(SCRIPT), "--simulator", "12345678-1234-1234-1234-123456789ABC",
                            "--output", "unused", "--source-revision", "a" * 40,
                            "--source-tree", "b" * 40, "--resource-manifest", str(link),
                            "--resource-key", "ios_signing_fault_simulator",
                            "--resource-owner", "test-owner", "--fixture-root", str(root)]
                with self.assertRaisesRegex(RuntimeError, "Unsafe evidence file"):
                    verifier.main()
                self.assertEqual(validated, [])
        finally:
            sys.argv = original_argv
            verifier.verify_source = original_verify_source
            verifier.verify_producer_linkage = original_verify_linkage
            verifier.claim_output = original_claim_output
            verifier.validate_owned_simulator = original_validate

    def test_output_must_be_fresh_direct_artifact_child(self):
        with tempfile.TemporaryDirectory(dir=verifier.ROOT / "artifacts") as existing:
            with self.assertRaises(RuntimeError): verifier.claim_output(existing)
        with self.assertRaises(RuntimeError): verifier.claim_output("outside-signing-fault-output")

    def test_allowlist_is_exact(self):
        self.assertEqual(verifier.ALLOWED_CHANGES, {
            "app/ios/AppE2E/IOSSigningFaultE2E.swift", "app/ios/AppE2E/IOSAppE2E.swift",
            "app/ios/RunnerAppUITests/AppFlowUITests.swift", "app/ios/Runner.xcodeproj/project.pbxproj",
            "scripts/verify-ios-signing-fault-e2e.py", "scripts/test-verify-ios-signing-fault-e2e.py",
            "app/ios/Runner/NativeBridge.swift", "app/ios/Runner/SharedSpendCoordinator.swift",
        })

    def test_tcc_inspection_failure_is_not_absent(self):
        original = verifier.run
        class Result:
            returncode = 1
            stdout = ""
            stderr = "database unavailable"
        try:
            with tempfile.TemporaryDirectory() as directory:
                database = Path(directory) / "TCC.db"
                database.write_bytes(b"not-empty")
                verifier.run = lambda *args, **kwargs: Result()
                with self.assertRaisesRegex(RuntimeError, "before effects"):
                    verifier.simulator_sqlite(database, "SELECT 1;")
        finally:
            verifier.run = original

    def test_tcc_path_comes_from_exact_booted_simulator_inventory(self):
        simulator = "12345678-1234-1234-1234-123456789ABC"
        original = verifier.run
        try:
            with tempfile.TemporaryDirectory() as directory:
                data = Path(directory) / "Devices" / simulator / "data"
                database = data / "Library" / "TCC" / "TCC.db"
                database.parent.mkdir(parents=True)
                database.write_bytes(b"sqlite")
                device = {"udid": simulator, "state": "Booted", "isAvailable": True,
                          "dataPath": str(data)}
                inventory = {"devices": {"runtime": [device]}}
                verifier.run = lambda *args, **kwargs: SimpleNamespace(
                    returncode=0, stderr="", stdout=json.dumps(inventory))
                self.assertEqual(verifier.simulator_tcc_database(simulator), database)
                device["state"] = "Shutdown"
                with self.assertRaisesRegex(RuntimeError, "exact available Booted"):
                    verifier.simulator_tcc_database(simulator)
                device["state"] = "Booted"
                inventory["devices"]["other"] = [dict(device)]
                with self.assertRaisesRegex(RuntimeError, "absent or ambiguous"):
                    verifier.simulator_tcc_database(simulator)
        finally:
            verifier.run = original

    def test_tcc_query_uses_host_sqlite_readonly_and_exact_path(self):
        original = verifier.run
        commands = []
        try:
            with tempfile.TemporaryDirectory() as directory:
                database = Path(directory) / "TCC.db"
                database.write_bytes(b"sqlite")
                def fake_run(command, **kwargs):
                    commands.append(command)
                    return SimpleNamespace(returncode=0, stderr="", stdout="1\n")
                verifier.run = fake_run
                self.assertEqual(verifier.simulator_sqlite(database, "SELECT 1;"), "1\n")
                self.assertEqual(commands, [["/usr/bin/sqlite3", "-readonly", "-separator",
                                             "\x1f", database, "SELECT 1;"]])
                link = Path(directory) / "linked.db"
                link.symlink_to(database)
                with self.assertRaisesRegex(RuntimeError, "regular file"):
                    verifier.simulator_sqlite(link, "SELECT 1;")
        finally:
            verifier.run = original

    def test_failure_artifact_retains_execution_and_restoration_failures(self):
        with tempfile.TemporaryDirectory() as directory:
            verifier.write_failure(Path(directory), ValueError("test failed"),
                                   RuntimeError("restore failed"), True,
                                   partial_evidence_error=OSError("capture failed"))
            value = json.loads((Path(directory) / "failure.json").read_text())
            self.assertEqual(value["executionFailure"], "ValueError: test failed")
            self.assertEqual(value["restorationFailure"], "RuntimeError: restore failed")
            self.assertEqual(value["partialEvidenceFailure"], "OSError: capture failed")
            self.assertIs(value["restorationAttempted"], True)

    def test_partial_evidence_copies_only_fixed_existing_case_files(self):
        original = verifier.app_container
        try:
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                data = root / "data"; documents = data / "Documents"; documents.mkdir(parents=True)
                first, third = verifier.CASE_ORDER[0], verifier.CASE_ORDER[2]
                payloads = {first: b'{"partial":1}\n', third: b'{"partial":3}\n'}
                for case, payload in payloads.items():
                    (documents / f"vault-ios-signing-fault-{case}.json").write_bytes(payload)
                (documents / "unrelated.json").write_text("do not copy")
                output = root / "output"; output.mkdir()
                verifier.app_container = lambda simulator, kind: data
                index = verifier.capture_partial_case_evidence("SIMULATOR", output)
                self.assertEqual(index["accepted"], False)
                self.assertEqual([item["id"] for item in index["cases"]], [first, third])
                destination = output / "partial-case-evidence"
                self.assertFalse((destination / "unrelated.json").exists())
                for item in index["cases"]:
                    copied = (destination / item["file"]).read_bytes()
                    self.assertEqual(copied, payloads[item["id"]])
                    self.assertEqual(item["sha256"], verifier.sha256(copied))
                self.assertEqual(json.loads((destination / "index.json").read_text()), index)

                scoped = root / "scoped"; scoped.mkdir()
                scoped_index = verifier.capture_partial_case_evidence(
                    "SIMULATOR", scoped, (third,))
                self.assertEqual(scoped_index["requestedCases"], [third])
                self.assertEqual([item["id"] for item in scoped_index["cases"]], [third])
        finally:
            verifier.app_container = original

    def test_owned_simulator_requires_manifest_owner_and_actual_metadata(self):
        simulator = "12345678-1234-1234-1234-123456789ABC"
        record = {"id": simulator, "name": "Fresh Fault Simulator", "model": "iPhone 17e",
                  "runtime": "iOS 27.0", "owner": "root-task-owner",
                  "purpose": "isolated-software-acceptance"}
        inventory = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [{
            "udid": simulator, "name": record["name"], "state": "Booted", "isAvailable": True,
            "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17e"}]},
            "devicetypes": [{"identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17e",
                             "name": record["model"]}],
            "runtimes": [{"identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
                          "name": record["runtime"], "isAvailable": True}]}
        original = verifier.run
        verifier.run = lambda *args, **kwargs: SimpleNamespace(
            returncode=0, stderr="", stdout=json.dumps(inventory))
        try:
            with tempfile.TemporaryDirectory() as directory:
                manifest = Path(directory) / "resources.json"
                manifest.write_text(json.dumps({"ios_signing_fault_simulator": record}))
                digest, selected = verifier.validate_owned_simulator(
                    manifest, "ios_signing_fault_simulator", "root-task-owner", simulator)
                self.assertEqual(digest, verifier.sha256(manifest.read_bytes()))
                self.assertEqual(selected, record)
                with self.assertRaises(RuntimeError):
                    verifier.validate_owned_simulator(
                        manifest, "ios_signing_fault_simulator", "another-owner", simulator)
                changed = dict(record, purpose="shared")
                manifest.write_text(json.dumps({"ios_signing_fault_simulator": changed}))
                with self.assertRaises(RuntimeError):
                    verifier.validate_owned_simulator(
                        manifest, "ios_signing_fault_simulator", "root-task-owner", simulator)
                manifest.write_text(json.dumps({"ios_signing_fault_simulator": record}))
                inventory["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-27-0"][0]["name"] = "Wrong"
                with self.assertRaises(RuntimeError):
                    verifier.validate_owned_simulator(
                        manifest, "ios_signing_fault_simulator", "root-task-owner", simulator)
        finally:
            verifier.run = original


if __name__ == "__main__":
    unittest.main()
