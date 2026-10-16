#!/usr/bin/env python3
"""Pure corpus packaging/evidence mutations; shape fakes never prove app signing."""
import argparse
import copy
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import ios_native_corpus as corpus

ROOT = Path(__file__).resolve().parents[1]
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-native-corpus-e2e.py"))
BASE = LANE["base"]
SHAPES = runpy.run_path(str(ROOT / "scripts/test-ios-native-corpus.py"))
LEGACY = runpy.run_path(str(ROOT / "scripts/test-verify-ios-native-producer-e2e.py"))
NETWORK = runpy.run_path(str(ROOT / "scripts/read-signer-network.py"))["signer_network"]


def prepare_shape_app(root, network):
    """Run the real packaging script with bounded, non-cryptographic CLI fakes."""
    defines = next(value.split("=", 1)[1] for value in BASE.build_command(
        root / "build", "generic/platform=iOS Simulator", network=network, native_corpus=True)
        if isinstance(value, str) and value.startswith("DART_DEFINES="))
    environment = {"TARGET_BUILD_DIR": str(root), "UNLOCALIZED_RESOURCES_FOLDER_PATH": "Runner.app",
                   "DERIVED_FILE_DIR": str(root / "generated"), "SEAL_APP_TEST_CONDITIONS": "SEAL_APP_E2E",
                   "CONFIGURATION": "Debug", "PLATFORM_NAME": "iphonesimulator",
                   "PRODUCT_BUNDLE_IDENTIFIER": BASE.PACKAGE, "SEAL_NATIVE_PRODUCER_CORPUS": "native-roundtrip",
                   "DART_DEFINES": defines}
    generated_cases = []
    def fake_command(arguments, **_):
        arguments = [str(item) for item in arguments]
        if "vault-request-qr-fixture" in arguments:
            generated = Path(arguments[-1])
            generated.mkdir(parents=True)
            for name in ("frames.json", "receive-qr-decoded.json"):
                (generated / name).write_text("shape only")
        elif "--show-sdk-path" in arguments:
            return subprocess.CompletedProcess(arguments, 0, stdout="/shape-only-sdk\n")
        elif "read-signer-network.py" == Path(arguments[1]).name:
            return subprocess.CompletedProcess(arguments, 0, stdout=NETWORK(
                os.environ["DART_DEFINES"], require_explicit=True) + "\n")
        elif "native-corpus-request-qr-fixture" in arguments:
            case = next(case for case in corpus.select_cases(network) if case.identifier == arguments[-2])
            destination = Path(arguments[-1])
            destination.parent.mkdir(parents=True, exist_ok=True)
            SHAPES["generated_shape"](case, destination)
            generated_cases.append(case.identifier)
        else:
            if "receive-address-qr.swift" not in " ".join(arguments):
                raise AssertionError(f"Unexpected fake packaging command: {arguments}")
        return subprocess.CompletedProcess(arguments, 0)
    with patch.dict(os.environ, environment, clear=True), patch("subprocess.run", side_effect=fake_command):
        runpy.run_path(str(ROOT / "scripts/prepare-ios-app-e2e.py"))
    if generated_cases != [case.identifier for case in corpus.select_cases(network)]:
        raise AssertionError("Packaging did not generate exactly the selected native-network cases")
    return root / "Runner.app"


def native_shape(case):
    evidence, packaged, canonical = LEGACY["native_case"]()
    expected = SHAPES["shape_review"](case)
    packaged.update({"manifestSha256": case.manifest_sha256,
                     "accountPairingBytes": case.file_record("account")["bytes"],
                     "accountPairingSha256": case.file_record("account")["sha256"]})
    evidence.update(network=case.network, profile=case.identifier)
    evidence["fixture"] = {key: packaged[key] for key in evidence["fixture"]}
    pairing = evidence["pairing"]
    for key in ("bytes", "fixtureBytes"):
        pairing[key] = packaged["accountPairingBytes"]
    for key in ("sha256", "fixtureSha256"):
        pairing[key] = packaged["accountPairingSha256"]
    evidence["review"]["json"] = expected
    binding = evidence["review"]["binding"]
    for target, source in {"requestId": "request_id", "requestDigest": "request_digest",
                           "accountCommitment": "account_commitment", "reviewHash": "review_hash",
                           "effectHash": "effect_hash", "shieldedSighash": "shielded_sighash"}.items():
        binding[target] = expected[source]
    for event in evidence["events"]:
        if (event["kind"], event["label"]) == ("pairing", "exported"):
            event["bytes"] = packaged["accountPairingBytes"]
        if (event["kind"], event["label"]) == ("runtime", "review"):
            event["result"].update(review=expected, binding=binding)
    return evidence, packaged, canonical, copy.deepcopy(expected)


class NativeCorpusAppLaneTests(unittest.TestCase):
    def test_pairing_verification_selects_case_bound_commands_and_preserves_legacy(self):
        decoded = Path("actual-decoded-account-frames.json")
        with patch.object(BASE, "command") as command:
            BASE.verify_pairing_transport(BASE.PROFILES[0], decoded)
            command.assert_called_once_with(
                ["cargo", "run", "--locked", "-p", "seal-test-host", "--", "verify-pairing-context-frames",
                 decoded, BASE.FIXTURE_ROOT / BASE.PROFILES[0] / "account-pairing.cbor"], timeout=180)
        for case in corpus.load_corpus()[0]:
            with self.subTest(case=case.identifier), patch.object(BASE, "command") as command:
                BASE.verify_pairing_transport(case.identifier, decoded, corpus_case=case)
                command.assert_called_once_with(
                    ["cargo", "run", "--locked", "-p", "seal-test-host", "--", "verify-native-corpus-pairing-frames",
                     case.identifier, decoded], timeout=180)
        for case in (None, corpus.select_cases("mainnet")[0]):
            with self.subTest(case=case), patch.object(BASE, "command", side_effect=RuntimeError("pairing rejected")):
                with self.assertRaisesRegex(RuntimeError, "pairing rejected"):
                    BASE.verify_pairing_transport(case.identifier if case else BASE.PROFILES[0], decoded, corpus_case=case)

    def test_attachment_export_and_manifest_use_the_same_selected_test(self):
        for selected in (None, BASE.CORPUS_TEST_ID):
            for wrong_manifest in (False, True):
                with self.subTest(selected=selected, wrong_manifest=wrong_manifest), tempfile.TemporaryDirectory() as temporary:
                    result = Path(temporary) / "result.xcresult"
                    expected_id = selected or BASE.TEST_ID
                    calls = []
                    def export(arguments, **_):
                        calls.append(arguments)
                        self.assertEqual(arguments[:4], ["xcrun", "xcresulttool", "export", "attachments"])
                        self.assertEqual(arguments[arguments.index("--test-id") + 1], expected_id)
                        directory = Path(arguments[arguments.index("--output-path") + 1])
                        directory.mkdir()
                        SHAPES["write_json"](directory / "manifest.json", [{
                            "testIdentifier": "Other/test()" if wrong_manifest else expected_id,
                            "attachments": [{"exportedFileName": "public-fixture.json"}],
                        }])
                    with patch.object(BASE, "command", side_effect=export):
                        def collect():
                            return (BASE.collect_attachment_rows(result) if selected is None
                                    else BASE.collect_attachment_rows(result, test_id=selected))
                        if wrong_manifest:
                            with self.assertRaisesRegex(RuntimeError, "another test"):
                                collect()
                        else:
                            directory, rows = collect()
                            self.assertEqual(directory, result.parent / "attachments-exported")
                            self.assertEqual(rows, [{"exportedFileName": "public-fixture.json"}])
                    self.assertEqual(len(calls), 1)

    def test_corpus_and_legacy_xctest_results_cannot_substitute_for_each_other(self):
        counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
        device = {"deviceId": "owned", "platform": "iOS Simulator"}
        summary = {"result": "Passed", "totalTestCount": 1, **counts,
                   "devicesAndConfigurations": [{**counts, "device": device}]}
        for selected in (BASE.TEST_ID, BASE.CORPUS_TEST_ID):
            tests = {"devices": [device], "testNodes": [{"nodeType": "Test Case", "nodeIdentifier": selected,
                      "result": "Passed", "nodeIdentifierURL": "test://com.apple.xcode/shape-only"}]}
            BASE.verify_test_result(summary, tests, "owned", test_id=selected)
            with self.assertRaisesRegex(RuntimeError, "sole passing test"):
                BASE.verify_test_result(summary, tests, "owned",
                                        test_id=BASE.CORPUS_TEST_ID if selected == BASE.TEST_ID else BASE.TEST_ID)

    def test_build_inputs_select_real_native_network_and_keep_legacy_independent(self):
        for network in ("mainnet", "testnet"):
            for selected in (False, True):
                with self.subTest(network=network, corpus=selected):
                    command = BASE.build_command(Path("build"), "destination", network=network, native_corpus=selected)
                    defines = next(item.split("=", 1)[1] for item in command
                                   if isinstance(item, str) and item.startswith("DART_DEFINES="))
                    self.assertEqual(NETWORK(defines, require_explicit=True), network)
                    self.assertIn("SEAL_NATIVE_PRODUCER_CORPUS=" + ("native-roundtrip" if selected else "legacy"), command)
        self.assertIn("DART_DEFINES=" + BASE.TESTNET_DEFINE, BASE.build_command(Path("build"), "destination"))
        self.assertIn("SEAL_NATIVE_PRODUCER_CORPUS=legacy", BASE.build_command(Path("build"), "destination"))
        with self.assertRaises(RuntimeError):
            BASE.build_command(Path("build"), "destination", network="regtest")

    def test_descriptor_is_runner_only_and_preserves_explicit_deployment_contract(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            manifest = LEGACY["test_manifest"]()
            for key in ("EnvironmentVariables", "TestingEnvironmentVariables", "UITargetAppEnvironmentVariables"):
                manifest["RunnerAppUITests"][key] = {"SEAL_NATIVE_CORPUS_UI_DESCRIPTOR": "stale"}
            source = root / "base.xctestrun"
            source.write_bytes(plistlib.dumps(manifest))
            for value in (None, "public descriptor"):
                destination = root / ("legacy.xctestrun" if value is None else "corpus.xctestrun")
                target = BASE.inject_test_manifest(source, destination, corpus_descriptor=value)
                self.assertNotIn("SEAL_NATIVE_CORPUS_UI_DESCRIPTOR", target["UITargetAppEnvironmentVariables"])
                for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                    expected = {"SEAL_NATIVE_PRODUCER_RUN_ID": target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUN_ID"]}
                    expected["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"] = target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"]
                    if value is not None:
                        expected["SEAL_NATIVE_CORPUS_UI_DESCRIPTOR"] = value
                    self.assertEqual(target[key], expected)
                self.assertNotIn("UseDestinationArtifacts", target)
                self.assertIn("UITargetAppPath", target)
            for value in ("", "x" * (96 * 1024 + 1)):
                with self.assertRaisesRegex(RuntimeError, "Unbounded"):
                    BASE.inject_test_manifest(source, root / "invalid.xctestrun", corpus_descriptor=value)

    def test_real_packaging_script_selects_all_eight_cases_and_validates_complete_reviews(self):
        for network, count in (("mainnet", 5), ("testnet", 3)):
            with self.subTest(network=network), tempfile.TemporaryDirectory() as temporary:
                app = prepare_shape_app(Path(temporary), network)
                packaged, reviews, descriptor = LANE["collect_packaged"](app, network)
                self.assertEqual(len(packaged), count)
                self.assertEqual(list(packaged), list(corpus.CASES[network]))
                self.assertTrue(all(set(value) == corpus.REVIEW_KEYS for value in reviews.values()))
                self.assertEqual(descriptor, corpus.lane_descriptor(network, reviews))
                with self.assertRaisesRegex(RuntimeError, "opposite-network"):
                    LANE["collect_packaged"](app, "testnet" if network == "mainnet" else "mainnet")

    def test_packaged_mutations_fail_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            original = prepare_shape_app(root / "source", "mainnet")
            case_path = Path("seal-app-e2e/native-producer/mainnet-self-payment")
            mutations = [
                lambda app: shutil.rmtree(app / case_path),
                lambda app: (app / case_path / "unexpected").write_text("x"),
                lambda app: (app / case_path / "account-pairing.cbor").write_bytes(b"wrong-account"),
                lambda app: (app / case_path / "manifest.json").write_bytes(b"{}"),
                lambda app: (app / case_path / "expected-review.json").write_text(
                    (app / case_path / "expected-review.json").read_text().replace('"owned_external_payment"', '"owned_internal"')),
                lambda app: (app / case_path / "fixture-manifest.json").write_bytes(b"{}"),
                lambda app: (app / case_path / "request-frames.json").write_bytes(b"{}"),
                lambda app: (app / "seal-app-e2e/native-producer-cases.json").write_bytes(b"{}"),
                lambda app: (app / "seal-app-e2e/native-producer/testnet-external-sapling").mkdir(),
            ]
            for index, mutate in enumerate(mutations):
                app = root / f"mutation-{index}"
                shutil.copytree(original, app)
                mutate(app)
                with self.subTest(mutation=index), self.assertRaises(RuntimeError):
                    LANE["collect_packaged"](app, "mainnet")

    def test_complete_evidence_accepts_correct_network_for_all_eight_shapes(self):
        for case in corpus.load_corpus()[0]:
            evidence, packaged, matrices, expected = native_shape(case)
            with self.subTest(case=case.identifier):
                BASE.verify_native_evidence(evidence, case.identifier, packaged, matrices,
                                            expected_network=case.network, expected_review=expected)
                with self.assertRaisesRegex(RuntimeError, "wrong profile or network"):
                    BASE.verify_native_evidence(evidence, case.identifier, packaged, matrices,
                                                expected_network="testnet" if case.network == "mainnet" else "mainnet",
                                                expected_review=expected)

    def test_full_review_and_lifecycle_mutations_remain_rejected(self):
        case = next(case for case in corpus.select_cases("mainnet") if case.identifier == "mainnet-self-payment")
        mutations = [
            lambda x: x["review"]["json"].__setitem__("fee_zat", 20000.0),
            lambda x: x["review"]["json"]["outputs"][1].__setitem__("role", "owned_internal"),
            lambda x: x["review"]["json"]["inputs"][0].__setitem__("value_zat", 1),
            lambda x: x["review"]["json"]["resource_usage"].__setitem__("required_signatures", True),
            lambda x: x["review"]["json"]["required_signatures"].pop(),
            lambda x: x["review"]["binding"].__setitem__("handle", "ab" * 32),
            lambda x: x["response"]["cleanup"].__setitem__("phaseAfter", 8),
            lambda x: x["snapshots"][-1].__setitem__("protectedReads", 4),
            lambda x: x["authentication"].__setitem__("presented", 2),
            lambda x: next(event for event in x["events"] if event["kind"] == "camera").__setitem__("confirmed", False),
        ]
        for index, mutate in enumerate(mutations):
            evidence, packaged, matrices, expected = native_shape(case)
            mutate(evidence)
            with self.subTest(mutation=index), self.assertRaises(RuntimeError):
                BASE.verify_native_evidence(evidence, case.identifier, packaged, matrices,
                                            expected_network=case.network, expected_review=expected)

    def test_collector_passes_current_bytes_to_original_pczt_and_frame_verifiers(self):
        case = corpus.select_cases("mainnet")[0]
        for substitute in (False, True):
            with self.subTest(substitute=substitute), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                documents, exported = root / "data/Documents", root / "attachments-exported"
                documents.mkdir(parents=True)
                evidence, packaged, matrices, expected = native_shape(case)
                response_bytes = b"shape-only current app response; not a cryptographic receipt"
                evidence["response"].update(corpus.commitment(response_bytes))
                for event in evidence["events"]:
                    if (event["kind"], event["label"]) == ("spend", "finished"):
                        event["bytes"] = len(response_bytes)
                native = documents / f"seal-ios-native-producer-{case.identifier}"
                def fake_execution(*_args, **_kwargs):
                    native.with_suffix(".json").write_text(json.dumps(evidence))
                    Path(str(native) + "-response.cbor").write_bytes(response_bytes)
                    identity = BASE.container_identity(root / "data")
                    return {"app": identity, "runner": identity}
                ui = LEGACY["ui_receipt"](case.identifier)
                ui["responseQrFrames"] = 1
                calls = []
                def fake_command(arguments, **_):
                    calls.append(arguments)
                    if arguments[:4] == ["xcrun", "xcresulttool", "export", "attachments"]:
                        self.assertEqual(arguments[arguments.index("--test-id") + 1], BASE.CORPUS_TEST_ID)
                        self.assertEqual(Path(arguments[arguments.index("--output-path") + 1]), exported)
                        exported.mkdir()
                        SHAPES["write_json"](exported / "manifest.json", [{
                            "testIdentifier": BASE.CORPUS_TEST_ID, "attachments": [],
                        }])
                        return ""
                    if arguments[:2] == ["xcrun", "xcresulttool"]:
                        return "{}"
                    if arguments[:3] == ["xcrun", "simctl", "get_app_container"]:
                        return str(root / ("data" if arguments[-1] == "data" else "installed"))
                    self.assertEqual(arguments[:6], ["cargo", "run", "--locked", "-p", "seal-test-host", "--"])
                    if arguments[6] == "native-corpus-response-qr-fixture":
                        self.assertEqual(arguments[7], case.identifier)
                        self.assertEqual(Path(arguments[8]).read_bytes(), response_bytes)
                        destination = Path(arguments[9])
                        destination.mkdir()
                        (destination / "response.cbor").write_bytes(b"substitute" if substitute else response_bytes)
                        SHAPES["write_json"](destination / "manifest.json", {
                            "schema": "vizor.native-corpus-response-fixture.v1", "case": case.identifier,
                            "network": case.network,
                            "source": {"producer_commit": corpus.PRODUCER_COMMIT, "corpus_index_sha256": corpus.INDEX_SHA256},
                            "response": corpus.commitment(response_bytes),
                            "signature_count": len(expected["required_signatures"]), "proof_or_finalization_verified": False,
                        })
                        SHAPES["qr_shape"](destination / "response-qr", "NativeCorpusSigningResponse", 400)
                        SHAPES["write_json"](destination / "response-qr/expected-matrices.json", matrices)
                    elif arguments[6] == "verify-native-corpus-pairing-frames":
                        self.assertEqual(arguments[7:], [case.identifier, root / "decoded.json"])
                    elif arguments[6] == "verify-native-corpus-response-frames":
                        self.assertEqual(arguments[7], case.identifier)
                        self.assertEqual(Path(arguments[-1]).read_bytes(), response_bytes)
                    else:
                        self.fail("Used a legacy verifier for the new immutable corpus")
                    return "verified shape only"
                def receipt_copy(_row, _exported, destination, _maximum):
                    data = json.dumps(ui).encode()
                    destination.write_bytes(data)
                    return data
                artifact = {"appPath": root / "app", "runnerPath": root / "runner", "testRunPath": root / "run",
                            "installedAppHashes": {}, "testRunnerHashes": {}, "testRunSha256": "hash",
                            "runId": evidence["execution"]["runId"],
                            "runtimeNonce": evidence["execution"]["runtimeNonce"],
                            "packagedFixtures": {case.identifier: packaged}}
                with patch.object(BASE, "command", side_effect=fake_command), \
                        patch.object(BASE, "deploy_artifacts", return_value=root / "data"), \
                        patch.object(BASE, "require_artifact_identity"), \
                        patch.object(BASE, "verify_test_result", return_value="test-url"), \
                        patch.object(BASE, "ui_receipt_row", return_value={}), \
                        patch.object(BASE, "screenshot_rows", return_value=[]), \
                        patch.object(BASE, "copy_attachment", side_effect=receipt_copy), \
                        patch.object(BASE, "decode_screenshots", return_value=(root / "decoded.json", [])), \
                        patch.object(BASE, "execute_ui_test", side_effect=fake_execution), \
                        patch.object(BASE, "execution_container", return_value=evidence["execution"]):
                    if substitute:
                        with self.assertRaisesRegex(RuntimeError, "response authorization"):
                            BASE.run_lane(artifact, "owned", root, corpus_cases=(case,), expected_reviews={case.identifier: expected})
                    else:
                        result = BASE.run_lane(artifact, "owned", root, corpus_cases=(case,), expected_reviews={case.identifier: expected})
                        self.assertEqual(result["profiles"][0]["responseSha256"], corpus.digest(response_bytes))
                verifications = [call[6] for call in calls if call[0] == "cargo"]
                self.assertEqual(verifications, ["verify-native-corpus-pairing-frames", "native-corpus-response-qr-fixture"]
                                 + ([] if substitute else ["verify-native-corpus-response-frames"]))

    def test_build_only_never_resolves_a_device_and_keeps_network_reports_separate(self):
        calls = []
        def fake_build(build, current, destination, network):
            calls.append((build, destination, network))
            return {"appPath": Path("app"), "runnerPath": Path("runner"), "testRunPath": Path("run")}, {}
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            with patch.dict(LANE["verify"].__globals__, source_identity=lambda: {"source": "same"},
                            fixture_identity=lambda: {"fixture": "same"}, require_unchanged=lambda *_: None,
                            build_lane=fake_build), patch.object(BASE, "command", return_value="head"), \
                    patch.object(BASE, "owned_simulator", side_effect=AssertionError("queried Simulator")), \
                    patch.object(BASE, "run_lane", side_effect=AssertionError("ran app")):
                for network in ("mainnet", "testnet"):
                    report = LANE["verify"](argparse.Namespace(
                        network=network, build_only=True, simulator=None, output=output))
                    value = json.loads(report.read_bytes())
                    self.assertEqual(value["status"], "built")
                    self.assertEqual(value["caseIds"], list(corpus.CASES[network]))
                    self.assertIn("application corpus runtime was not executed", value["notEstablished"])
            self.assertTrue((output / "report-mainnet.json").is_file())
            self.assertTrue((output / "report-testnet.json").is_file())
            self.assertEqual(calls, [(output / "build", "generic/platform=iOS Simulator", network)
                                     for network in ("mainnet", "testnet")])

    def test_build_only_rejects_device_and_runtime_requires_one(self):
        for build_only, simulator, error in ((True, "owned", "does not accept"), (False, None, "required")):
            with self.subTest(build_only=build_only), self.assertRaisesRegex(RuntimeError, error):
                LANE["verify"](argparse.Namespace(network="mainnet", build_only=build_only,
                                                  simulator=simulator, output=Path("unused")))


if __name__ == "__main__":
    unittest.main()
