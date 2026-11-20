#!/usr/bin/env python3
"""Focused host tests for the Android signing UI adapter."""
from __future__ import annotations

import copy
import importlib.util
import json
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest import mock
import zipfile


SCRIPT = Path(__file__).with_name("signing-ui-android.py")
SPEC = importlib.util.spec_from_file_location("signing_ui_android", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class SigningUiAndroidTest(unittest.TestCase):
    UR_TYPES = {
        "account": "abc-account",
        "roundRequest": "abc-round-request",
        "roundResponse": "abc-round-response",
    }
    REQUEST_COUNTS = {
        ("base-ordinary-ironwood", 0): 4,
        ("base-owned-transparent-two-round", 0): 5,
        ("base-owned-transparent-two-round", 1): 2,
        ("voting-single", 0): 6,
        ("voting-multi", 0): 8,
    }

    def setUp(self):
        self.owner = "01a13d5e-313d-7173-9125-976b5dfef950"
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.resources = self.root / "resources.json"
        self.resources.write_text(json.dumps({
            "owner": self.owner,
            "android_emulator": {"port": 5582, "name": "owned-avd"},
        }))

    def tearDown(self):
        self.temporary.cleanup()

    @classmethod
    def request_counts(cls, invocation):
        return [cls.REQUEST_COUNTS[item] for item in MODULE.EXPECTED_ROUNDS[invocation]]

    def test_case_groups_and_instrumentation_profiles_are_fixed(self):
        self.assertEqual(
            MODULE.CASES["android-ordinary-completion"]["invocations"],
            ("ordinary",),
        )
        self.assertEqual(
            MODULE.CASES["android-batch-completion"]["invocations"],
            ("continuation",),
        )
        self.assertEqual(
            MODULE.CASES["android-voting-completion"]["invocations"],
            ("voting-single", "voting-multi"),
        )
        target = [Path("adb"), "-s", "emulator-5582"]
        ordinary = MODULE.instrumentation_command(target, "ordinary")
        self.assertNotIn("signingRoundProfile", ordinary)
        for invocation in ("continuation", "voting-single", "voting-multi"):
            command = MODULE.instrumentation_command(target, invocation)
            index = command.index("signingRoundProfile")
            self.assertEqual(command[index + 1], invocation)
            self.assertEqual(command[-1], MODULE.TEST_ID)
            self.assertEqual(command.count(MODULE.TEST_ID), 1)

    def test_resource_contract_rejects_physical_before_tools_or_adb(self):
        with self.assertRaisesRegex(MODULE.AdapterError, "refuses physical"):
            MODULE.load_resources(
                self.resources, self.owner, "physical-device", "owned-avd")
        with self.assertRaisesRegex(MODULE.AdapterError, "does not match"):
            MODULE.load_resources(
                self.resources, self.owner, "emulator-5580", "owned-avd")
        with self.assertRaisesRegex(MODULE.AdapterError, "another task"):
            MODULE.load_resources(
                self.resources, "another-owner", "emulator-5582", "owned-avd")
        value, sha = MODULE.load_resources(
            self.resources, self.owner, "emulator-5582", "owned-avd")
        self.assertEqual(value["owner"], self.owner)
        self.assertEqual(sha, MODULE.digest(self.resources))

    def test_instrumentation_requires_one_success_and_one_evidence_value(self):
        evidence = {"schema": "vault.android-signing-round-app-e2e.v2"}
        line = json.dumps(evidence, separators=(",", ":"))
        raw = f"INSTRUMENTATION_RESULT: signingRoundEvidence={line}\nINSTRUMENTATION_CODE: -1\n"
        self.assertEqual(MODULE.parse_instrumentation(raw), evidence)
        for invalid in (
            raw + "INSTRUMENTATION_CODE: -1\n",
            raw.replace("-1", "0"),
            raw.replace("signingRoundEvidence", "other"),
            raw.replace(line, "{bad"),
        ):
            with self.subTest(raw=invalid[:80]), self.assertRaises(MODULE.AdapterError):
                MODULE.parse_instrumentation(invalid)

    def _apk_and_evidence(self, invocation: str) -> tuple[Path, dict]:
        apk = self.root / f"{invocation}.apk"
        rounds = []
        fixture_files = {}
        with zipfile.ZipFile(apk, "w") as archive:
            def fixture(relative, data):
                if isinstance(data, str):
                    data = data.encode()
                fixture_files[relative] = data
                archive.writestr("assets/signing-round-v1/" + relative, data)

            for case in MODULE.EXPECTED_FIXTURE_CASES:
                fixture(f"{case}/account-export.cbor",
                        "account-hidden" if case.startswith("nfkd-") else "account-base")
            for case, round_index in MODULE.EXPECTED_ROUNDS[invocation]:
                request_count = self.REQUEST_COUNTS[(case, round_index)]
                request = f"request-{case}-{round_index}".encode()
                response = f"response-{case}-{round_index}".encode()
                prefix = f"{case}/rounds/{round_index:03d}"
                fixture(prefix + "-request.cbor", request)
                fixture(prefix + "-response.cbor", response)
                fixture(prefix + "-request-frames.json", json.dumps({
                    "schema": "vault.signing-round-app-e2e-frames.v1",
                    "message": "SigningRoundRequest",
                    "urType": self.UR_TYPES["roundRequest"],
                    "fragmentDataBytes": 200,
                    "frames": [f"ur:{self.UR_TYPES['roundRequest']}/{index + 1}-{request_count}/request"
                               for index in range(request_count)],
                }))
                decoded = [f"ur:{self.UR_TYPES['roundResponse']}/1-1/{case}-{round_index}"]
                frame = decoded[0]
                size = 21
                pixel = {
                    "expectedOrdinal": 1, "observedOrdinalBefore": 1,
                    "observedOrdinalAfter": 1, "total": 1, "attempt": 1,
                    "decoded": frame, "decodeError": None,
                    "expectedSha256": MODULE.sha_bytes(frame.encode()),
                    "observedSha256": MODULE.sha_bytes(frame.encode()),
                    "pngSha256": "a" * 64,
                    "sandboxPath": f"/data/user/0/{MODULE.PACKAGE}/files/{case}-{round_index}.png",
                    "ordinalStable": True, "matchesExpected": True,
                }
                rounds.append({
                    "case": case, "round": round_index, "replay": False,
                    "requestFrameCount": request_count,
                    "requestSha256": MODULE.sha_bytes(request),
                    "acceptedFixtureResponseSha256": MODULE.sha_bytes(response),
                    "protectedReadDelta": 2, "authenticationEventDelta": 2,
                    "selectedPayloadReadDelta": 1, "selectedPasscodePromptDelta": 1,
                    "syntheticOsAuthenticationPromptDelta": 0,
                    "responseMatrices": {"version": 1, "frames": [{
                        "index": 0, "count": 1, "size": size,
                        "modules": "0" * (size * size),
                    }]},
                    "decodedResponseFrames": decoded,
                    "displayedResponseFrames": {
                        "frameCount": 1, "framePolicy": "1..32",
                        "pixelDecode": "ZXing QR detector from displayed response screenshot crop",
                        "matchesNativeMatrixFragments": True,
                        "captureAttempts": [pixel], "frames": [pixel],
                    },
                    "responsePixelEvidence": "ZXing native-matrix raster and displayed screenshot crop",
                    "responseCryptographicVerification": "pending-independent-host-verifier",
                })
            fixture_index = {
                "schema": "vault.signing-round-app-e2e-fixtures.v1",
                "network": "testnet",
                "urTypes": self.UR_TYPES,
                "cases": [{"case": case, "roundCount": count}
                          for case, count in MODULE.EXPECTED_FIXTURE_CASES.items()],
                "files": [{"path": path, "bytes": len(data),
                           "sha256": MODULE.sha_bytes(data)}
                          for path, data in sorted(fixture_files.items())],
            }
            archive.writestr("assets/signing-round-v1/index.json", json.dumps(fixture_index))
        voting = invocation.startswith("voting-")
        handoffs = self.handoffs(invocation)
        evidence = {
            "schema": "vault.android-signing-round-app-e2e.v2",
            "syntheticOnly": MODULE.SIGNING_SYNTHETIC_ONLY,
            "network": "testnet", "profile": MODULE.PROFILES[invocation] or "all",
            "hiddenOpen": None, "hiddenPairing": None, "hiddenBackground": None,
            "pairingSha256": MODULE.sha_bytes(fixture_files[
                f"{MODULE.EXPECTED_ROUNDS[invocation][0][0]}/account-export.cbor"]),
            "cases": rounds,
            "badStageRejectedBeforeProtectedRead": invocation == "ordinary",
            "doneTerminallyRetiresOwner": True,
            "continuationUsesPrivateNativePrefix": not voting,
            "votingReviewValidated": voting,
            "finalNative": {
                "ownerPresent": False, "passivePresent": False,
                "addressOwnerPresent": False, "selectedOwnerCount": 0,
                "capture": self.capture_snapshot(handoffs),
            },
            "syntheticLogicalHandoffs": handoffs,
        }
        return apk, evidence

    @staticmethod
    def handoffs(invocation):
        counts = {
            "ordinary": [
                SigningUiAndroidTest.REQUEST_COUNTS[("base-ordinary-ironwood", 0)],
                SigningUiAndroidTest.REQUEST_COUNTS[("base-owned-transparent-two-round", 1)],
                SigningUiAndroidTest.REQUEST_COUNTS[("base-owned-transparent-two-round", 0)],
            ],
            "continuation": [SigningUiAndroidTest.REQUEST_COUNTS[
                ("base-owned-transparent-two-round", 0)]],
            "voting-single": [SigningUiAndroidTest.REQUEST_COUNTS[("voting-single", 0)]],
            "voting-multi": [SigningUiAndroidTest.REQUEST_COUNTS[("voting-multi", 0)]],
        }[invocation]
        result = []
        direct_index = {"ordinary": 2, "continuation": 0}.get(invocation)
        for index, count in enumerate(counts):
            token, view, generation = index + 1, index + 11, index
            row = {
                "cameraAuthorized": True,
                "evidenceScope": "synthetic_logical_capture",
                "origin": "unified",
                "neutralFragments": 1,
                "physicalToken": token,
                "physicalGeneration": generation,
                "physicalViewId": view,
                "sourceHandle": f"{index + 1:064x}",
                "viewCount": 1,
                "bindCount": 1,
                "startCount": 1,
                "replacementViewAttempted": False,
                "selection": "request",
                "consumerEpoch": 2,
                "samePhysicalAdmission": True,
                "immutableOrigin": True,
                "selectedHandle": f"{index + 101:064x}",
                "selectedPurpose": "SHARED_SPEND",
                "selectedToken": token,
                "selectedViewId": view,
                "selectedGeneration": generation,
                "selectedTailFirstOrdinal": 2,
                "selectedTailCount": count - 1,
                "selectedPlatformResultCount": 0,
                "firstFragmentReinjected": False,
                "closedCount": 1,
                "syntheticPumpWasRunning": True,
                "syntheticCoordinatorStopResult": "CLOSED",
                "captureCloseRequested": True,
                "syntheticLogicalClosureOrder": MODULE.SYNTHETIC_LOGICAL_CLOSE_ORDER.copy(),
                "appWorkDrained": True,
                "selectedMailboxRead": True,
                "selectedMailboxRevision": count,
                "selectedMailboxPhase": (
                    "error" if invocation == "ordinary" and index == 1 else "scanReady"
                ),
                "selectedMailboxConsumed": True,
                "hiddenAdoptionObserved": True,
                "presentationAckExact": True,
                "presentationReleased": True,
                "hostReleasedAfterAck": True,
            }
            if index == direct_index:
                row.update(directRoundOriginDistinct=True,
                           directRoundPhysicalTokenDistinct=True,
                           directRoundViewId=view + 100)
            result.append(row)
        return result

    @staticmethod
    def capture_snapshot(records):
        return {
            "schema": "vizor.sm25.synthetic-logical-capture.v2",
            "physicalCameraEvidence": False,
            "activeCapture": False,
            "captureCount": len(records),
            "allReleased": True,
            "syntheticCaptureResourcesReleased": True,
            "records": copy.deepcopy(records),
        }

    def test_unified_handoff_requires_exact_logical_identity_drain_mailbox_and_tail(self):
        for key, bad in (("closedCount", 0), ("syntheticCoordinatorStopResult", "NEVER_STARTED"),
                         ("hiddenAdoptionObserved", False), ("firstFragmentReinjected", True),
                         ("selectedTailFirstOrdinal", 1), ("cameraAuthorized", False),
                         ("selectedToken", 8), ("selectedViewId", 12),
                         ("selectedGeneration", 1), ("consumerEpoch", 1),
                         ("selectedMailboxRevision", 9), ("selectedMailboxPhase", "partial"),
                         ("selectedMailboxConsumed", False), ("presentationReleased", False),
                         ("replacementViewAttempted", True)):
            rows = self.handoffs("continuation")
            rows[0][key] = bad
            with self.subTest(key=key), self.assertRaises(MODULE.AdapterError):
                MODULE.validate_unified_handoffs(
                    rows, "continuation", self.request_counts("continuation"))

        for mutate in (
            lambda row: row.update(extra=True),
            lambda row: row.pop("appWorkDrained"),
            lambda row: row["syntheticLogicalClosureOrder"].reverse(),
            lambda row: row.update(directRoundViewId=row["physicalViewId"]),
            lambda row: row.update(physicalToken=True),
        ):
            rows = self.handoffs("continuation")
            mutate(rows[0])
            with self.assertRaises(MODULE.AdapterError):
                MODULE.validate_unified_handoffs(
                    rows, "continuation", self.request_counts("continuation"))

    def test_ordinary_future_child_requires_exact_registered_error_outcome(self):
        rows = self.handoffs("ordinary")
        MODULE.validate_unified_handoffs(rows, "ordinary", self.request_counts("ordinary"))

        for mutate in (
            lambda values: values[1].update(selectedMailboxPhase="scanReady"),
            lambda values: values[1].update(selectedMailboxPhase="partial"),
            lambda values: values[1].update(selectedMailboxRevision=4),
            lambda values: values[1].update(selectedMailboxRead=False),
            lambda values: values[1].update(selectedMailboxConsumed=False),
            lambda values: values[1].update(selectedPlatformResultCount=1),
            lambda values: values[1].update(hiddenAdoptionObserved=False),
            lambda values: values[1].update(appWorkDrained=False),
            lambda values: values[1].update(hostReleasedAfterAck=False),
        ):
            changed = copy.deepcopy(rows)
            mutate(changed)
            with self.assertRaises(MODULE.AdapterError):
                MODULE.validate_unified_handoffs(
                    changed, "ordinary", self.request_counts("ordinary"))

        wrong_count = copy.deepcopy(rows[1])
        wrong_count["selectedTailCount"] = 2
        wrong_count["selectedMailboxRevision"] = 4
        with self.assertRaises(MODULE.AdapterError):
            MODULE.validate_synthetic_request_handoff(
                wrong_count, 4, future_child_rejected=True
            )

    def test_error_outcome_is_rejected_on_every_other_slot_and_profile(self):
        for invocation in MODULE.PROFILES:
            rows = self.handoffs(invocation)
            for index, row in enumerate(rows):
                if invocation == "ordinary" and index == 1:
                    continue
                changed = copy.deepcopy(rows)
                changed[index]["selectedMailboxPhase"] = "error"
                with self.subTest(invocation=invocation, index=index):
                    with self.assertRaises(MODULE.AdapterError):
                        MODULE.validate_unified_handoffs(
                            changed, invocation, self.request_counts(invocation))

        moved = self.handoffs("ordinary")
        moved[0]["selectedMailboxPhase"] = "error"
        moved[1]["selectedMailboxPhase"] = "scanReady"
        with self.assertRaises(MODULE.AdapterError):
            MODULE.validate_unified_handoffs(
                moved, "ordinary", self.request_counts("ordinary"))

    def test_future_child_outcome_requires_ordinary_source_scenario_evidence(self):
        apk, evidence = self._apk_and_evidence("ordinary")
        MODULE.validate_evidence(evidence, "ordinary", apk, MODULE.digest(apk))
        changed = copy.deepcopy(evidence)
        changed["badStageRejectedBeforeProtectedRead"] = False
        with self.assertRaises(MODULE.AdapterError):
            MODULE.validate_evidence(changed, "ordinary", apk, MODULE.digest(apk))

        apk, evidence = self._apk_and_evidence("continuation")
        changed = copy.deepcopy(evidence)
        changed["badStageRejectedBeforeProtectedRead"] = True
        changed["syntheticLogicalHandoffs"][0]["selectedMailboxPhase"] = "error"
        changed["finalNative"]["capture"]["records"] = copy.deepcopy(
            changed["syntheticLogicalHandoffs"]
        )
        with self.assertRaises(MODULE.AdapterError):
            MODULE.validate_evidence(changed, "continuation", apk, MODULE.digest(apk))

    def test_each_profile_requires_exact_cases_apk_fixtures_and_done_evidence(self):
        for invocation in MODULE.PROFILES:
            with self.subTest(invocation=invocation):
                apk, evidence = self._apk_and_evidence(invocation)
                validated = MODULE.validate_evidence(evidence, invocation, apk, MODULE.digest(apk))
                self.assertEqual(len(validated), len(MODULE.EXPECTED_ROUNDS[invocation]))

                changed = copy.deepcopy(evidence)
                changed["doneTerminallyRetiresOwner"] = False
                with self.assertRaises(MODULE.AdapterError):
                    MODULE.validate_evidence(changed, invocation, apk, MODULE.digest(apk))

                changed = copy.deepcopy(evidence)
                changed["cases"][0]["displayedResponseFrames"]["frames"][0]["decoded"] = "ur:changed"
                with self.assertRaises(MODULE.AdapterError):
                    MODULE.validate_evidence(changed, invocation, apk, MODULE.digest(apk))

    def test_each_round_requires_real_selected_payload_and_fresh_pin_without_os_auth(self):
        apk, evidence = self._apk_and_evidence("continuation")
        for key, wrong in [
            ("selectedPayloadReadDelta", 0),
            ("selectedPayloadReadDelta", 2),
            ("selectedPasscodePromptDelta", 0),
            ("selectedPasscodePromptDelta", 2),
            ("syntheticOsAuthenticationPromptDelta", 1),
            ("selectedPasscodePromptDelta", True),
        ]:
            with self.subTest(key=key, wrong=wrong):
                changed = copy.deepcopy(evidence)
                changed["cases"][0][key] = wrong
                with self.assertRaises(MODULE.AdapterError):
                    MODULE.validate_evidence(changed, "continuation", apk, MODULE.digest(apk))
        for key in ["selectedPayloadReadDelta", "selectedPasscodePromptDelta",
                    "syntheticOsAuthenticationPromptDelta"]:
            changed = copy.deepcopy(evidence)
            del changed["cases"][0][key]
            with self.assertRaises(MODULE.AdapterError):
                MODULE.validate_evidence(changed, "continuation", apk, MODULE.digest(apk))

    def test_captured_account_hash_must_match_selected_app_fixture(self):
        apk, evidence = self._apk_and_evidence("ordinary")
        for wrong in ("0" * 64, MODULE.sha_bytes(b"account-hidden")):
            evidence["pairingSha256"] = wrong
            with self.assertRaises(MODULE.AdapterError):
                MODULE.validate_evidence(evidence, "ordinary", apk, MODULE.digest(apk))

    def test_current_schema_and_final_capture_snapshot_are_exact(self):
        apk, evidence = self._apk_and_evidence("continuation")
        MODULE.validate_evidence(evidence, "continuation", apk, MODULE.digest(apk))
        for mutate in (
            lambda value: value.update(schema="vault.android-signing-round-app-e2e.v1"),
            lambda value: value.update(unifiedHandoffs=value.pop("syntheticLogicalHandoffs")),
            lambda value: value["finalNative"]["capture"].update(physicalCameraEvidence=True),
            lambda value: value["finalNative"]["capture"].update(activeCapture=True),
            lambda value: value["finalNative"]["capture"].update(captureCount=True),
            lambda value: value["finalNative"]["capture"]["records"][0].update(selectedToken=99),
            lambda value: value["finalNative"].update(extra=False),
            lambda value: value.update(syntheticOnly=["logical camera lifecycle events"]),
        ):
            changed = copy.deepcopy(evidence)
            mutate(changed)
            with self.assertRaises(MODULE.AdapterError):
                MODULE.validate_evidence(changed, "continuation", apk, MODULE.digest(apk))

    def test_selected_profiles_require_explicit_null_hidden_evidence_keys(self):
        for invocation in MODULE.PROFILES:
            apk, evidence = self._apk_and_evidence(invocation)
            # JSON null is part of the exact producer contract, not an omitted key.
            serialized = json.loads(MODULE.canonical(evidence))
            MODULE.validate_evidence(serialized, invocation, apk, MODULE.digest(apk))
            for key in ("hiddenOpen", "hiddenPairing", "hiddenBackground"):
                for omitted in (True, False):
                    changed = copy.deepcopy(serialized)
                    if omitted:
                        changed.pop(key)
                    else:
                        changed[key] = {"unexpected": True}
                    with self.subTest(invocation=invocation, key=key, omitted=omitted):
                        with self.assertRaises(MODULE.AdapterError):
                            MODULE.validate_evidence(changed, invocation, apk, MODULE.digest(apk))

    def test_wrong_profile_case_count_or_apk_asset_fails_closed(self):
        apk, evidence = self._apk_and_evidence("continuation")
        for mutate in (
            lambda value: value.update(profile="all"),
            lambda value: value["cases"].pop(),
            lambda value: value["cases"][0].update(requestSha256="0" * 64),
        ):
            changed = copy.deepcopy(evidence)
            mutate(changed)
            with self.assertRaises(MODULE.AdapterError):
                MODULE.validate_evidence(changed, "continuation", apk, MODULE.digest(apk))

    def test_fixture_authority_is_only_the_hash_bound_installed_app(self):
        generated, evidence = self._apk_and_evidence("ordinary")
        app, test = self.root / "installed-app.apk", self.root / "installed-test.apk"
        app.write_bytes(generated.read_bytes())
        with zipfile.ZipFile(test, "w"):
            pass
        rounds = MODULE.validate_evidence(evidence, "ordinary", app, MODULE.digest(app))
        self.assertEqual(len(rounds), 3)
        # A correct test APK cannot replace missing fixtures in the selected app.
        test.write_bytes(app.read_bytes())
        with zipfile.ZipFile(app, "w"):
            pass
        with self.assertRaisesRegex(MODULE.AdapterError, "installed app APK omitted"):
            MODULE.validate_evidence(evidence, "ordinary", app, MODULE.digest(app))
        app.write_bytes(generated.read_bytes())
        with self.assertRaisesRegex(MODULE.AdapterError, "fixture authority differs"):
            MODULE.validate_evidence(evidence, "ordinary", app, "0" * 64)

    def test_original_pczt_receipt_is_from_executed_verifier(self):
        apk, evidence = self._apk_and_evidence("voting-single")
        rounds = MODULE.validate_evidence(evidence, "voting-single", apk, MODULE.digest(apk))

        def execute(arguments, **kwargs):
            receipt = {
                "case": "voting-single", "roundIndex": 0,
                "responseSha256": "b" * 64, "childCount": 1,
                "signatureCount": 1,
            }
            kwargs["stdout"].write(json.dumps(receipt).encode())
            return SimpleNamespace(returncode=0)

        output = self.root / "pczt"
        output.mkdir()
        with mock.patch.object(MODULE.subprocess, "run", side_effect=execute) as run:
            receipts, receipt_sha = MODULE.verify_original_pczt(rounds, output)
        self.assertEqual(receipts[0]["case"], "voting-single")
        self.assertEqual(receipt_sha, MODULE.sha_bytes(MODULE.canonical(receipts)))
        self.assertIn("verify_signing_round_app_response", run.call_args.args[0])

    def test_whole_case_receipt_lists_every_fixed_invocation(self):
        identity = {"head": "1" * 40, "tree": "2" * 40,
                    "filesSha256": "3" * 64, "dirty": False}
        app, test = self.root / "app.apk", self.root / "test.apk"
        app.write_bytes(b"app")
        test.write_bytes(b"test")
        output = self.root / "output"
        args = SimpleNamespace(
            case_id="android-voting-completion", resource_manifest=self.resources,
            resource_owner=self.owner,
            serial="emulator-5582", avd="owned-avd", output=output,
        )

        def invocation(_target, invocation, invocation_output, case_id, flow,
                       completion, source, build, app_apk):
            self.assertEqual(app_apk, output / "installed-app.apk")
            result = invocation_output / "result.json"
            result.write_text(json.dumps({"invocation": invocation}))
            return {}, {
                "id": invocation, "command": ["adb", invocation], "exitCode": 0,
                "startedNs": 1, "finishedNs": 2, "rawSha256": "4" * 64,
                "resultPath": f"{invocation}/result.json",
                "resultSha256": MODULE.digest(result),
            }

        device = {"serial": args.serial, "avd": args.avd, "bootId": "boot",
                  "model": "model", "api": "35", "airplaneMode": True}
        with mock.patch.object(MODULE, "source_identity", return_value=identity), \
                mock.patch.object(MODULE, "find_android_tools", return_value=(Path("adb"), Path("aapt2"))), \
                mock.patch.object(MODULE, "validate_owned_emulator", return_value=(["adb"], device)), \
                mock.patch.object(MODULE, "run_build", return_value=({
                    "command": ["gradlew"], "exitCode": 0, "startedNs": 1,
                    "finishedNs": 2, "logSha256": "5" * 64}, app, test)), \
                mock.patch.object(MODULE, "install_build", return_value=({
                    "appSha256": "6" * 64, "testArtifactSha256": "7" * 64},
                    {"artifacts": []})), \
                mock.patch.object(MODULE, "run_instrumentation", side_effect=invocation), \
                mock.patch.object(MODULE, "check_installed_unchanged"), \
                mock.patch.object(MODULE, "command", return_value="boot"):
            receipt_path = MODULE.run_case(args)
        receipt = json.loads(receipt_path.read_text())
        self.assertEqual(receipt["schema"], "vizor.signing-ui-adapter-receipt.v1")
        self.assertEqual([item["id"] for item in receipt["invocations"]],
                         ["voting-single", "voting-multi"])
        self.assertTrue((output / "voting-single/result.json").is_file())
        self.assertTrue((output / "voting-multi/result.json").is_file())


if __name__ == "__main__":
    unittest.main()
