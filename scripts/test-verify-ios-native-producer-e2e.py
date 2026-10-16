#!/usr/bin/env python3
"""Pure fail-closed tests for the iOS native-producer host verifier."""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-native-producer-e2e.py"))
SIMULATOR = "owned-simulator"


def test_manifest():
    return {"RunnerAppUITests": {
        "TestHostBundleIdentifier": LANE["RUNNER_PACKAGE"],
        "TestHostPath": "__TESTROOT__/RunnerAppUITests-Runner.app",
        "TestBundlePath": LANE["DESTINATION_TEST_BUNDLE"],
        "UITargetAppPath": "__TESTROOT__/Runner.app",
    }, "__xctestrun_metadata__": {"FormatVersion": 1}}


def deployment_fixture(root):
    app, runner = root / "Runner.app", root / "RunnerAppUITests-Runner.app"
    for bundle, identifier in ((app, LANE["PACKAGE"]), (runner, LANE["RUNNER_PACKAGE"])):
        bundle.mkdir()
        (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier}))
        (bundle / "payload").write_text("selected-build")
    base, selected = root / "base.xctestrun", root / "selected.xctestrun"
    base.write_bytes(plistlib.dumps(test_manifest()))
    LANE["inject_test_manifest"](base, selected)
    return app, runner, selected


def barrier_fixture(root):
    app, runner, selected = deployment_fixture(root)
    installed_app, installed_runner = root / "Installed.app", root / "InstalledRunner.app"
    shutil.copytree(app, installed_app)
    shutil.copytree(runner, installed_runner)
    app_data, runner_data = root / "AppData", root / "RunnerData"
    for data in (app_data, runner_data):
        (data / "Documents").mkdir(parents=True)
    run_id = plistlib.loads(selected.read_bytes())["RunnerAppUITests"]["TestingEnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUN_ID"]
    identity = LANE["container_identity"](runner_data)
    ready = runner_data / "Documents" / f"seal-native-producer-{run_id}-ready.json"
    ready.write_text(json.dumps({"schema": "seal.ios-native-producer-ready.v1", "runId": run_id,
                                "runnerDataContainer": identity["path"],
                                "directoryDevice": identity["device"], "directoryInode": identity["inode"]}))
    ack = ready.with_name(ready.name.replace("-ready.json", "-ack.json"))
    artifact = {"appPath": app, "runnerPath": runner, "testRunPath": selected,
                "installedAppHashes": LANE["app_identity"](app), "testRunnerHashes": LANE["tree_identity"](runner),
                "testRunSha256": LANE["sha256"](selected), "runId": run_id,
                "runtimeNonce": plistlib.loads(selected.read_bytes())["RunnerAppUITests"]["TestingEnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"]}
    def fake_command(arguments, **_):
        if arguments[:3] != ["xcrun", "simctl", "get_app_container"] or arguments[3] != SIMULATOR:
            raise AssertionError("Unexpected command at the deployment barrier")
        return str({(LANE["PACKAGE"], "data"): app_data, (LANE["RUNNER_PACKAGE"], "data"): runner_data,
                    (LANE["PACKAGE"], "app"): installed_app, (LANE["RUNNER_PACKAGE"], "app"): installed_runner}[
                       (arguments[4], arguments[5])])
    return artifact, app_data, runner_data, ready, ack, fake_command, installed_runner


def runtime_fixture(root):
    artifact, old_data, runner_data, _ready, _ack, command, installed_runner = barrier_fixture(root)
    prelaunch = {"app": LANE["container_identity"](old_data), "runner": LANE["container_identity"](runner_data)}
    data = root / "ManagedLaunchData"
    documents = data / "Documents"
    documents.mkdir(parents=True)
    identity = LANE["container_identity"](data)
    marker = documents / f"seal-ios-native-producer-{artifact['runId']}-execution.json"
    marker.write_text(json.dumps({"schema": "seal.ios-native-producer-execution.v1", "runId": artifact["runId"],
        "runtimeNonce": artifact["runtimeNonce"], "dataContainer": identity["path"],
        "directoryDevice": identity["device"], "directoryInode": identity["inode"]}))
    execution = LANE["execution_container"](data, artifact["runId"], artifact["runtimeNonce"], ())
    ready = documents / f"seal-ios-native-producer-{artifact['runId']}-runtime-ready.json"
    ready.write_text(json.dumps({"schema": "seal.ios-native-producer-runtime-ready.v1", "execution": execution}))
    ack = ready.with_name(ready.name.replace("-ready.json", "-ack.json"))
    def selected(arguments, **kwargs):
        if arguments[4:] == [LANE["PACKAGE"], "data"]:
            return str(data)
        return command(arguments, **kwargs)
    return artifact, old_data, data, runner_data, marker, ready, ack, prelaunch, selected, installed_runner


def ui_receipt(profile="maximum-no-change"):
    return {
        "schema": LANE["UI_SCHEMA"], "syntheticOnly": True, "profile": profile,
        "runId": "cd" * 32,
        "runtimeNonce": "ef" * 32,
        "actions": [{"sequence": index, "kind": "ui", "label": label}
                    for index, label in enumerate(LANE["EXPECTED_ACTIONS"], start=1)],
        "accountQrFrames": 2, "responseQrFrames": 3, "terminalRoute": "locked-home",
    }


def native_case(profile="maximum-no-change"):
    packaged = {
        "manifestSha256": LANE["MANIFESTS"][profile][1],
        "accountPairingBytes": 481,
        "accountPairingSha256": LANE["FIXTURE_FILES"][profile]["account-pairing.cbor"][1],
        "requestFramesSha256": "1" * 64,
        "requestFrameCount": 2,
    }
    canonical = {"version": 1, "frames": [{
        "index": 0, "count": 1, "size": 21, "modules": "0" * (21 * 21),
    }]}
    matrix = [{
        "index": 0, "count": 1, "size": 21,
        "modulesSha256": hashlib.sha256(("0" * (21 * 21)).encode()).hexdigest(),
    }]
    manifest = json.loads((LANE["FIXTURE_ROOT"] / profile / "manifest.json").read_text())
    facts = copy.deepcopy(manifest["single_review_diagnostic"])
    facts.update({
        "request_id": "2" * 64, "request_digest": "3" * 64,
        "account_commitment": manifest["base_account_commitment"], "review_hash": "5" * 64,
        "action_counts": [], "consensus_branch_id": 1, "conventional_fee_zat": 10_000,
        "expiry_height": 1, "fee_overpay_zat": 0, "inputs": [], "network": "testnet",
        "pool_balances": [], "resource_usage": {}, "schema_version": 2, "scope": {"kind": "single"},
    })
    pool_names = {"Ironwood": "ironwood", "Orchard": "orchard", "Sapling": "sapling"}
    role_names = {"ExternalPayment": "external_payment", "OwnedInternal": "owned_internal"}
    facts["outputs"] = [{
        "action_index": index, "address": output["address"], "address_kind": "synthetic",
        "amount_zat": output["amount_zat"], "memo_hex": "", "memo_kind": "empty",
        "pool": pool_names[output["pool"]], "receiver_hex": "00", "receiver_kind": "synthetic",
        "role": role_names[output["role"]],
    } for index, output in enumerate(facts["outputs"])]
    facts["required_signatures"] = [
        {"action_index": item["action_index"], "pool": pool_names[item["pool"]]}
        for item in facts["required_signatures"]]
    binding = {
        "handle": "1" * 64, "requestId": facts["request_id"],
        "requestDigest": facts["request_digest"], "accountCommitment": facts["account_commitment"],
        "reviewHash": facts["review_hash"], "effectHash": facts["effect_hash"],
        "shieldedSighash": facts["shielded_sighash"],
    }
    events = []
    def add(kind, label, **fields):
        events.append({"sequence": len(events) + 1, "kind": kind, "label": label, **fields})
    add("process", "prepared")
    add("authentication", "presented", authenticationSequence=1)
    add("authentication", "resolved", authenticationSequence=1, source="allow")
    add("pairing", "exported", bytes=481)
    add("pairing", "rendered", frameCount=2)
    add("capture", "account")
    add("scan", "started", handle=binding["handle"])
    operation_id = "8" * 64
    add("scan", "response", ok=True, status="incomplete", handle=binding["handle"], ordinal=1)
    add("runtime", "scanProgress", id=operation_id,
        result={"uniqueFragments": 1, "expectedFragments": 2, "remainingMs": 100_000})
    add("runtime", "scanReady", id=operation_id,
        result={"handle": binding["handle"], "remainingMs": 90_000})
    add("camera", "stopped", handle=binding["handle"], wasRunning=True, confirmed=True)
    add("scan", "response", ok=True, status="sharedSpendAccepted", handle=binding["handle"], ordinal=2)
    add("authentication", "presented", authenticationSequence=2)
    add("authentication", "resolved", authenticationSequence=2, source="allow")
    add("review", "native", bindingBytes=224, reviewJsonBytes=400)
    add("runtime", "review", id=operation_id,
        result={"review": facts, "binding": binding, "remainingMs": 80_000})
    add("capture", "review")
    add("spend", "begun", status=0)
    add("authentication", "presented", authenticationSequence=3)
    add("authentication", "resolved", authenticationSequence=3, source="allow")
    add("spend", "finished", bytes=500)
    add("spend", "rendered", frameCount=1)
    add("capture", "response")
    add("runtime", "revoked", id=operation_id, result={})
    add("capture", "complete")
    def snapshot(label, reads, auths, runtime, render):
        return {"label": label, "protectedReads": reads, "nativeCreations": 1,
                "authPresented": auths, "authResolved": auths, "scanCaptureCount": 2 if auths > 1 else 0,
                "cameraStopCount": 1 if auths > 1 else 0, "runtimeEventCount": runtime,
                "renderCount": render}
    evidence = {
        "schema": "seal.ios-native-producer-app-e2e.v1", "syntheticCustodyOnly": True,
        "network": "testnet", "profile": profile,
        "execution": {"schema": "seal.ios-native-producer-execution.v1", "runId": "cd" * 32,
                      "runtimeNonce": "ef" * 32,
                      "dataContainer": "/shape-only-container", "directoryDevice": "1", "directoryInode": "2",
                      "anchorSha256": "ef" * 32},
        "fixture": {key: packaged[key] for key in (
            "manifestSha256", "accountPairingBytes", "accountPairingSha256", "requestFramesSha256")},
        "events": events,
        "snapshots": [snapshot("account", 1, 1, 0, 0), snapshot("review", 2, 2, 3, 0),
                      snapshot("response", 3, 3, 3, 1), snapshot("complete", 3, 3, 4, 1)],
        "pairing": {"status": 0, "bytes": 481, "sha256": packaged["accountPairingSha256"],
                    "fixtureBytes": 481, "fixtureSha256": packaged["accountPairingSha256"],
                    "exactMatch": True, "renderStatus": 0, "displayBytes": 100,
                    "frameCount": 2, "matrices": [
                        {"index": index, "count": 2, "size": 21, "modulesSha256": "6" * 64}
                        for index in range(2)]},
        "review": {"status": 0, "bindingBytes": 224, "reviewJsonBytes": 400,
                   "packetBytes": 624, "binding": binding, "json": facts},
        "response": {"bytes": 500, "sha256": "7" * 64,
                     "render": {"beforeStatus": 0, "beforePhase": 8, "renderStatus": 0,
                                "displayBytes": 100, "afterStatus": 0, "afterPhase": 8},
                     "frameCount": 1, "matrices": matrix,
                     "cleanup": {"phaseBeforeStatus": 0, "phaseBefore": 8,
                                 "phaseAfterStatus": 2, "phaseAfter": 0}},
        "authentication": {"presented": 3, "resolved": 3, "events": [item for sequence in range(1, 4)
            for item in ({"sequence": sequence, "event": "presented"},
                         {"sequence": sequence, "event": "resolved", "source": "allow"})]},
    }
    return evidence, packaged, canonical


class NativeProducerVerifierTests(unittest.TestCase):
    def test_native_ready_and_review_use_the_existing_three_hundred_second_grant(self):
        for ready_ms, review_ms in ((299_999, 299_997), (300_000, 300_000)):
            evidence, packaged, matrices = native_case()
            for event in evidence["events"]:
                if event["kind"] == "runtime" and event["label"] in ("scanReady", "review"):
                    event["result"]["remainingMs"] = ready_ms if event["label"] == "scanReady" else review_ms
                if event["kind"] == "runtime" and event["label"] == "scanProgress":
                    event["result"]["remainingMs"] = 120_000
            with self.subTest(ready_ms=ready_ms, review_ms=review_ms):
                LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, matrices)
        for label, limits in (("scanProgress", (120_001, 299_999)),
                              ("scanReady", (0, True, False, 299_999.0, 300_001)),
                              ("review", (0, True, False, 299_999.0, 300_001))):
            for remaining in limits:
                evidence, packaged, matrices = native_case()
                next(event for event in evidence["events"]
                     if event["kind"] == "runtime" and event["label"] == label)["result"]["remainingMs"] = remaining
                with self.subTest(label=label, remaining=remaining), self.assertRaises(RuntimeError):
                    LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, matrices)

    def test_full_review_window_does_not_waive_review_binding_owner_or_revocation(self):
        for mutation in ("review", "binding", "owner", "revocation", "phase"):
            evidence, packaged, matrices = native_case()
            runtime = {event["label"]: event for event in evidence["events"] if event["kind"] == "runtime"}
            for label in ("scanReady", "review"):
                runtime[label]["result"]["remainingMs"] = 299_999
            if mutation == "review":
                runtime["review"]["result"]["review"] = {**runtime["review"]["result"]["review"], "fee_zat": 1}
            elif mutation == "binding":
                runtime["review"]["result"]["binding"] = {**runtime["review"]["result"]["binding"], "handle": "ab" * 32}
            elif mutation == "owner":
                runtime["scanReady"]["result"]["handle"] = "ab" * 32
            elif mutation == "revocation":
                runtime["revoked"]["result"] = {"unexpected": True}
            else:
                runtime["scanReady"]["label"] = "scanProgress"
            with self.subTest(mutation=mutation), self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, matrices)

    def test_native_runtime_ack_anchors_managed_launch_before_fixture_evidence(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            artifact, old, data, runner, marker, ready, ack, prelaunch, command, _ = runtime_fixture(root)
            shutil.rmtree(old)  # Actual regression: first managed launch retires the prelaunch app root.
            stale = data / "Documents/seal-ios-native-producer-old-response.cbor"
            stale.write_bytes(b"public stale response")
            process = Mock()
            process.poll.return_value = None
            function = LANE["await_execution_anchor"]
            with patch.dict(function.__globals__, command=command):
                anchors = function(process, artifact, SIMULATOR, root, prelaunch, time.monotonic() + 2)
            self.assertEqual(anchors, {"app": LANE["container_identity"](data), "runner": LANE["container_identity"](runner)})
            self.assertTrue(marker.is_file() and ready.is_file())
            self.assertFalse(stale.exists())
            self.assertTrue(json.loads((root / "execution-anchor.json").read_bytes())["managedFirstLaunchTransition"])
            expected = LANE["execution_container"](data, artifact["runId"], artifact["runtimeNonce"], ())
            self.assertEqual(json.loads(ack.read_bytes()), {"schema": "seal.ios-native-producer-runtime-ack.v1",
                "runId": artifact["runId"], "runtimeNonce": artifact["runtimeNonce"], "anchorSha256": expected["anchorSha256"]})
            self.assertTrue(all(not (data / "Documents" / f"seal-ios-native-producer-{profile}.json").exists()
                                for profile in LANE["PROFILES"]), "host must acknowledge before fixture evidence exists")

    def test_native_runtime_nonce_marker_ready_bytes_runner_or_stale_path_cannot_be_waived(self):
        mutations = (
            lambda artifact, _data, _runner, _marker, _ready, _installed: artifact.__setitem__("runtimeNonce", "ab" * 32),
            lambda _artifact, _data, _runner, marker, _ready, _installed: marker.write_text(marker.read_text().replace('"directoryInode": "', '"directoryInode": "1')),
            lambda _artifact, _data, _runner, _marker, ready, _installed: ready.write_text("{}"),
            lambda _artifact, _data, _runner, _marker, _ready, installed: (installed / "payload").write_text("wrong runner"),
            lambda _artifact, _data, runner, _marker, _ready, _installed: runner.rename(runner.with_name("ReplacedRunner")),
            lambda _artifact, data, _runner, _marker, _ready, _installed: (data / "Documents/seal-ios-native-producer-link").symlink_to(data),
        )
        for index, mutate in enumerate(mutations):
            with self.subTest(mutation=index), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                artifact, _old, data, runner, marker, ready, ack, prelaunch, command, installed = runtime_fixture(root)
                mutate(artifact, data, runner, marker, ready, installed)
                process = Mock()
                process.poll.return_value = None
                function = LANE["await_execution_anchor"]
                with patch.dict(function.__globals__, command=command):
                    with self.assertRaises((RuntimeError, OSError)):
                        function(process, artifact, SIMULATOR, root, prelaunch, time.monotonic() + 2)
                self.assertFalse(ack.exists())

    def test_native_runtime_second_mapping_change_and_no_ready_are_failures(self):
        for remap in (True, False):
            with self.subTest(remap=remap), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                artifact, _old, data, _runner, _marker, ready, ack, prelaunch, command, _ = runtime_fixture(root)
                replacement = root / "SecondLaunchData"
                shutil.copytree(data, replacement)
                calls = 0
                def changing(arguments, **kwargs):
                    nonlocal calls
                    if arguments[4:] == [LANE["PACKAGE"], "data"]:
                        calls += 1
                        return str(replacement if calls > 1 else data)
                    return command(arguments, **kwargs)
                if not remap:
                    ready.unlink()
                process = Mock()
                process.poll.return_value = None
                function = LANE["await_execution_anchor"]
                with patch.dict(function.__globals__, command=changing if remap else command), \
                        patch("time.monotonic", side_effect=[0, 91]), patch("time.sleep"):
                    with self.assertRaisesRegex(RuntimeError, "changed while binding|Timed out"):
                        function(process, artifact, SIMULATOR, root, prelaunch, 90)
                self.assertFalse(ack.exists())

    def test_prelaunch_ack_follows_exact_deployed_byte_and_container_checks(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            artifact, data, runner_data, ready, ack, command, _ = barrier_fixture(root)
            stale = data / "Documents/seal-ios-native-producer-old.json"
            stale.write_text("public stale evidence")
            function = LANE["acknowledge_prelaunch"]
            original_check = LANE["require_artifact_identity"]
            checked = []
            def check(*args, **kwargs):
                self.assertFalse(ack.exists(), "app could launch before installed-byte verification")
                original_check(*args, **kwargs)
                checked.append(True)
            process = Mock()
            process.poll.return_value = None
            with patch.dict(function.__globals__, command=command, require_artifact_identity=check):
                anchors = function(process, artifact, SIMULATOR, root, time.monotonic() + 2)
            self.assertEqual(checked, [True])
            self.assertEqual(anchors, {"app": LANE["container_identity"](data),
                                       "runner": LANE["container_identity"](runner_data)})
            self.assertFalse(stale.exists())
            self.assertEqual(json.loads(ack.read_bytes()), {"schema": "seal.ios-native-producer-ack.v1", "runId": artifact["runId"]})
            self.assertEqual((root / "prelaunch-ready.json").read_bytes(), ready.read_bytes())
            self.assertEqual(json.loads((root / "deployment-anchor.json").read_bytes()), anchors)

    def test_prelaunch_wrong_run_root_bytes_or_unsafe_files_never_receive_ack(self):
        mutations = (
            lambda ready, _data, _installed: ready.write_text(ready.read_text().replace('"runId": "', '"runId": "ab')),
            lambda ready, _data, _installed: ready.write_text(ready.read_text().replace('"directoryInode": "', '"directoryInode": "1')),
            lambda _ready, _data, installed: (installed / "payload").write_text("wrong runner"),
            lambda _ready, data, _installed: (data / "Documents/seal-ios-native-producer-unsafe").mkdir(),
            lambda _ready, data, _installed: (data / "Documents/seal-ios-native-producer-link").symlink_to(data / "Documents"),
        )
        for index, mutate in enumerate(mutations):
            with self.subTest(mutation=index), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                artifact, data, _runner_data, ready, ack, command, installed = barrier_fixture(root)
                mutate(ready, data, installed)
                process = Mock()
                process.poll.return_value = None
                function = LANE["acknowledge_prelaunch"]
                with patch.dict(function.__globals__, command=command):
                    with self.assertRaises((RuntimeError, OSError)):
                        function(process, artifact, SIMULATOR, root, time.monotonic() + 2)
                self.assertFalse(ack.exists())

    def test_prelaunch_has_one_deadline_and_rejects_exit_or_missing_ready(self):
        for exited in (True, False):
            with self.subTest(exited=exited), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                artifact, _data, _runner_data, ready, ack, command, _ = barrier_fixture(root)
                ready.unlink()
                process = Mock()
                process.poll.return_value = 70 if exited else None
                function = LANE["acknowledge_prelaunch"]
                with patch.dict(function.__globals__, command=command), \
                        patch("time.monotonic", side_effect=[0, 91]), patch("time.sleep"):
                    with self.assertRaisesRegex(RuntimeError, "exited before|Timed out"):
                        function(process, artifact, SIMULATOR, root, 90)
                self.assertFalse(ack.exists())

    def test_container_replacement_and_cross_profile_or_stale_run_evidence_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            data = Path(temporary) / "Data"
            documents = data / "Documents"
            documents.mkdir(parents=True)
            run_id = "cd" * 32
            nonce = "ef" * 32
            identity = LANE["container_identity"](data)
            marker = documents / f"seal-ios-native-producer-{run_id}-execution.json"
            raw = json.dumps({"schema": "seal.ios-native-producer-execution.v1", "runId": run_id, "runtimeNonce": nonce,
                              "dataContainer": identity["path"], "directoryDevice": identity["device"],
                              "directoryInode": identity["inode"]}).encode()
            marker.write_bytes(raw)
            expected = {**json.loads(raw), "anchorSha256": hashlib.sha256(raw).hexdigest()}
            for profile in LANE["PROFILES"]:
                (documents / f"seal-ios-native-producer-{profile}.json").write_text(json.dumps({"profile": profile, "execution": expected}))
            self.assertEqual(LANE["execution_container"](data, run_id, nonce), expected)
            profile_file = documents / f"seal-ios-native-producer-{LANE['PROFILES'][-1]}.json"
            original = profile_file.read_bytes()
            changed = json.loads(original)
            changed["execution"]["runId"] = "ab" * 32
            profile_file.write_text(json.dumps(changed))
            with self.assertRaisesRegex(RuntimeError, "between profiles"):
                LANE["execution_container"](data, run_id, nonce)
            profile_file.write_bytes(original)
            with self.assertRaises(OSError):
                LANE["execution_container"](data, "ab" * 32, nonce)
            data.rename(data.with_name("RetainedData"))
            shutil.copytree(data.with_name("RetainedData"), data)
            with self.assertRaisesRegex(RuntimeError, "changed"):
                LANE["require_containers"]({"app": identity})
            with self.assertRaisesRegex(RuntimeError, "changed after"):
                LANE["execution_container"](data, run_id, nonce)

    def test_owned_xcodebuild_is_reaped_on_barrier_failure_nonzero_and_timeout(self):
        function = LANE["execute_ui_test"]
        for outcome in ("barrier-failure", "runtime-failure", "hard-kill", "nonzero", "timeout", "pass"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as temporary:
                process = Mock()
                process.returncode = None
                process.poll.side_effect = lambda: process.returncode
                def wait(**_):
                    if outcome == "hard-kill" and process.returncode is None:
                        raise subprocess.TimeoutExpired("owned-xcodebuild", 5)
                    process.returncode = 70 if outcome == "nonzero" else 0
                    return process.returncode
                process.wait.side_effect = wait
                def terminate():
                    if outcome != "hard-kill":
                        process.returncode = -15
                process.terminate.side_effect = terminate
                process.kill.side_effect = lambda: setattr(process, "returncode", -9)
                barrier = Mock(return_value={})
                runtime = Mock(return_value={})
                if outcome in ("barrier-failure", "hard-kill"):
                    barrier.side_effect = RuntimeError("barrier failure")
                if outcome == "runtime-failure":
                    runtime.side_effect = RuntimeError("runtime barrier failure")
                clock = [0, 0, 0, 1801] if outcome == "timeout" else [0, 0, 0, 1]
                with patch.dict(function.__globals__, acknowledge_prelaunch=barrier, await_execution_anchor=runtime,
                                require_containers=lambda *_: None), \
                        patch("subprocess.Popen", return_value=process), patch("time.monotonic", side_effect=clock):
                    if outcome == "pass":
                        self.assertEqual(function(["owned-xcodebuild"], {}, SIMULATOR, Path(temporary)), {})
                    else:
                        with self.assertRaises(RuntimeError):
                            function(["owned-xcodebuild"], {}, SIMULATOR, Path(temporary))
                self.assertIsNotNone(process.poll())
                self.assertEqual(process.terminate.call_count, int(outcome in ("barrier-failure", "runtime-failure", "hard-kill", "timeout")))
                self.assertEqual(process.kill.call_count, int(outcome == "hard-kill"))

    def test_ui_and_native_receipts_cannot_cross_run_or_execution_anchors(self):
        with self.assertRaisesRegex(RuntimeError, "another run"):
            LANE["verify_ui_receipt"](ui_receipt(), "maximum-no-change", run_id="ab" * 32)
        evidence, packaged, matrices = native_case()
        expected = {**evidence["execution"], "directoryInode": "3"}
        with self.assertRaisesRegex(RuntimeError, "another execution"):
            LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, matrices, expected_execution=expected)

    def test_frozen_fixture_contract_is_exact(self):
        identity = LANE["verify_fixture_contract"]()
        self.assertEqual(set(identity), {
            "INDEX.json", "README.md",
            *{f"{profile}/{name}" for profile in LANE["PROFILES"]
              for name in ("manifest.json", *LANE["FIXTURE_FILES"][profile])},
        })

    def test_missing_wrong_profile_and_extra_fixture_fail_closed(self):
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-fixtures-") as temporary:
            copied = Path(temporary) / "native-vault-producer"
            shutil.copytree(LANE["FIXTURE_ROOT"], copied)
            shutil.rmtree(copied / LANE["PROFILES"][0])
            with self.assertRaisesRegex(RuntimeError, "inventory"):
                LANE["verify_fixture_contract"](copied)
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-fixtures-") as temporary:
            copied = Path(temporary) / "native-vault-producer"
            shutil.copytree(LANE["FIXTURE_ROOT"], copied)
            (copied / "unexpected").write_text("x")
            with self.assertRaisesRegex(RuntimeError, "inventory"):
                LANE["verify_fixture_contract"](copied)

    def test_manifest_and_fixture_hash_mutations_fail_closed(self):
        for relative in ("INDEX.json", "README.md", "maximum-no-change/manifest.json",
                         "v5-external-sapling/request.cbor"):
            with self.subTest(relative=relative), tempfile.TemporaryDirectory(
                    prefix="seal-native-producer-fixtures-") as temporary:
                copied = Path(temporary) / "native-vault-producer"
                shutil.copytree(LANE["FIXTURE_ROOT"], copied)
                path = copied / relative
                path.write_bytes(path.read_bytes() + b"x")
                with self.assertRaises(RuntimeError):
                    LANE["verify_fixture_contract"](copied)

    def test_ui_receipt_requires_exact_profile_actions_counts_and_cleanup(self):
        self.assertEqual(LANE["verify_ui_receipt"](ui_receipt(), "maximum-no-change"), (2, 3))
        mutations = [
            lambda value: value.__setitem__("profile", "foreign"),
            lambda value: value["actions"].pop(),
            lambda value: value["actions"][-1].__setitem__("label", "owner-left-open"),
            lambda value: value.__setitem__("responseQrFrames", 0),
            lambda value: value.__setitem__("terminalRoute", "response"),
            lambda value: value.__setitem__("extra", True),
        ]
        for mutate in mutations:
            altered = copy.deepcopy(ui_receipt())
            mutate(altered)
            with self.subTest(mutate=mutate), self.assertRaises(RuntimeError):
                LANE["verify_ui_receipt"](altered, "maximum-no-change")

    def test_sorted_binding_and_full_lowercase_output_shape_are_accepted(self):
        evidence, packaged, canonical = native_case()
        evidence = json.loads(json.dumps(evidence, sort_keys=True))
        LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, canonical)

    def test_confirmed_stop_precedes_the_original_owners_once_only_terminal(self):
        evidence, packaged, canonical = native_case()
        events = evidence["events"]
        stop = next(event for event in events if event["kind"] == "camera")
        terminal = next(event for event in events if event.get("status") == "sharedSpendAccepted")
        self.assertLess(stop["sequence"], terminal["sequence"])
        LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, canonical)

    def test_scan_rejects_foreign_owners_duplicate_callbacks_and_invalid_stop_order(self):
        handle = "1" * 64
        valid = [
            {"kind": "scan", "label": "started", "handle": handle},
            {"kind": "scan", "label": "response", "handle": handle,
             "ok": True, "status": "incomplete", "ordinal": 1},
            {"kind": "scan", "label": "response", "handle": handle,
             "ok": True, "status": "incomplete", "ordinal": 2},
            {"kind": "camera", "label": "stopped", "handle": handle,
             "wasRunning": True, "confirmed": True},
            {"kind": "scan", "label": "response", "handle": handle,
             "ok": True, "status": "sharedSpendAccepted", "ordinal": 3},
        ]
        def sequenced(events):
            return [{**event, "sequence": index} for index, event in enumerate(events, start=1)]
        LANE["verify_scan_owner_order"](sequenced(valid), handle, 3)
        cases = {}
        for index, name in ((0, "start"), (1, "progress"), (3, "stop"), (4, "terminal")):
            changed = copy.deepcopy(valid)
            changed[index]["handle"] = "2" * 64
            cases[f"foreign-{name}"] = changed
        cases["terminal-before-stop"] = [*valid[:3], valid[4], valid[3]]
        cases["progress-after-stop"] = [*valid[:2], valid[3], valid[2], valid[4]]
        cases["progress-after-terminal"] = [valid[0], valid[1], valid[3], valid[4], valid[2]]
        for index, name in ((0, "start"), (1, "progress"), (3, "stop"), (4, "terminal")):
            cases[f"duplicate-{name}"] = [*valid[:index], valid[index], *valid[index:]]
        cases["duplicate-progress-ordinal"] = copy.deepcopy(valid)
        cases["duplicate-progress-ordinal"][2]["ordinal"] = 1
        cases["stop-not-confirmed"] = copy.deepcopy(valid)
        cases["stop-not-confirmed"][3]["confirmed"] = False
        cases["replacement-after-terminal"] = [*valid, {**valid[0], "handle": "2" * 64}]
        for name, changed in cases.items():
            with self.subTest(case=name), self.assertRaises(RuntimeError):
                LANE["verify_scan_owner_order"](sequenced(changed), handle, 3)

    def test_wrong_binding_matrix_and_owner_cleanup_fail_closed(self):
        for mutate in (
            lambda value: value["review"]["binding"].__setitem__("effectHash", "0" * 64),
            lambda value: value["response"]["matrices"][0].__setitem__("modulesSha256", "0" * 64),
            lambda value: value["response"]["cleanup"].__setitem__("phaseAfterStatus", 0),
            lambda value: value["review"]["json"]["outputs"][0].__setitem__("pool", "Ironwood"),
            lambda value: value["events"].pop(),
        ):
            evidence, packaged, canonical = native_case()
            mutate(evidence)
            with self.subTest(mutate=mutate), self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](evidence, "maximum-no-change", packaged, canonical)

    def test_screenshot_selection_rejects_missing_duplicate_failed_and_wrong_profile(self):
        def row(profile, kind, index, *, failed=False):
            return {
                "suggestedHumanReadableName":
                    f"native-producer-{profile}-{kind}-frame-{index:03}_0_12345678-1234-1234-1234-123456789ABC.png",
                "isAssociatedWithFailure": failed,
            }
        rows = [row("maximum-no-change", "account", 1), row("maximum-no-change", "account", 2)]
        self.assertEqual(len(LANE["screenshot_rows"](rows, "maximum-no-change", "account", 2)), 2)
        for altered in (rows[:1], rows + [copy.deepcopy(rows[-1])],
                        [rows[0], row("maximum-no-change", "account", 2, failed=True)],
                        [row("v5-external-sapling", "account", 1), rows[1]]):
            with self.assertRaises(RuntimeError):
                LANE["screenshot_rows"](altered, "maximum-no-change", "account", 2)

    def test_skipped_failed_extra_and_wrong_xctest_results_are_rejected(self):
        counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
        device = {"deviceId": SIMULATOR, "platform": "iOS Simulator"}
        summary = {"result": "Passed", "totalTestCount": 1, **counts,
                   "devicesAndConfigurations": [{**counts, "device": device}]}
        tests = {"devices": [device], "testNodes": [{
            "nodeType": "Test Case", "nodeIdentifier": LANE["TEST_ID"], "result": "Passed",
            "nodeIdentifierURL": "test://com.apple.xcode/native-producer",
        }]}
        LANE["verify_test_result"](summary, tests, SIMULATOR)
        for mutate_summary, mutate_tests in (
            (lambda value: value.__setitem__("skippedTests", 1), None),
            (lambda value: value.__setitem__("failedTests", 1), None),
            (None, lambda value: value["testNodes"][0].__setitem__("nodeIdentifier", "Other/test()")),
            (None, lambda value: value["testNodes"].append(copy.deepcopy(value["testNodes"][0]))),
        ):
            changed_summary, changed_tests = copy.deepcopy(summary), copy.deepcopy(tests)
            if mutate_summary:
                mutate_summary(changed_summary)
            if mutate_tests:
                mutate_tests(changed_tests)
            with self.assertRaises(RuntimeError):
                LANE["verify_test_result"](changed_summary, changed_tests, SIMULATOR)

    def test_manifest_scrubs_foreign_profiles_and_fixes_no_launch_arguments(self):
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-xctestrun-") as temporary:
            root = Path(temporary)
            source = root / "base.xctestrun"
            manifest = test_manifest()
            manifest["RunnerAppUITests"].update({
                "EnvironmentVariables": {"SEAL_SIGNING_PROFILE": "stale"},
                "TestingEnvironmentVariables": {"SEAL_ADOPTION_NETWORK": "stale"},
                "UITargetAppEnvironmentVariables": {"SEAL_TWO_APP_NAMESPACE": "stale"},
                "UITargetAppCommandLineArguments": ["--stale"],
            })
            source.write_bytes(plistlib.dumps(manifest))
            destination = root / "selected.xctestrun"
            target = LANE["inject_test_manifest"](source, destination)
            run_id = target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUN_ID"]
            nonce = target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"]
            self.assertRegex(run_id, "^[0-9a-f]{64}$")
            self.assertRegex(nonce, "^[0-9a-f]{64}$")
            self.assertNotEqual(run_id, nonce)
            self.assertEqual(target["EnvironmentVariables"], {"SEAL_NATIVE_PRODUCER_RUN_ID": run_id,
                                                              "SEAL_NATIVE_PRODUCER_RUNTIME_NONCE": nonce})
            self.assertEqual(target["TestingEnvironmentVariables"], target["EnvironmentVariables"])
            self.assertEqual(target["UITargetAppEnvironmentVariables"], {})
            self.assertEqual(target["UITargetAppCommandLineArguments"], [])
            self.assertNotIn("UseDestinationArtifacts", target)
            self.assertEqual(target["TestHostBundleIdentifier"], LANE["RUNNER_PACKAGE"])
            self.assertEqual(target["TestBundlePath"], LANE["DESTINATION_TEST_BUNDLE"])
            self.assertEqual(target["TestHostPath"], str(root / "RunnerAppUITests-Runner.app"))
            self.assertEqual(target["UITargetAppPath"], str(root / "Runner.app"))
            repeated = LANE["inject_test_manifest"](source, root / "another-run.xctestrun")
            self.assertNotEqual(repeated["TestingEnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUN_ID"], run_id)

    def test_deployment_baseline_follows_both_installs_and_exact_byte_checks(self):
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-deploy-") as temporary:
            root = Path(temporary)
            app, runner, selected = deployment_fixture(root)
            installed_app, installed_runner = root / "Installed.app", root / "InstalledRunner.app"
            calls = []
            def fake_command(arguments, **_):
                calls.append(arguments)
                self.assertEqual(arguments[:2], ["xcrun", "simctl"])
                self.assertEqual(arguments[3], SIMULATOR)
                if arguments[2] == "install":
                    shutil.copytree(arguments[4], installed_app if arguments[4] == app else installed_runner)
                    return ""
                if arguments[5] == "data":
                    self.assertEqual([call[4] for call in calls[:2]], [app, runner])
                    self.assertEqual(LANE["tree_identity"](installed_runner), LANE["tree_identity"](runner))
                    return str(root / "post-deployment-container")
                return str(installed_app if arguments[4] == LANE["PACKAGE"] else installed_runner)
            check = LANE["deploy_artifacts"]
            with patch.dict(check.__globals__, command=fake_command):
                data = check(app, runner, selected, SIMULATOR,
                             LANE["app_identity"](app), LANE["tree_identity"](runner), LANE["sha256"](selected))
            self.assertEqual(data, root / "post-deployment-container")
            self.assertEqual(len(calls), 5)
            self.assertEqual(calls[-1][4:], [LANE["PACKAGE"], "data"])

    def test_deployment_rejects_reinstallation_settings_or_foreign_runner_before_install(self):
        mutations = [
            lambda target: target.__setitem__("UseDestinationArtifacts", True),
            lambda target: target.__setitem__("TestHostPath", "local-runner"),
            lambda target: target.__setitem__("TestBundlePath", "local-tests"),
            lambda target: target.__setitem__("UITargetAppPath", "local-app"),
            lambda target: target.__setitem__("UITargetAppBundleIdentifier", "foreign"),
            lambda target: target.__setitem__("TestHostBundleIdentifier", "foreign"),
            lambda target: target.__setitem__("TestBundleDestinationRelativePath", "other.xctest"),
        ]
        for mutate in mutations:
            with self.subTest(mutation=mutate), tempfile.TemporaryDirectory() as temporary:
                app, runner, selected = deployment_fixture(Path(temporary))
                manifest = plistlib.loads(selected.read_bytes())
                mutate(manifest["RunnerAppUITests"])
                selected.write_bytes(plistlib.dumps(manifest))
                check = LANE["deploy_artifacts"]
                with patch.dict(check.__globals__, command=lambda *_a, **_k: self.fail("unsafe deployment")):
                    with self.assertRaisesRegex(RuntimeError, "Simulator artifact paths"):
                        check(app, runner, selected, SIMULATOR, LANE["app_identity"](app),
                              LANE["tree_identity"](runner), LANE["sha256"](selected))

    def test_replacement_during_xctest_is_still_rejected_before_evidence_collection(self):
        run = LANE["run_lane"]
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-container-") as temporary:
            root = Path(temporary)
            artifact = {"appPath": root / "Runner.app", "runnerPath": root / "RunnerTests.app",
                        "testRunPath": root / "selected.xctestrun", "installedAppHashes": {},
                        "testRunnerHashes": {}, "testRunSha256": "hash", "runId": "cd" * 32}
            def fake_command(arguments, **_):
                if arguments[:2] == ["xcrun", "xcresulttool"]:
                    return "{}"
                self.assertEqual(arguments[:3], ["xcrun", "simctl", "get_app_container"])
                return str(root / ("replaced-container" if arguments[-1] == "data" else "installed-app"))
            with patch.dict(run.__globals__, command=fake_command,
                            deploy_artifacts=lambda *_: root / "post-deployment-container",
                            execute_ui_test=lambda *_: {"app": {"path": str(root / "post-deployment-container")}, "runner": {}},
                            container_identity=lambda path: {"path": str(path)},
                            verify_test_result=lambda *_: "test-url", require_artifact_identity=lambda *_a, **_k: None,
                            collect_attachment_rows=lambda *_: self.fail("collected replaced-container evidence")), \
                    patch("subprocess.run"):
                with self.assertRaisesRegex(RuntimeError, "data container changed"):
                    run(artifact, SIMULATOR, root)

    def test_installed_app_or_runner_drift_fails_before_data_baseline(self):
        for drift in ("app", "runner"):
            with self.subTest(drift=drift), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                app, runner, selected = deployment_fixture(root)
                destinations = {app: root / "Installed.app", runner: root / "InstalledRunner.app"}
                def fake_command(arguments, **_):
                    if arguments[2] == "install":
                        source = arguments[4]
                        shutil.copytree(source, destinations[source])
                        if source == (app if drift == "app" else runner):
                            (destinations[source] / "payload").write_text("different-build")
                        return ""
                    self.assertNotEqual(arguments[-1], "data", "captured baseline before checking deployed bytes")
                    return str(destinations[app if arguments[4] == LANE["PACKAGE"] else runner])
                check = LANE["deploy_artifacts"]
                with patch.dict(check.__globals__, command=fake_command):
                    with self.assertRaisesRegex(RuntimeError, "identity changed"):
                        check(app, runner, selected, SIMULATOR, LANE["app_identity"](app),
                              LANE["tree_identity"](runner), LANE["sha256"](selected))

    def test_source_or_fixture_drift_is_rejected(self):
        check = LANE["require_source_unchanged"]
        globals_ = check.__globals__
        with patch.dict(globals_, command=lambda *_: "head"), \
                patch.dict(globals_, source_identity=lambda: {"source": "same"}), \
                patch.dict(globals_, verify_fixture_contract=lambda: {"fixture": "changed"}):
            with self.assertRaisesRegex(RuntimeError, "identity changed"):
                check("head", {"source": "same"}, {"fixture": "original"}, "test")

    def test_rng_checker_mutation_invalidates_the_native_build_identity(self):
        check = LANE["require_source_unchanged"]
        globals_ = check.__globals__
        real_command = globals_["command"]
        with tempfile.TemporaryDirectory(prefix="seal-build-source-") as temporary:
            root = Path(temporary)
            names = (
                "scripts/verify-ios-native-producer-e2e.py",
                "scripts/prepare-ios-app-e2e.py",
                "scripts/check-rng-backend.py",
                "app/ios/AppE2E/IOSNativeProducerE2E.swift",
                "app/ios/RunnerAppUITests/AppFlowUITests.swift",
            )
            for name in names:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("original input\n")
            subprocess.run(["git", "init", "--quiet", str(root)], check=True,
                           capture_output=True)
            subprocess.run(["git", "-C", str(root), "add", "--", "."], check=True,
                           capture_output=True)
            def source_command(arguments, **kwargs):
                if arguments == ["git", "rev-parse", "HEAD"]:
                    return "head"
                return real_command(arguments, **kwargs)
            with patch.dict(globals_, ROOT=root, command=source_command,
                            verify_fixture_contract=lambda: {}):
                identity = LANE["source_identity"]()
                self.assertIn("scripts/check-rng-backend.py", identity)
                check("head", identity, {}, "original checker")
                (root / "scripts/check-rng-backend.py").write_text("replaced checker\n")
                with self.assertRaisesRegex(RuntimeError, "identity changed"):
                    check("head", identity, {}, "replaced checker")

    def test_installed_bundle_runner_and_xctestrun_drift_are_rejected(self):
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-artifacts-") as temporary:
            root = Path(temporary)
            app, installed, runner = root / "Runner.app", root / "Installed.app", root / "RunnerTests.app"
            installed_runner = root / "InstalledRunner.app"
            for bundle in (app, installed):
                bundle.mkdir()
                (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
                (bundle / "payload").write_text("same")
            runner.mkdir()
            (runner / "runner").write_text("same")
            shutil.copytree(runner, installed_runner)
            test_run = root / "selected.xctestrun"
            test_run.write_text("same")
            expected_app = LANE["app_identity"](app)
            expected_runner = LANE["tree_identity"](runner)
            expected_test = LANE["sha256"](test_run)
            LANE["require_artifact_identity"](
                app, installed, runner, test_run, expected_app, expected_runner, expected_test,
                installed_runner=installed_runner)
            for target in (installed / "payload", runner / "runner", installed_runner / "runner", test_run):
                original = target.read_text()
                target.write_text("drift")
                with self.subTest(target=target), self.assertRaisesRegex(RuntimeError, "identity changed"):
                    LANE["require_artifact_identity"](
                        app, installed, runner, test_run, expected_app, expected_runner, expected_test,
                        installed_runner=installed_runner)
                target.write_text(original)

    def test_build_only_is_generic_one_lane_and_never_resolves_a_device(self):
        calls = []
        def fake_build(build, current, destination):
            calls.append((build, destination))
            return {
                "appPath": Path("app"), "runnerPath": Path("runner"), "testRunPath": Path("run"),
                "baseTestRunSha256": "base", "testRunSha256": "selected",
                "installedAppHashes": {"Info.plist": "app"}, "testRunnerHashes": {"runner": "runner"},
                "testBundlePath": "bundle",
            }
        args = argparse.Namespace(build_only=True, simulator=None, output=None)
        with tempfile.TemporaryDirectory(prefix="seal-native-producer-build-only-") as temporary:
            args.output = Path(temporary) / "output"
            globals_ = LANE["verify"].__globals__
            with patch.dict(globals_, command=lambda *_: "a" * 40), \
                    patch.dict(globals_, source_identity=lambda: {"source": "hash"}), \
                    patch.dict(globals_, verify_fixture_contract=lambda: {"fixture": "hash"}), \
                    patch.dict(globals_, require_source_unchanged=lambda *_: None), \
                    patch.dict(globals_, build_lane=fake_build), \
                    patch.dict(globals_, owned_simulator=lambda _: self.fail("build-only inspected a Simulator")), \
                    patch.dict(globals_, run_lane=lambda *_: self.fail("build-only ran the app")):
                report = json.loads(LANE["verify"](args).read_text())
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][0], args.output / "build")
        self.assertEqual(calls[0][1], "generic/platform=iOS Simulator")
        self.assertEqual(report["status"], "built")
        self.assertTrue(report["buildOnly"])
        self.assertIn("application UI/runtime native-producer scenarios were not executed", report["notEstablished"])

    def test_build_only_rejects_supplied_simulator_and_runtime_requires_one(self):
        with self.assertRaisesRegex(RuntimeError, "does not accept"):
            LANE["verify"](argparse.Namespace(build_only=True, simulator=SIMULATOR, output=Path("unused")))
        with self.assertRaisesRegex(RuntimeError, "required"):
            LANE["verify"](argparse.Namespace(build_only=False, simulator=None, output=Path("unused")))


if __name__ == "__main__":
    unittest.main()
