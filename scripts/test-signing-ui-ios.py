#!/usr/bin/env python3
"""Focused host tests for the fixed iOS signing UI adapter."""
from __future__ import annotations

import copy
import json
from pathlib import Path
import plistlib
import runpy
import subprocess
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
MODULE = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
AdapterError = MODULE["AdapterError"]


def write_json(path: Path, value) -> None:
    path.write_text(json.dumps(value))


def xctestrun(path: Path) -> None:
    plist = {
        "RunnerAppUITests": {
            "TestHostPath": "__TESTROOT__/RunnerAppUITests-Runner.app",
            "TestHostBundleIdentifier": "com.keplr.vizor.vault.e2e.uitests.xctrunner",
            "UITargetAppPath": "__TESTROOT__/Runner.app",
            "TestBundlePath": "__TESTHOST__/PlugIns/RunnerAppUITests.xctest",
            "EnvironmentVariables": {}, "TestingEnvironmentVariables": {},
            "UITargetAppEnvironmentVariables": {"VAULT_SIGNING_UI_NONCE": "stale"},
        },
        "__xctestrun_metadata__": {"FormatVersion": 1},
    }
    with path.open("wb") as stream:
        plistlib.dump(plist, stream)


class SigningUiIosTest(unittest.TestCase):
    simulator = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    destination = "platform=iOS Simulator,id=" + simulator
    simulator_name = "Vizor signing gate"
    owner = "01a13d5e-313d-7173-9125-976b5dfef950"
    ur_types = {
        "account": "abc-account",
        "roundRequest": "abc-round-request",
        "roundResponse": "abc-round-response",
    }

    def resources(self, owner=None, simulator=None, name=None):
        return {"owner": owner or self.owner, "ios_simulator": {
            "id": simulator or self.simulator,
            "name": name or self.simulator_name,
        }}

    def simctl_inventory(self, simulator=None, name=None):
        return json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [{
            "udid": simulator or self.simulator,
            "name": name or self.simulator_name,
            "state": "Booted", "isAvailable": True,
        }]}})

    def test_destination_is_explicit_owned_simulator_only(self):
        with tempfile.TemporaryDirectory() as directory:
            resources = Path(directory) / "resources.json"
            write_json(resources, self.resources())
            with mock.patch.dict(MODULE["parse_destination"].__globals__, {
                    "checked": mock.Mock(return_value=self.simctl_inventory())}):
                actual, resource_sha = MODULE["parse_destination"](
                    self.destination, resources, self.owner)
            self.assertEqual(actual, self.simulator)
            self.assertEqual(resource_sha, MODULE["digest"](resources))
            for invalid in (
                "platform=iOS,id=" + self.simulator,
                "platform=iOS Simulator,name=iPhone 17",
                "generic/platform=iOS Simulator",
                "platform=iOS Simulator,id=ffffffff-ffff-ffff-ffff-ffffffffffff",
            ):
                with self.assertRaises(AdapterError):
                    MODULE["parse_destination"](invalid, resources, self.owner)

    def test_destination_rejects_owner_uuid_and_actual_name_mismatches(self):
        with tempfile.TemporaryDirectory() as directory:
            resources = Path(directory) / "resources.json"
            for value, inventory in (
                (self.resources(owner="another-task"), self.simctl_inventory()),
                (self.resources(simulator="11111111-2222-3333-4444-555555555555"),
                 self.simctl_inventory()),
                (self.resources(), self.simctl_inventory(
                    simulator="11111111-2222-3333-4444-555555555555")),
                (self.resources(), self.simctl_inventory(name="Another Simulator")),
            ):
                write_json(resources, value)
                with self.subTest(value=value), mock.patch.dict(
                        MODULE["parse_destination"].__globals__, {
                            "checked": mock.Mock(return_value=inventory)}), \
                        self.assertRaises(AdapterError):
                    MODULE["parse_destination"](
                        self.destination, resources, self.owner)

    def test_resource_manifest_tamper_after_start_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            resources = Path(directory) / "resources.json"
            write_json(resources, self.resources())
            before = MODULE["digest"](resources)
            MODULE["verify_resource_manifest_unchanged"](resources, before)
            write_json(resources, self.resources(name="Changed Simulator"))
            with self.assertRaises(AdapterError):
                MODULE["verify_resource_manifest_unchanged"](resources, before)

    def test_build_and_test_commands_are_fixed_and_argument_vector_only(self):
        command = MODULE["build_command"](self.destination, Path("/tmp/derived"))
        self.assertEqual(command[0], "xcodebuild")
        self.assertEqual(command[-1], "build-for-testing")
        self.assertIn("CODE_SIGNING_ALLOWED=YES", command)
        self.assertIn("CODE_SIGN_IDENTITY=-", command)
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertNotIn("-allowProvisioningUpdates", command)
        self.assertIn("VAULT_NATIVE_PRODUCER_CORPUS=signing-round-v1", command)
        self.assertEqual(command[command.index("-scheme") + 1], "RunnerAppE2E")
        self.assertNotIn("test-without-building", command)
        selector = "RunnerAppUITests/AppFlowUITests/testCanonicalSigningRoundOrdinaryDone"
        test = MODULE["test_command"](Path("selected.xctestrun"), self.destination,
                                      selector, Path("result.xcresult"))
        self.assertEqual(test.count("-only-testing:" + selector), 1)
        self.assertIn("test-without-building", test)
        self.assertNotIn("-only-testing:RunnerTests", test)

    def test_manifest_contract_cannot_change_selector_or_leave_case_unimplemented(self):
        case = {"id": "ios-batch-completion", "platform": "ios", "flow": "batch",
                "implemented": True, "requiresOriginalPcztVerification": True,
                "invocations": [{"id": "continuation",
                    "testId": "RunnerAppUITests/AppFlowUITests/testCanonicalSigningRoundTwoRoundContinuation",
                    "completion": "final-round Done then locked Home"}]}
        with tempfile.TemporaryDirectory() as directory:
            manifest = Path(directory) / "manifest.json"
            write_json(manifest, {"cases": [case]})
            globals_ = MODULE["validate_manifest_contract"].__globals__
            with mock.patch.dict(globals_, {"MANIFEST": manifest}):
                MODULE["validate_manifest_contract"]("ios-batch-completion")
                case["implemented"] = False
                write_json(manifest, {"cases": [case]})
                with self.assertRaises(AdapterError):
                    MODULE["validate_manifest_contract"]("ios-batch-completion")

    def test_manifest_injection_binds_one_selector_and_fresh_nonces(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original, selected = root / "base.xctestrun", root / "selected.xctestrun"
            xctestrun(original)
            selector = "RunnerAppUITests/AppFlowUITests/testCanonicalSigningRoundVotingMulti"
            voting_reviews = json.dumps({"voting-single": {}, "voting-multi": {}})
            digest = MODULE["inject_manifest"](
                original, selected, selector, "1" * 64, "2" * 64, voting_reviews)
            self.assertRegex(digest, r"^[0-9a-f]{64}$")
            target = plistlib.loads(selected.read_bytes())["RunnerAppUITests"]
            self.assertEqual(target["OnlyTestIdentifiers"], [
                "AppFlowUITests/testCanonicalSigningRoundVotingMulti"])
            self.assertNotIn("SkipTestIdentifiers", target)
            for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                self.assertEqual(target[key]["VAULT_SIGNING_UI_RUN_ID"], "1" * 64)
                self.assertEqual(target[key]["VAULT_SIGNING_UI_NONCE"], "2" * 64)
                self.assertEqual(target[key]["VAULT_VOTING_REVIEWS_JSON"], voting_reviews)
            self.assertNotIn("VAULT_SIGNING_UI_NONCE",
                             target["UITargetAppEnvironmentVariables"])
            self.assertEqual({key: target[key] for key in MODULE["CAPTURE_POLICY"]},
                             MODULE["CAPTURE_POLICY"])
            with self.assertRaises(AdapterError):
                MODULE["inject_manifest"](original, root / "bad.xctestrun", selector,
                                           "3" * 64, "3" * 64)

    def test_build_resolution_hashes_actual_isolated_app_and_ui_runner(self):
        with tempfile.TemporaryDirectory() as directory:
            derived = Path(directory)
            products = derived / "Build/Products"; products.mkdir(parents=True)
            manifest = products / "RunnerAppE2E_iphonesimulator.xctestrun"
            xctestrun(manifest)
            for name, identifier in (("Runner.app", "com.keplr.vizor.vault.e2e"),
                                     ("RunnerAppUITests-Runner.app",
                                      "com.keplr.vizor.vault.e2e.uitests.xctrunner")):
                bundle = products / name; bundle.mkdir()
                with (bundle / "Info.plist").open("wb") as stream:
                    plistlib.dump({"CFBundleIdentifier": identifier}, stream)
                (bundle / "executable").write_bytes(name.encode())
            built = MODULE["resolve_build"](derived)
            self.assertEqual(built["app"], products / "Runner.app")
            self.assertEqual(built["runner"], products / "RunnerAppUITests-Runner.app")
            for key in ("appSha256", "testArtifactSha256", "xctestrunSha256"):
                self.assertRegex(built[key], r"^[0-9a-f]{64}$")

    def test_build_signatures_are_valid_adhoc_not_linker_only_and_inspect_entitlements(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "Runner.app"; app.mkdir()
            runner = root / "RunnerAppUITests-Runner.app"; runner.mkdir()
            test = runner / "PlugIns/RunnerAppUITests.xctest"; test.mkdir(parents=True)
            (app / "binary").write_bytes(b"app")
            (runner / "binary").write_bytes(b"runner")
            (test / "binary").write_bytes(b"test")
            built = {"app": app, "runner": runner}

            def fake_execute(arguments, *, timeout, stdout_path=None):
                self.assertIsNotNone(stdout_path)
                if "--entitlements" in arguments:
                    with Path(arguments[arguments.index("--entitlements") + 1]).open("wb") as stream:
                        plistlib.dump({}, stream)
                    stdout_path.write_text("entitlements inspected\n")
                elif "--verbose=4" in arguments:
                    stdout_path.write_text("Executable=test\nSignature=adhoc\nflags=0x2(adhoc)\n")
                else:
                    stdout_path.write_text("valid on disk\n")
                return subprocess.CompletedProcess(arguments, 0, "", "")

            evidence = root / "evidence"
            with mock.patch.dict(MODULE["verify_adhoc_signatures"].__globals__, {
                    "execute": fake_execute}):
                records = MODULE["verify_adhoc_signatures"](built, evidence)
            self.assertEqual(set(records), {"app", "uiRunner", "uiTest"})
            for record in records.values():
                self.assertEqual(set(record), {"bundleSha256", "verifySha256",
                                               "displaySha256", "entitlements"})
                self.assertEqual(record["entitlements"]["state"], "present")

            def linker_execute(arguments, *, timeout, stdout_path=None):
                stdout_path.write_text(
                    "Signature=adhoc\nflags=0x20002(adhoc,linker-signed)\n")
                return subprocess.CompletedProcess(arguments, 0, "", "")

            with mock.patch.dict(MODULE["verify_adhoc_signatures"].__globals__, {
                    "execute": linker_execute}), self.assertRaises(AdapterError):
                MODULE["verify_adhoc_signatures"](built, root / "linker-evidence")

    def test_entitlement_observation_distinguishes_absent_present_and_failures(self):
        cases = ("absent", "present", "malformed", "not-dict", "nonzero",
                 "missing-nonempty", "stdout-nonzero")
        for case in cases:
            with self.subTest(case=case), tempfile.TemporaryDirectory() as directory:
                output = Path(directory)
                bundle = output / "App.app"; bundle.mkdir()

                def extract(arguments, *, timeout, stdout_path):
                    path = Path(arguments[arguments.index("--entitlements") + 1])
                    if case == "present":
                        path.write_bytes(plistlib.dumps({"get-task-allow": True}))
                    elif case == "malformed":
                        path.write_bytes(b"not a plist")
                    elif case == "not-dict":
                        path.write_bytes(plistlib.dumps(["unexpected"]))
                    stdout_path.write_text("Executable=App.app\n")
                    return subprocess.CompletedProcess(arguments, int(case == "nonzero"))

                def stdout_extract(arguments, **kwargs):
                    self.assertEqual(arguments[-2], "-")
                    kwargs["stderr"].write(b"Executable=App.app\n")
                    if case == "missing-nonempty":
                        kwargs["stdout"].write(plistlib.dumps({}))
                    return subprocess.CompletedProcess(arguments, int(case == "stdout-nonzero"))

                with mock.patch.dict(MODULE["inspect_entitlements"].__globals__, {"execute": extract}), \
                        mock.patch.object(subprocess, "run", side_effect=stdout_extract):
                    if case in {"absent", "present"}:
                        record = MODULE["inspect_entitlements"](bundle, output, "app")
                        self.assertEqual(record["state"], case)
                        if case == "absent":
                            self.assertFalse((output / "app-entitlements.plist").exists())
                            self.assertEqual(record["stdoutSha256"], MODULE["sha256_bytes"](b""))
                            self.assertNotIn("plistSha256", record)
                        else:
                            self.assertNotIn("stdoutSha256", record)
                    else:
                        with self.assertRaises(AdapterError):
                            MODULE["inspect_entitlements"](bundle, output, "app")

    def test_installed_comparison_records_mode_only_changes_and_rejects_mutation(self):
        for mutation in (None, "added", "removed", "type", "bytes", "symlink",
                         "suid", "sgid", "sticky", "world-write"):
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                built, installed, output = root / "built", root / "installed", root / "evidence"
                built.mkdir(); installed.mkdir(); output.mkdir()
                for bundle in (built, installed):
                    (bundle / "binary").write_bytes(b"identical binary")
                    (bundle / "link").symlink_to("binary")
                (built / "binary").chmod(0o755)
                (installed / "binary").chmod(0o644)
                if mutation == "added":
                    (installed / "extra").write_bytes(b"extra")
                elif mutation == "removed":
                    (installed / "binary").unlink()
                elif mutation == "type":
                    (installed / "binary").unlink(); (installed / "binary").mkdir()
                elif mutation == "bytes":
                    (installed / "binary").write_bytes(b"different binary")
                elif mutation == "symlink":
                    (installed / "link").unlink(); (installed / "link").symlink_to("other")
                elif mutation in {"suid", "sgid", "sticky", "world-write"}:
                    modes = {"suid": 0o4644, "sgid": 0o2644, "sticky": 0o1644, "world-write": 0o646}
                    (installed / "binary").chmod(modes[mutation])
                if mutation is None:
                    record = MODULE["compare_installed_bundle"](built, installed, output, "app")
                    self.assertEqual(record["modeDifferenceCount"], 1)
                    manifest = json.loads((output / "app-file-manifest.json").read_text())
                    self.assertEqual(manifest["built"]["binary"]["mode"], 0o755)
                    self.assertEqual(manifest["installed"]["binary"]["mode"], 0o644)
                    self.assertEqual(manifest["installed"]["link"]["target"], "binary")
                else:
                    with self.assertRaises(AdapterError):
                        MODULE["compare_installed_bundle"](built, installed, output, "app")

    def test_installed_process_needs_execute_permission_while_loaded_bundle_is_readable(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory)
            binary = bundle / "Runner"
            binary.write_bytes(b"test executable")
            (bundle / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleExecutable": "Runner", "CFBundlePackageType": "APPL"}))
            binary.chmod(0o755)
            self.assertTrue(MODULE["installed_executable"](bundle, True)["processExecutable"])
            binary.chmod(0o644)
            with self.assertRaises(AdapterError):
                MODULE["installed_executable"](bundle, True)
            (bundle / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleExecutable": "Runner", "CFBundlePackageType": "BNDL"}))
            self.assertFalse(MODULE["installed_executable"](bundle, False)["processExecutable"])

    def test_voting_reviews_come_from_both_actual_packaged_fixtures(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Runner.app"
            root = app / "vault-app-e2e/signing-round-v1"
            for case in ("voting-single", "voting-multi"):
                path = root / case / "rounds/000-review.json"
                path.parent.mkdir(parents=True)
                write_json(path, {"schema": "vault.recoverable-voting-app-review.v1",
                    "sourceIndexSha256":
                    "c2099215641e838230dec500f1053e1c414647cb376720ba109d276105cc2b1b",
                    "case": case})
            reviews = json.loads(MODULE["packaged_voting_reviews"](app))
            self.assertEqual(set(reviews), {"voting-single", "voting-multi"})
            (root / "voting-multi/rounds/000-review.json").write_text("{}")
            with self.assertRaises(AdapterError):
                MODULE["packaged_voting_reviews"](app)

    def test_packaged_fixture_manifest_binds_semantic_export_and_typed_ur_counts(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Runner.app"
            root = app / "vault-app-e2e/signing-round-v1"
            files = {}

            def fixture(relative, value):
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                data = value if isinstance(value, bytes) else value.encode()
                path.write_bytes(data)
                files[relative] = data

            for case in MODULE["EXPECTED_FIXTURE_CASES"]:
                fixture(f"{case}/account-export.cbor", f"account-{case}")
            counts = {"ordinary": 4, "two-round": 5, "voting-single": 6, "voting-multi": 8}
            for profile, (case, round_index) in MODULE["PROFILE_REQUEST"].items():
                count = counts[profile]
                fixture(f"{case}/rounds/{round_index:03d}-request-frames.json", json.dumps({
                    "schema": "vault.signing-round-app-e2e-frames.v1",
                    "message": "SigningRoundRequest",
                    "urType": self.ur_types["roundRequest"],
                    "fragmentDataBytes": 200,
                    "frames": [f"ur:{self.ur_types['roundRequest']}/{index + 1}-{count}/body"
                               for index in range(count)],
                }))
            write_json(root / "index.json", {
                "schema": "vault.signing-round-app-e2e-fixtures.v1",
                "network": "testnet",
                "urTypes": self.ur_types,
                "cases": [{"case": case, "roundCount": round_count}
                          for case, round_count in MODULE["EXPECTED_FIXTURE_CASES"].items()],
                "files": [{"path": relative, "bytes": len(data),
                           "sha256": MODULE["sha256_bytes"](data)}
                          for relative, data in sorted(files.items())],
            })
            self.assertEqual(MODULE["packaged_fixture_contract"](app), {
                "requestCounts": counts, "urTypes": self.ur_types})
            fixture("base-ordinary-ironwood/account-pairing.cbor", "obsolete")
            manifest = json.loads((root / "index.json").read_text())
            data = files["base-ordinary-ironwood/account-pairing.cbor"]
            manifest["files"].append({"path": "base-ordinary-ironwood/account-pairing.cbor",
                                      "bytes": len(data),
                                      "sha256": MODULE["sha256_bytes"](data)})
            write_json(root / "index.json", manifest)
            with self.assertRaises(AdapterError):
                MODULE["packaged_fixture_contract"](app)

    def test_xcresult_requires_exact_one_pass_on_selected_simulator(self):
        leaf = "testCanonicalSigningRoundOrdinaryDone"
        device = {"deviceId": self.simulator, "platform": "iOS Simulator"}
        summary = {"result": "Passed", "totalTestCount": 1, "passedTests": 1,
                   "failedTests": 0, "skippedTests": 0, "expectedFailures": 0,
                   "devicesAndConfigurations": [{**device, "device": device,
                                                  "passedTests": 1, "failedTests": 0,
                                                  "skippedTests": 0, "expectedFailures": 0}]}
        tests = {"devices": [device], "testNodes": [{"nodeType": "Test Case",
                  "nodeIdentifier": "AppFlowUITests/" + leaf + "()",
                  "result": "Passed", "children": []}]}
        self.assertEqual(MODULE["xcresult_counts"](summary, tests, self.simulator, leaf), {
            "total": 1, "executed": 1, "passed": 1, "failed": 0,
            "skipped": 0, "notRun": 0, "expectedFailures": 0})
        for mutation in (
            lambda s, t: s.update(skippedTests=1, passedTests=0),
            lambda s, t: t["testNodes"].append(dict(t["testNodes"][0])),
            lambda s, t: t["devices"][0].update(platform="iOS"),
        ):
            changed_summary = json.loads(json.dumps(summary))
            changed_tests = json.loads(json.dumps(tests))
            mutation(changed_summary, changed_tests)
            with self.assertRaises(AdapterError):
                MODULE["xcresult_counts"](changed_summary, changed_tests, self.simulator, leaf)

    def test_completion_source_requires_response_done_home_and_no_prompt_in_order(self):
        valid = '''
          func testCanonicalSigningRoundTwoRoundContinuation() throws {
            captureCanonicalSigningRoundResponse(profile: "signing-round-two-round", suffix: "round-1-response")
            tap(identifier: "vault.response.done")
            waitForLockedHome()
            assertFinalSigningHomeHasNoResponseCard()
            XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
          }
        '''
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "AppFlowUITests.swift"
            source.write_text(valid)
            with mock.patch.dict(MODULE["completion_source_evidence"].__globals__,
                                 {"SOURCE": source, "ROOT": source.parent}):
                receipt = MODULE["completion_source_evidence"](
                    "testCanonicalSigningRoundTwoRoundContinuation")
                self.assertRegex(receipt["bodySha256"], r"^[0-9a-f]{64}$")
                source.write_text(valid.replace('tap(identifier: "vault.response.done")\n', ""))
                with self.assertRaises(AdapterError):
                    MODULE["completion_source_evidence"](
                        "testCanonicalSigningRoundTwoRoundContinuation")
                required = (
                    'captureCanonicalSigningRoundResponse(',
                    'tap(identifier: "vault.response.done")',
                    'waitForLockedHome()',
                    'assertFinalSigningHomeHasNoResponseCard()',
                    'XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)',
                )
                for marker in required:
                    with self.subTest(missing=marker):
                        source.write_text(valid.replace(marker, ""))
                        with self.assertRaises(AdapterError):
                            MODULE["completion_source_evidence"](
                                "testCanonicalSigningRoundTwoRoundContinuation")
                for original, replacement in (
                    ('vault.response.done', 'vault.action.close_request'),
                    ('vault.test.auth.dialog', 'vault.test.auth.unrelated'),
                    ('tap(identifier: "vault.response.done")\n            waitForLockedHome()',
                     'waitForLockedHome()\n            tap(identifier: "vault.response.done")'),
                ):
                    with self.subTest(replacement=replacement):
                        self.assertIn(original, valid)
                        source.write_text(valid.replace(original, replacement))
                        with self.assertRaises(AdapterError):
                            MODULE["completion_source_evidence"](
                                "testCanonicalSigningRoundTwoRoundContinuation")

    @staticmethod
    def final_home():
        return {"source": "NativeBridge.signingRounds.hasOwner", "witness": "post-done-home",
                "canonicalOwnerPresent": False, "observations": 1,
                "unifiedOwnerPresent": False, "unifiedPassivePresent": False}

    @staticmethod
    def request_handoff(frame_count=10):
        return {
            "cameraAuthorized": True,
            "evidenceScope": "synthetic_logical_capture",
            "physicalCameraEvidence": False,
            "neutralFragments": 1,
            "logicalLifecycleOrder": [
                "captureInstalled", "sourceFenced", "nativePrefixConsumed",
                "sameCaptureTransferred", "nativeSelectionAckAccepted", "selectedTailResumed",
                "captureClosedAppDrained", "syntheticCameraClosed",
                "transferredRequestRenderedHiddenAcknowledged", "captureRootReleased",
            ],
            "captureInstalled": True,
            "captureToken": 7,
            "captureViewId": 11,
            "captureGeneration": 0,
            "sourceEpoch": 1,
            "sourceHandle": "a" * 64,
            "sourceFenced": True,
            "hiddenAdoptionObserved": True,
            "selection": "request",
            "terminalCapture": False,
            "selectedAckObserved": True,
            "sameCaptureTransferred": True,
            "sameStableSessionAttested": True,
            "selectedHandle": "b" * 64,
            "selectedCaptureToken": 7,
            "selectedCaptureViewId": 11,
            "selectedCaptureGeneration": 0,
            "selectedEpoch": 2,
            "selectedTailFirstOrdinal": 2,
            "selectedTailCount": frame_count - 1,
            "firstFragmentReinjected": False,
            "captureFactsClosed": True,
            "wasRunning": True,
            "closedCount": 1,
            "stopConfirmed": True,
            "stopEvidence": "CLOSED",
            "rootReleased": True,
            "releasedCaptureToken": 7,
            "captureConsumerAtRelease": "selected_request",
        }

    def test_final_home_requires_fresh_canonical_zero_not_legacy_or_setup(self):
        MODULE["validate_final_home"](self.final_home())
        invalid = [None, {}, {"sharedOwner": False}]
        for key, values in {"canonicalOwnerPresent": [True, 0, "false", None],
                            "unifiedOwnerPresent": [True, 0, "false", None],
                            "unifiedPassivePresent": [True, 0, "false", None],
                            "witness": ["setup", "response-visible"],
                            "source": ["sharedSpends.hasOwner"],
                            "observations": [0, 2, True]}.items():
            for value in values:
                invalid.append({**self.final_home(), key: value})
        for value in invalid:
            with self.subTest(value=value), self.assertRaises(AdapterError):
                MODULE["validate_final_home"](value)

    def selected_authorization(self):
        return {"rootRecordReadDelta": 2, "selectedPasscodePromptDelta": 1,
                "syntheticOsAuthenticationPromptDelta": 0}

    def test_actual_app_evidence_has_exact_profile_and_native_call_counts(self):
        evidence = {"schema": "vault.ios-signing-round-app-e2e.v2", "network": "testnet",
                    "syntheticOnly": MODULE["SIGNING_SYNTHETIC_ONLY"],
                    "signingRound": {"profile": "two-round", "scanCount": 2,
                                     "reviewCalls": 2, "approveCalls": 2, "finishCalls": 2,
                                     "selectedAuthorizations": [self.selected_authorization() for _ in range(2)],
                                     "finalHome": self.final_home(),
                                     "unifiedHandoffs": [self.request_handoff()]}}
        MODULE["validate_app_evidence"](evidence, "two-round", 10)
        evidence["signingRound"]["finishCalls"] = 1
        with self.assertRaises(AdapterError):
            MODULE["validate_app_evidence"](evidence, "two-round", 10)

    def test_request_handoff_rejects_identity_replay_order_and_shape_mutations(self):
        good = self.request_handoff()
        MODULE["validate_ios_request_handoff"](good, 10)
        mutations = (
            lambda value: value.update(selectedCaptureToken=8),
            lambda value: value.update(selectedCaptureViewId=12),
            lambda value: value.update(selectedCaptureGeneration=1),
            lambda value: value.update(sameCaptureTransferred=False),
            lambda value: value.update(sameStableSessionAttested=False),
            lambda value: value.update(selectedHandle=value["sourceHandle"]),
            lambda value: value.update(selectedHandle="not-a-capture-handle"),
            lambda value: value.update(selectedEpoch=value["sourceEpoch"]),
            lambda value: value.update(captureConsumerAtRelease="source_terminal_address"),
            lambda value: value.update(firstFragmentReinjected=True),
            lambda value: value.update(selectedTailFirstOrdinal=1),
            lambda value: value.update(selectedTailCount=10),
            lambda value: value.update(physicalCameraEvidence=True),
            lambda value: value.update(evidenceScope="physical_camera"),
            lambda value: value["logicalLifecycleOrder"].insert(2, "captureRootReleased"),
            lambda value: value["logicalLifecycleOrder"].reverse(),
            lambda value: value.update(extra=True),
            lambda value: value.pop("sourceFenced"),
            lambda value: value.update(captureToken=True),
        )
        for mutate in mutations:
            changed = copy.deepcopy(good)
            mutate(changed)
            with self.subTest(changed=changed), self.assertRaises(AdapterError):
                MODULE["validate_ios_request_handoff"](changed, 10)

    def test_signing_evidence_requires_current_schema_and_explicit_logical_provenance(self):
        evidence = {"schema": "vault.ios-signing-round-app-e2e.v2", "network": "testnet",
                    "syntheticOnly": MODULE["SIGNING_SYNTHETIC_ONLY"],
                    "signingRound": {"profile": "ordinary", "scanCount": 1,
                                     "reviewCalls": 1, "approveCalls": 1, "finishCalls": 1,
                                     "selectedAuthorizations": [self.selected_authorization()],
                                     "finalHome": self.final_home(),
                                     "unifiedHandoffs": [self.request_handoff(9)]}}
        MODULE["validate_app_evidence"](evidence, "ordinary", 9)
        for mutate in (
            lambda value: value.update(schema="vault.ios-signing-round-app-e2e.v1"),
            lambda value: value.update(syntheticOnly=["decoded camera frames"]),
            lambda value: value.pop("syntheticOnly"),
            lambda value: value["signingRound"].pop("selectedAuthorizations"),
            lambda value: value["signingRound"].update(selectedAuthorizations=[]),
            lambda value: value["signingRound"]["selectedAuthorizations"][0].update(rootRecordReadDelta=1),
            lambda value: value["signingRound"]["selectedAuthorizations"][0].update(selectedPasscodePromptDelta=0),
            lambda value: value["signingRound"]["selectedAuthorizations"][0].update(selectedPasscodePromptDelta=2),
            lambda value: value["signingRound"]["selectedAuthorizations"][0].update(selectedPasscodePromptDelta=True),
            lambda value: value["signingRound"]["selectedAuthorizations"][0].update(syntheticOsAuthenticationPromptDelta=1),
            lambda value: value["signingRound"]["selectedAuthorizations"][0].update(extra=True),
        ):
            changed = copy.deepcopy(evidence)
            mutate(changed)
            with self.assertRaises(AdapterError):
                MODULE["validate_app_evidence"](changed, "ordinary", 9)

    def test_qr_cycle_comes_from_ordered_successful_attachments_and_calls_real_verifier(self):
        uuid = "01234567-89AB-CDEF-0123-456789ABCDEF"
        rows = [{"suggestedHumanReadableName":
                 f"native-producer-signing-round-ordinary-signed-response-frame-{index:03}_0_{uuid}.png",
                 "exportedFileName": f"frame-{index}.png", "isAssociatedWithFailure": False,
                 "deviceId": self.simulator}
                for index in (1, 2)]
        selected = MODULE["response_rows"](
            rows, "signing-round-ordinary", "signed-response", self.simulator)
        self.assertEqual(selected, rows)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory); exported = root / "exported"; output = root / "output"
            exported.mkdir(); output.mkdir(); verifier = root / "verifier"; verifier.write_text("x")
            for index in (1, 2):
                (exported / f"frame-{index}.png").write_bytes(b"\x89PNG\r\n\x1a\nactual")
            calls = []

            def fake_execute(arguments, *, timeout, stdout_path=None):
                calls.append([str(item) for item in arguments])
                if str(arguments[0]) == "swift":
                    Path(arguments[-1]).write_text(json.dumps({
                        "synthetic": True, "decoder": "Vision", "width": 100, "height": 100,
                        "frames": [f"ur:{self.ur_types['roundResponse']}/{len(calls)}"]}))
                    return subprocess.CompletedProcess(arguments, 0, "", "")
                return subprocess.CompletedProcess(arguments, 0,
                    json.dumps({"case": "base-ordinary-ironwood", "roundIndex": 0,
                                "responseSha256": "a" * 64, "childCount": 1,
                                "signatureCount": 1}), "")

            with mock.patch.dict(MODULE["verify_response_cycle"].__globals__, {"execute": fake_execute}):
                receipt = MODULE["verify_response_cycle"](
                    selected, exported, output, "base-ordinary-ironwood", 0, verifier,
                    self.ur_types["roundResponse"])
            self.assertRegex(receipt["sha256"], r"^[0-9a-f]{64}$")
            self.assertEqual(calls[-1], [str(verifier), "base-ordinary-ironwood", "0",
                                         str(output / "decoded-frames.json")])
            self.assertEqual(json.loads((output / "decoded-frames.json").read_text()),
                             [f"ur:{self.ur_types['roundResponse']}/1",
                              f"ur:{self.ur_types['roundResponse']}/2"])

    def test_case_catalog_is_fixed_to_four_exact_selectors(self):
        selectors = [leaf for case in MODULE["CASES"].values()
                     for _, leaf, _, _ in case["invocations"]]
        self.assertEqual(selectors, [
            "testCanonicalSigningRoundOrdinaryDone",
            "testCanonicalSigningRoundTwoRoundContinuation",
            "testCanonicalSigningRoundVotingSingle",
            "testCanonicalSigningRoundVotingMulti",
        ])

    def test_normalized_result_has_exact_central_schema_without_manual_inputs(self):
        source = {"head": "1" * 40, "tree": "2" * 40,
                  "filesSha256": "3" * 64, "dirty": False}
        selector = "RunnerAppUITests/AppFlowUITests/testCanonicalSigningRoundOrdinaryDone"
        counts = {"total": 1, "executed": 1, "passed": 1, "failed": 0,
                  "skipped": 0, "notRun": 0, "expectedFailures": 0}
        result = MODULE["normalized_result"](
            "ios-ordinary-completion", "ordinary", selector, source,
            "4" * 64, "5" * 64, counts, "Done then locked Home",
            "6" * 64, "7" * 64, "8" * 64, self.final_home(), "9" * 64)
        self.assertEqual(set(result), {"schema", "caseId", "invocationId", "platform",
            "flow", "testId", "source", "build", "execution", "completion", "originalPczt"})
        self.assertEqual(result["schema"], "vizor.signing-ui-result.v1")
        self.assertEqual(result["execution"]["counts"], counts)
        self.assertIs(result["completion"]["observed"], True)
        self.assertEqual(result["completion"]["nativeFinalHome"], self.final_home())
        self.assertIs(result["originalPczt"]["verified"], True)
        self.assertNotIn("completionObserved", result)
        self.assertNotIn("originalPcztVerified", result)


if __name__ == "__main__":
    unittest.main()
