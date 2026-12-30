#!/usr/bin/env python3
"""Focused regressions for the iOS source-part boundary verifier."""
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-source-parts.py"))
SIMULATOR = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
SIMULATOR_NAME = "Advanced source-part Simulator"
RESOURCE_OWNER = "advanced-owner"
DESTINATION = f"platform=iOS Simulator,id={SIMULATOR}"
HIDDEN_ROOT = ROOT / "artifacts/standard-ufvk-20261018"


def write_frozen_root(root, files):
    entries = []
    for relative, value in sorted(files.items()):
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(value)
        entries.append({
            "bytes": len(value), "path": relative,
            "sha256": hashlib.sha256(value).hexdigest(),
        })
    (root / "protocol-v1-manifest.json").write_text(json.dumps({
        "schema": "vizor.vault-protocol-fixtures.v1",
        "protocolNamespace": "vv",
        "kinds": {
            "account": 1, "roundRequest": 4,
            "roundResponse": 5,
        },
        "families": {"runtimeInputs": {
            "root": "runtime-inputs", "requestQr": "runtime-inputs/request-qr",
            "nativeCorpusQr": "runtime-inputs/native-corpus-qr",
            "nativeImmediateQr": "runtime-inputs/native-immediate-qr",
            "signingRound": "runtime-inputs/signing-round-v1",
            "sourcePartBoundary": "runtime-inputs/source-part-boundary",
        }},
        "files": entries,
    }))


def write_resource_manifest(path, *, owner=RESOURCE_OWNER, simulator=SIMULATOR,
                            name=SIMULATOR_NAME):
    path.write_text(json.dumps({
        "owner": owner,
        "ios_simulator": {"id": simulator, "name": name},
    }))


def simulator_inventory(*, simulator=SIMULATOR, name=SIMULATOR_NAME,
                        state="Booted"):
    return json.dumps({"devices": {"runtime": [{
        "udid": simulator, "name": name, "state": state, "isAvailable": True,
    }]}})


def progress(handle, unique, expected):
    return {
        "ok": True, "handle": handle, "status": "incomplete",
        "uniqueFragments": unique, "expectedFragments": expected,

    }


def owner(case, handle, identifier, expected, review):
    first = {"uniqueFragments": 1, "expectedFragments": expected}
    last = {"uniqueFragments": expected - 1, "expectedFragments": expected}
    return {
        "case": case, "handle": handle, "id": identifier, "eventCount": expected + 2,
        "phaseCounts": {"scanProgress": expected - 1, "scanReady": 1, "review": 1, "closedReply": 1},
        "firstProgress": first, "lastProgress": last,
        "scanReady": {"handle": handle},
        "review": {"matchedOracle": True, "operationId": review["operationId"],
                   "reviewBinding": review["reviewBinding"], "memberCount": len(review["members"])},
        "error": None, "terminalReply": {"version": 1, "id": identifier, "status": "closed"}, "terminal": True,
    }


def evidence(manifest, review):
    neutral = ["1" * 64, "2" * 64, "3" * 64]
    selected = ["4" * 64, None, "5" * 64]
    identifiers = ["a" * 64, "b" * 64, "d" * 64]
    baseline = {"protectedReads": 7, "authenticationEvents": 3, "cameraStops": 2,
                "renderEvents": 1, "runtimeEvents": 0, "approveCalls": 0,
                "finishCalls": 0, "generatedResponses": 0}
    deltas = {"protectedReads": 0, "authenticationEvents": 0, "cameraStops": 2,
              "renderEvents": 0, "runtimeEvents": 343, "approveCalls": 0,
              "finishCalls": 0, "generatedResponses": 0}
    totals = {key: baseline[key] + deltas[key] for key in baseline}
    totals["nativeCreations"] = 1
    captures, owners, intakes, handoffs, exits = [], [], [], [], []
    for index, (case, count) in enumerate((("at-source-limit", 256),
                                         ("over-source-limit", 257), ("recovery-request", 83))):
        accepted = index != 1
        handle, identifier = selected[index], identifiers[index]
        reads = baseline["protectedReads"]
        auth = baseline["authenticationEvents"]
        candidate = {"version": 1, "id": identifier, "handle": neutral[index],
                     "generation": index + 1, "phase": "candidate", "result": {}}
        raw = {"status": 4 if accepted else 13, "frameState": 1 if accepted else 0,
               "scanPresent": accepted, "uniqueFragments": 1 if accepted else 0,
               "expectedFragments": count if accepted else 0,
               "protectedReads": reads, "authenticationEvents": auth}
        intake = {"case": case, "neutralHandle": neutral[index],
                  "neutralResponses": [{"ok": True, "handle": neutral[index], "status": "unifiedCandidate"}],
                  "nativeAdoption": raw, "candidateEvent": candidate,
                  "errorEvent": None, "homeObserved": True,
                  "selectedCaptureIndex": len(captures) if accepted else None,
                  "protectedReadsAtStart": reads, "authenticationEventsAtStart": auth,
                  "protectedReadsAtHome": reads,
                  "authenticationEventsAtHome": auth,
                  "nativeActionsAtStart": {"approveCalls": 0, "finishCalls": 0, "generatedResponses": 0},
                  "nativeActionsAtHome": {"approveCalls": 0, "finishCalls": 0, "generatedResponses": 0}}
        record = {"cameraAuthorized": True, "evidenceScope": "synthetic_logical_capture",
                  "physicalCameraEvidence": False, "neutralFragments": 1,
                  "captureInstalled": True, "captureToken": index + 10, "captureViewId": index,
                  "captureGeneration": index + 1, "sourceEpoch": 1, "sourceHandle": neutral[index],
                  "sourceRoot": f"root-{index}", "sourceSession": f"session-{index}",
                  "sourcePreview": f"preview-{index}", "sourceFenced": True,
                  "firstFragmentReinjected": False, "captureFactsClosed": True, "wasRunning": True,
                  "closedCount": 1, "stopConfirmed": True, "stopEvidence": "CLOSED",
                  "rootReleased": True, "releasedCaptureToken": index + 10, "rootReleaseCallbackObserved": True}
        order = ["captureInstalled", "sourceFenced"]
        if accepted:
            value = owner(case, handle, identifier, count, review)
            value["eventCount"] = count + 1
            value["phaseCounts"]["scanProgress"] = count - 2
            value["firstProgress"]["uniqueFragments"] = 2
            owners.append(value)
            responses = [progress(handle, unique, count) for unique in range(2, count)]
            responses.append({"ok": True, "handle": handle, "status": "sharedSpendAccepted"})
            captures.append({"handle": handle, "responses": responses})
            intake["adoptionReply"] = {"version": 1, "id": identifier, "handle": neutral[index],
                "generation": index + 1, "selection": "request", "requestState": "scanning",
                "session": {"version": 1, "id": identifier, "handle": handle, "phase": "scanning",
                            "stagedFinalCandidate": False, "signingRound": True},
                "progress": {"uniqueFragments": 1, "expectedFragments": count}}
            record.update({"hiddenAdoptionObserved": True, "selection": "request",
                "terminalCapture": False, "selectedHandle": handle, "selectedAckObserved": True,
                "sameCaptureTransferred": True, "sameStableSessionAttested": True,
                "selectedEpoch": 2, "selectedCaptureToken": index + 10,
                "selectedCaptureViewId": index, "selectedCaptureGeneration": index + 1,
                "selectedRoot": f"root-{index}", "selectedSession": f"session-{index}",
                "selectedPreview": f"preview-{index}", "selectedTailFirstOrdinal": 2,
                "selectedTailCount": count - 1, "captureConsumerAtRelease": "selected_request"})
            order += ["nativeAdoptionProgress", "nativePrefixConsumed", "sameCaptureTransferred",
                      "nativeSelectionAckAccepted", "selectedTailResumed"]
        else:
            intake["errorEvent"] = dict(candidate, phase="error", result={"code": "resource_limit"})
            owners.append({"case": case, "handle": None, "id": identifier, "eventCount": 1,
                           "phaseCounts": {"unifiedError": 1}, "firstProgress": None, "lastProgress": None,
                           "scanReady": None, "review": None, "error": {"code": "resource_limit"},
                           "terminalReply": None, "terminal": True})
            record["captureConsumerAtRelease"] = "source_unselected"
            order += ["nativeAdoptionRejected"]
        order += ["captureClosedAppDrained", "syntheticCameraClosed"]
        order += ["transferredRequestRenderedHiddenAcknowledged" if accepted else
                  "unselectedSourceRenderedHiddenAcknowledged", "captureRootReleaseCallback",
                  "captureRootReleased"]
        if accepted: order.append("nativeTerminalClosedObserved")
        order.append("homeOwnerZeroObserved")
        intake["rootReleaseReply"] = ({"version": 1, "id": identifier, "handle": handle,
            "selection": "request", "status": "hidden"} if accepted else
            {"version": 1, "id": identifier, "handle": neutral[index], "generation": index + 1, "status": "closed"})
        record["logicalLifecycleOrder"] = order
        intakes.append(intake); handoffs.append(record)
        exits.append({"canonicalOwnerPresent": False, "addressOwnerPresent": False,
                      "sharedOwnerPresent": False, "unifiedOwnerPresent": False, "unifiedPassivePresent": False,
                      "cameraOwnerPresent": False, "vaultBusy": False, "additionalProtectedReads": 0,
                      "storageOwnerPresent": False, "cleanupFault": False,
                      "responseRetained": False, "framesRetained": False})
    return {"schema": "vault.ios-source-part-boundary.v3",
        "captureBoundary": "native-unified-adoption-and-completion", "fixture": copy.deepcopy(manifest),
        "reviewOracleSha256": LANE["REVIEW_ORACLE_SHA256"], "baseline": baseline, "totals": totals,
        "deltas": deltas, "captures": captures, "owners": owners, "intakes": intakes,
        "unifiedHandoffs": handoffs, "homeExits": exits,
        "cameraStopProtectedReads": [{"handle": selected[0], "protectedReads": 7},
                                     {"handle": selected[2], "protectedReads": 7}],
        "sharedSpendCameraStops": [{"handle": selected[0], "wasRunning": True, "confirmed": True},
                                   {"handle": selected[2], "wasRunning": True, "confirmed": True}],
        "sharedSpendRenderEvents": [], "authenticationEvents": [], "cameraAuthorization": 3}



class IOSSourcePartPackagingTests(unittest.TestCase):
    def run_packaging(self, root, *, mode="source-parts", create_request_frames=True,
                      create_signing_round=True, staged_root=None):
        generated = root / "generated"
        copied_sources = []
        commands = []
        original_copyfile = shutil.copyfile

        def fake_command(arguments, **_):
            arguments = [str(item) for item in arguments]
            commands.append(arguments)
            if "vault-request-qr-fixture" in arguments:
                destination = Path(arguments[-1])
                destination.mkdir(parents=True)
                if create_request_frames:
                    (destination / "frames.json").write_text("public request frames")
            elif "preseeded-e2e-wallet-fixture" in arguments:
                destination = Path(arguments[-1])
                destination.mkdir(parents=True)
                (destination / "manifest.json").write_text("public wallet fixture")
            elif "package_signing_round_app_e2e" in arguments:
                if create_signing_round:
                    destination = Path(arguments[-1])
                    destination.mkdir(parents=True)
                    (destination / "manifest.json").write_text("signing round fixture")
            elif "--show-sdk-path" in arguments:
                return subprocess.CompletedProcess(arguments, 0, stdout="/shape-only-sdk\n")
            elif "receive-address-qr.swift" in " ".join(arguments):
                destination = Path(arguments[-1])
                (destination / "receive-qr-decoded.json").write_text("public receive address")
            else:
                raise AssertionError(f"Unexpected fixture command: {arguments}")
            return subprocess.CompletedProcess(arguments, 0)

        def record_copy(source, destination, *args, **kwargs):
            copied_sources.append(Path(source))
            return original_copyfile(source, destination, *args, **kwargs)

        environment = {
            "TARGET_BUILD_DIR": str(root),
            "UNLOCALIZED_RESOURCES_FOLDER_PATH": "Runner.app",
            "DERIVED_FILE_DIR": str(generated),
            "VAULT_APP_TEST_CONDITIONS": "VAULT_APP_E2E",
            "CONFIGURATION": "Debug",
            "PLATFORM_NAME": "iphonesimulator",
            "PRODUCT_BUNDLE_IDENTIFIER": LANE["PACKAGE"],
        }
        if mode is not None:
            environment["VAULT_NATIVE_PRODUCER_CORPUS"] = mode
        if staged_root is not None:
            environment["VAULT_PROTOCOL_V1_STAGED_ROOT"] = str(staged_root)
        with patch.dict(os.environ, environment, clear=True), \
                patch("subprocess.run", side_effect=fake_command), \
                patch("sys.stdout", new_callable=io.StringIO), \
                patch("shutil.copyfile", side_effect=record_copy):
            runpy.run_path(str(ROOT / "scripts/prepare-ios-app-e2e.py"))
        return root / "Runner.app/vault-app-e2e", copied_sources, commands

    def test_frozen_source_part_mode_copies_manifest_committed_request_inputs(self):
        with tempfile.TemporaryDirectory(prefix="source-part-frozen-") as temporary:
            root = Path(temporary)
            staged = root / "staged"
            write_frozen_root(staged, {
                "runtime-inputs/request-qr/frames.json": b"frozen request frames",
                "runtime-inputs/request-qr/receive-qr-decoded.json": b"frozen receive addresses",
                "runtime-inputs/source-part-boundary/manifest.json": b"frozen source manifest",
                "runtime-inputs/source-part-boundary/at-source-limit/frames.json": b"frozen source frames",
            })
            packaged, _, commands = self.run_packaging(
                root / "build", staged_root=staged)
            self.assertEqual((packaged / "request-frames.json").read_bytes(),
                             b"frozen request frames")
            self.assertEqual((packaged / "receive-qr-decoded.json").read_bytes(),
                             b"frozen receive addresses")
            self.assertEqual((packaged / "source-parts/manifest.json").read_bytes(),
                             b"frozen source manifest")
            self.assertEqual((packaged / "source-parts/at-source-limit/frames.json").read_bytes(),
                             b"frozen source frames")
            self.assertEqual(commands, [])

    def test_frozen_signing_round_mode_copies_exact_committed_tree(self):
        with tempfile.TemporaryDirectory(prefix="signing-round-frozen-") as temporary:
            root = Path(temporary)
            staged = root / "staged"
            write_frozen_root(staged, {
                "runtime-inputs/request-qr/frames.json": b"frozen request frames",
                "runtime-inputs/request-qr/receive-qr-decoded.json": b"frozen receive addresses",
                "runtime-inputs/signing-round-v1/index.json": b"frozen signing index",
                "runtime-inputs/signing-round-v1/case/rounds/000-request.pb": b"request",
            })
            packaged, _, commands = self.run_packaging(
                root / "build", mode="signing-round-v1", staged_root=staged)
            self.assertEqual(
                (packaged / "signing-round-v1/index.json").read_bytes(),
                b"frozen signing index")
            self.assertEqual(
                (packaged / "signing-round-v1/case/rounds/000-request.pb").read_bytes(),
                b"request")
            self.assertEqual(commands, [[
                "cargo", "run", "--locked", "--offline", "-p", "vizor-vault-test-host", "--",
                "preseeded-e2e-wallet-fixture", str(packaged / "preseeded-wallet"),
            ]])

    def test_retired_sign_and_batch_types_are_rejected_before_packaging(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            staged = root / "staged"
            staged.mkdir()
            write_frozen_root(staged, {})
            path = staged / "protocol-v1-manifest.json"
            current = json.loads(path.read_text())
            for key, name in [("signRequest", "vv-sign-request"), ("batchResponse", "vv-batch-response")]:
                value = copy.deepcopy(current)
                value["kinds"][key] = name
                path.write_text(json.dumps(value))
                with self.subTest(key=key), self.assertRaisesRegex(RuntimeError, "manifest identity"):
                    self.run_packaging(root / "build", staged_root=staged)

    def test_frozen_request_input_digest_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="source-part-frozen-bad-") as temporary:
            root = Path(temporary)
            staged = root / "staged"
            write_frozen_root(staged, {
                "runtime-inputs/request-qr/frames.json": b"committed",
                "runtime-inputs/request-qr/receive-qr-decoded.json": b"addresses",
            })
            (staged / "runtime-inputs/request-qr/frames.json").write_bytes(b"changed")
            with self.assertRaisesRegex(RuntimeError, "file size changed"):
                self.run_packaging(root / "build", staged_root=staged)

    def test_source_part_mode_packages_public_inputs_without_hidden_reads(self):
        with tempfile.TemporaryDirectory(prefix="source-part-packaging-") as temporary:
            packaged, copied, _ = self.run_packaging(Path(temporary))
            self.assertTrue((packaged / "request-frames.json").is_file())
            self.assertTrue((packaged / "receive-qr-decoded.json").is_file())
            self.assertTrue((packaged / "review.json").is_file())
            self.assertTrue((packaged / "manifest.json").is_file())
            self.assertFalse((packaged / "shared-spend-v2-review.json").exists())
            self.assertFalse((packaged / "passphrase-hidden").exists())
            self.assertFalse(any(HIDDEN_ROOT in source.parents for source in copied))

    def test_source_part_mode_still_requires_selected_public_inputs(self):
        with tempfile.TemporaryDirectory(prefix="source-part-packaging-") as temporary, \
                self.assertRaisesRegex(FileNotFoundError, "frames.json"):
            self.run_packaging(Path(temporary), create_request_frames=False)

    def test_signing_round_mode_packages_selected_corpus_without_hidden_reads(self):
        with tempfile.TemporaryDirectory(prefix="signing-round-packaging-") as temporary:
            packaged, copied, commands = self.run_packaging(
                Path(temporary), mode="signing-round-v1")
            self.assertEqual(
                (packaged / "signing-round-v1/manifest.json").read_text(),
                "signing round fixture",
            )
            self.assertFalse((packaged / "passphrase-hidden").exists())
            self.assertFalse(any(HIDDEN_ROOT in source.parents for source in copied))
            self.assertEqual((packaged / "preseeded-wallet/manifest.json").read_text(),
                             "public wallet fixture")
            signing_commands = [
                command for command in commands
                if "package_signing_round_app_e2e" in command
            ]
            self.assertEqual(len(signing_commands), 1)
            self.assertIn("--offline", signing_commands[0])
            request_commands = [cmd for cmd in commands if "vault-request-qr-fixture" in cmd]
            self.assertEqual(len(request_commands), 1)
            self.assertIn("--offline", request_commands[0])
            self.assertEqual(signing_commands[0][-2], "--")

    def test_signing_round_mode_still_requires_generated_corpus(self):
        with tempfile.TemporaryDirectory(prefix="signing-round-packaging-") as temporary, \
                self.assertRaisesRegex(FileNotFoundError, "signing-round-v1"):
            self.run_packaging(
                Path(temporary), mode="signing-round-v1", create_signing_round=False)

    def test_default_packages_the_current_signing_round_corpus(self):
        with tempfile.TemporaryDirectory(prefix="default-packaging-") as temporary:
            packaged, copied, _ = self.run_packaging(Path(temporary), mode=None)
            self.assertTrue((packaged / "signing-round-v1/manifest.json").is_file())
            self.assertFalse((packaged / "passphrase-hidden").exists())
            self.assertFalse(any(HIDDEN_ROOT in source.parents for source in copied))

    def test_unknown_corpus_mode_fails_before_packaging(self):
        with tempfile.TemporaryDirectory(prefix="unknown-corpus-packaging-") as temporary:
            root = Path(temporary)
            with self.assertRaisesRegex(RuntimeError, "Unknown native-producer fixture corpus"):
                self.run_packaging(root, mode="unknown-corpus")
            self.assertFalse((root / "Runner.app").exists())

    def test_disabled_production_build_removes_fixture_output_without_commands(self):
        with tempfile.TemporaryDirectory(prefix="disabled-app-packaging-") as temporary:
            root = Path(temporary)
            output = root / "Runner.app/vault-app-e2e"
            output.mkdir(parents=True)
            (output / "stale").write_text("must not ship")
            environment = {
                "TARGET_BUILD_DIR": str(root),
                "UNLOCALIZED_RESOURCES_FOLDER_PATH": "Runner.app",
            }
            command = Mock(side_effect=AssertionError("disabled packaging must not run commands"))
            with patch.dict(os.environ, environment, clear=True), patch("subprocess.run", command):
                runpy.run_path(str(ROOT / "scripts/prepare-ios-app-e2e.py"))
            self.assertFalse(output.exists())
            command.assert_not_called()

    def test_build_command_selects_exact_source_part_corpus(self):
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "inherited-mainnet"}):
            command = LANE["build_command"](SIMULATOR, Path("fresh-build"))
        definitions = [part for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")]
        self.assertEqual(definitions, ["VAULT_E2E_FIXTURE_NETWORK=" + LANE["TESTNET_FIXTURE_NETWORK"]])
        self.assertEqual(
            [part for part in command if part.startswith("VAULT_NATIVE_PRODUCER_CORPUS=")],
            ["VAULT_NATIVE_PRODUCER_CORPUS=source-parts"],
        )
        self.assertEqual(len(LANE["verify_build_command"](command)), 64)

    def test_build_command_rejects_missing_wrong_or_duplicate_corpus_mode(self):
        command = LANE["build_command"](SIMULATOR, Path("fresh-build"))
        corpus = "VAULT_NATIVE_PRODUCER_CORPUS=source-parts"
        for invalid in (
                [part for part in command if part != corpus],
                ["VAULT_NATIVE_PRODUCER_CORPUS=native-roundtrip" if part == corpus else part
                 for part in command],
                command + [corpus]):
            with self.subTest(command=invalid), self.assertRaisesRegex(
                    RuntimeError, "exact fixture corpus"):
                LANE["verify_build_command"](invalid)


class CurrentSourcePartGeneratorTests(unittest.TestCase):
    def test_current_account_generator_preserves_exact_boundary_accounting(self):
        with tempfile.TemporaryDirectory(prefix="current-source-parts-unit-") as temporary:
            fixture = Path(temporary) / "fixture"
            subprocess.run(
                ["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
                 "source-part-boundary-fixtures", fixture],
                cwd=ROOT, check=True, capture_output=True, text=True, timeout=300,
            )
            expected, _ = LANE["validate_fixture_root"](ROOT / "fixtures/hash-domains-v1/source-part-boundary")
            manifest, _ = LANE["validate_fixture_root"](fixture)
            self.assertEqual(manifest, expected)
            inventory = sorted(str(path.relative_to(fixture)) for path in fixture.rglob("*") if path.is_file())
            self.assertEqual(inventory, sorted([
                "manifest.json", "request.pb", "expected-review-oracle.json",
                *(record["frames"] for record in expected["cases"]),
            ]))
            current_account = (ROOT / "fixtures/hash-domains-v1/native-vault/account-export.pb").read_bytes()
            self.assertEqual(hashlib.sha256(current_account).hexdigest(), expected["sourceAccountExportSha256"])
            request = (fixture / "request.pb").read_bytes()
            self.assertEqual(len(request), 65963)
            self.assertEqual(hashlib.sha256(request).hexdigest(), expected["requestSha256"])
            for record, count in zip(expected["cases"], (256, 257, 83)):
                raw = (fixture / record["frames"]).read_bytes()
                self.assertEqual(hashlib.sha256(raw).hexdigest(), record["framesSha256"])
                carrier = json.loads(raw)
                self.assertEqual(carrier["primarySourceParts"], count)
                self.assertEqual(carrier["fragmentDataBytes"], record["fragmentDataBytes"])
                self.assertEqual(carrier["kind"], 4)
                self.assertEqual(len(carrier["frames"]), count)
                for frame in carrier["frames"]:
                    self.assertEqual(frame[:4], [8, 1, 16, 4])
                    self.assertLessEqual(len(bytes(frame)), 1568)
            review_bytes = (fixture / "expected-review-oracle.json").read_bytes()
            self.assertEqual(hashlib.sha256(review_bytes).hexdigest(), expected["reviewOracleSha256"])
            review = json.loads(review_bytes)
            self.assertEqual(len(review["members"]), 39)
            self.assertEqual(sum(len(member["requiredSignatures"]) for member in review["members"]), 94)
            self.assertTrue(all(member["accountCommitment"] == expected["accountCommitment"] for member in review["members"]))


class IOSSourcePartVerifierTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.generated = tempfile.TemporaryDirectory(prefix="ios-source-parts-unit-")
        cls.fixture = Path(cls.generated.name) / "fixture"
        shutil.copytree(ROOT / "fixtures/hash-domains-v1/source-part-boundary", cls.fixture)
        cls.manifest, cls.review = LANE["validate_fixture_root"](cls.fixture)

    @classmethod
    def tearDownClass(cls):
        cls.generated.cleanup()

    def test_source_part_projection_uses_wire_id_only_at_root(self):
        self.assertEqual(self.review["network"], 2)
        self.assertEqual({item["network"] for item in self.review["members"]}, {"testnet"})
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        projection = source.split("private static func projectReview(", 1)[1].split(
            "private static func canonicalJSON", 1)[0]
        self.assertIn('precondition(review["network"] as? String == IOSVaultNetwork.testnet.label)', projection)
        self.assertIn('"network": IOSVaultNetwork.testnet.rawValue', projection)
        self.assertIn('"network": value["network"]!', projection)

    def test_current_fixture_and_complete_evidence_are_accepted(self):
        LANE["verify_evidence"](evidence(self.manifest, self.review), self.manifest, self.review)

    def test_terminal_before_hidden_and_root_acknowledgement_is_rejected(self):
        for index in (0, 2):
            with self.subTest(case=index):
                value = evidence(self.manifest, self.review)
                order = value["unifiedHandoffs"][index]["logicalLifecycleOrder"]
                order[order.index("captureClosedAppDrained"):] = [
                    "captureClosedAppDrained", "syntheticCameraClosed",
                    "nativeTerminalClosedObserved", "transferredRequestRenderedHiddenAcknowledged",
                    "captureRootReleaseCallback", "captureRootReleased", "homeOwnerZeroObserved",
                ]
                with self.assertRaisesRegex(RuntimeError, "root-release order changed"):
                    LANE["verify_evidence"](value, self.manifest, self.review)

    def test_home_before_terminal_completion_is_rejected(self):
        for index in (0, 2):
            with self.subTest(case=index):
                value = evidence(self.manifest, self.review)
                order = value["unifiedHandoffs"][index]["logicalLifecycleOrder"]
                order[order.index("captureClosedAppDrained"):] = [
                    "captureClosedAppDrained", "syntheticCameraClosed",
                    "transferredRequestRenderedHiddenAcknowledged", "captureRootReleaseCallback",
                    "captureRootReleased", "homeOwnerZeroObserved", "nativeTerminalClosedObserved",
                ]
                with self.assertRaisesRegex(RuntimeError, "root-release order changed"):
                    LANE["verify_evidence"](value, self.manifest, self.review)

    def test_adapter_records_source_part_native_completions_before_emit(self):
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        bridge = (ROOT / "app/ios/Runner/NativeBridge+ScanSession.swift").read_text()
        self.assertIn("intakeFault != nil || sourcePartBoundary != nil", source)
        self.assertIn("recordSourcePartSigningRoundReview(value)", bridge)
        self.assertIn("recordSourcePartSigningRoundTermination(value)", bridge)
        handler = bridge.split("func handleSigningRoundEvent", 1)[1].split(
            "private func completeUnifiedSelectedCleanup", 1,
        )[0]
        self.assertIn("IOSAppE2E.recordSharedSpendEvent(event)", handler)

    def test_reused_recovery_owner_is_rejected(self):
        value = evidence(self.manifest, self.review)
        value["captures"][1]["handle"] = value["captures"][0]["handle"]
        with self.assertRaisesRegex(RuntimeError, "reused a native owner"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_over_limit_carrier_must_reject_on_first_frame(self):
        value = evidence(self.manifest, self.review)
        value["intakes"][1]["neutralResponses"].append(value["intakes"][1]["neutralResponses"][0])
        with self.assertRaisesRegex(RuntimeError, "single neutral fragment"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_over_limit_owner_requires_typed_resource_error(self):
        value = evidence(self.manifest, self.review)
        value["owners"][1]["error"] = {"code": "native"}
        with self.assertRaisesRegex(RuntimeError, "unified rejection boundary"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def assert_mutation_rejected(self, mutate):
        value = evidence(self.manifest, self.review)
        mutate(value)
        with self.assertRaises(RuntimeError):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_unified_transfer_identity_and_owner_mutations_are_rejected(self):
        for field in ("selectedCaptureToken", "selectedCaptureViewId", "selectedCaptureGeneration",
                      "selectedEpoch", "selectedRoot", "selectedSession", "selectedPreview", "selectedHandle"):
            with self.subTest(field=field):
                self.assert_mutation_rejected(lambda value: value["unifiedHandoffs"][0].__setitem__(field, "replaced"))
        self.assert_mutation_rejected(lambda value: value["unifiedHandoffs"][1].__setitem__("selectedHandle", "6" * 64))
        self.assert_mutation_rejected(lambda value: value["owners"][1].__setitem__("handle", "6" * 64))

    def test_prefix_replay_wrong_fixture_and_missing_cleanup_are_rejected(self):
        self.assert_mutation_rejected(lambda value: value["captures"][0]["responses"].insert(
            0, progress(value["captures"][0]["handle"], 1, 256)))
        for field, invalid in (("firstFragmentReinjected", True), ("selectedTailFirstOrdinal", 1),
                               ("rootReleased", False), ("captureFactsClosed", False),
                               ("stopConfirmed", False)):
            with self.subTest(field=field):
                self.assert_mutation_rejected(lambda value: value["unifiedHandoffs"][0].__setitem__(field, invalid))
        self.assert_mutation_rejected(lambda value: value["fixture"].__setitem__("requestSha256", "0" * 64))
        self.assert_mutation_rejected(lambda value: value["homeExits"][1].__setitem__("storageOwnerPresent", True))

    def test_raw_adoption_and_unified_error_mutations_are_rejected(self):
        for field, invalid in (("status", 0), ("scanPresent", True), ("uniqueFragments", 1),
                               ("protectedReads", 9), ("authenticationEvents", 7)):
            with self.subTest(field=field):
                self.assert_mutation_rejected(lambda value: value["intakes"][1]["nativeAdoption"].__setitem__(field, invalid))
        self.assert_mutation_rejected(lambda value: value["intakes"][1]["errorEvent"]["result"].__setitem__("code", "native"))
        self.assert_mutation_rejected(lambda value: value["intakes"][0]["adoptionReply"]["progress"].__setitem__("uniqueFragments", 2))
        self.assert_mutation_rejected(lambda value: value["intakes"][1].__setitem__("selectedCaptureIndex", 1))
        self.assert_mutation_rejected(lambda value: value["intakes"][0]["nativeAdoption"].__setitem__("uniqueFragments", True))
        self.assert_mutation_rejected(lambda value: value["owners"][2].__setitem__("id", value["owners"][0]["id"]))

    def test_obsolete_metadata_reordering_and_zero_action_mutations_are_rejected(self):
        self.assert_mutation_rejected(lambda value: value["intakes"][0]["nativeAdoption"].__setitem__("remainingMs", 1))
        self.assert_mutation_rejected(lambda value: value["owners"][2]["scanReady"].__setitem__("lifetime", {"remainingMs": 0}))
        self.assert_mutation_rejected(lambda value: value["unifiedHandoffs"][0]["logicalLifecycleOrder"].reverse())
        self.assert_mutation_rejected(lambda value: value["unifiedHandoffs"][1].__setitem__("selectedTailCount", 1))
        self.assert_mutation_rejected(lambda value: value["homeExits"][1].__setitem__("additionalProtectedReads", 1))
        self.assert_mutation_rejected(lambda value: value["sharedSpendRenderEvents"].append({"rendered": True}))

    def test_test_only_native_observers_preserve_real_value_and_queue(self):
        bridge = (ROOT / "app/ios/Runner/NativeBridge+ScanSession.swift").read_text()
        block = bridge.split("adoptRoundNative:", 1)[1].split("prepareRoundHandle:", 1)[0]
        main = block.split("DispatchQueue.main.async {", 1)[1]
        guard = "#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)"
        self.assertIn(guard, main)
        self.assertLess(main.index("recordUnifiedNativeAdoptionForE2E(ticket: ticket, result: value)"),
                        main.index("completion(value)"))
        event = bridge.split('event: { [unowned self] value in', 1)[1].split('})', 1)[0]
        self.assertIn(guard, event)
        self.assertLess(event.index("recordUnifiedEventForE2E(value)"), event.index('sendScanEvent(.unifiedScanEvent, arguments: value)'))
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn("sourcePartBoundary.recordNativeAdoption(token: token, result: result)", source)
        self.assertIn('"status": Int(result.status)', source)
        self.assertIn("guard let sourcePartBoundary else { return }", source)
        self.assertIn("frames = IOSAppE2E.beginUnifiedSourcePartBoundary(admission: admission)", source)
        self.assertIn("self.capture = IOSAppE2E.bindSourcePartSelected(admission: self.admission)", source)
        self.assertNotIn("let sourcePartInput = admission.purpose", source)
        self.assertIn("recordSourcePartNeutralCompletion(response)", source)

    def test_source_part_ui_observes_home_capacity_and_three_clean_exits(self):
        source = (ROOT / "app/ios/RunnerAppUITests/AppFlowUITests.swift").read_text()
        case = source.split("func testIOSSourcePartBoundaryRecovery()", 1)[1].split(
            "func testIOSIntakeBudgetRecovery()", 1)[0]
        self.assertEqual(case.count('tap(identifier: "vault.action.scan_request")'), 3)
        self.assertEqual(case.count("observeUnifiedExit()"), 3)
        self.assertNotIn('authenticate("Allow"', case)
        self.assertEqual(case.count('XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)'), 3)
        self.assertIn('wait("Code: resource_limit")', case)
        self.assertNotIn('tap(identifier: "vault.action.close_request")', case)
        self.assertIn('XCTAssertFalse(element(identifier: "vault.action.close_request").exists)', case)
        self.assertNotIn('tap("Scan request")', case)
        self.assertNotIn('tap("Close request")', case)
        self.assertNotIn('app.alerts["Synthetic key access"]', case)

    def test_review_authentication_or_protected_access_is_forbidden_for_every_case(self):
        for index in range(3):
            with self.subTest(case=index):
                self.assert_mutation_rejected(lambda value: value["intakes"][index].__setitem__(
                    "protectedReadsAtHome", value["baseline"]["protectedReads"] + 1))
                self.assert_mutation_rejected(lambda value: value["intakes"][index].__setitem__(
                    "authenticationEventsAtHome", value["baseline"]["authenticationEvents"] + 1))
                self.assert_mutation_rejected(lambda value: value["homeExits"][index].__setitem__(
                    "additionalProtectedReads", 1))
        self.assert_mutation_rejected(lambda value: value["authenticationEvents"].append(
            {"sequence": 4, "event": "presented"}))

    def test_nonzero_setup_baseline_is_valid_but_review_deltas_are_zero(self):
        value = evidence(self.manifest, self.review)
        self.assertGreater(value["baseline"]["protectedReads"], 0)
        self.assertGreater(value["baseline"]["authenticationEvents"], 0)
        LANE["verify_evidence"](value, self.manifest, self.review)
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn("var expectedExitReads: Int { 0 }", source)
        self.assertIn('IOSAppE2E.authenticationEvents.count == intakes[index]["authenticationEventsAtStart"] as? Int', source)

    def test_native_approval_finish_and_generated_response_counters_must_stay_zero(self):
        for key in ("approveCalls", "finishCalls", "generatedResponses"):
            with self.subTest(counter=key):
                def prior_action(value):
                    value["baseline"][key] = 1
                    value["totals"][key] = 1
                self.assert_mutation_rejected(prior_action)
                def new_action(value):
                    value["deltas"][key] = 1
                    value["totals"][key] = 1
                self.assert_mutation_rejected(new_action)
                for index in range(3):
                    self.assert_mutation_rejected(lambda value: value["intakes"][index]["nativeActionsAtHome"].__setitem__(key, 1))
                    self.assert_mutation_rejected(lambda value: value["intakes"][index]["nativeActionsAtStart"].__setitem__(key, 1))
                    self.assert_mutation_rejected(lambda value: value["intakes"][index]["nativeActionsAtHome"].__setitem__(key, False))

    def test_actual_native_wrappers_record_attempts_and_returns_without_main_sync(self):
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        for method, call in (("approveRound", "vault_round_approve"),
                             ("finishRound", "vault_custody_round_finish")):
            body = source.split("  func " + method + "(", 1)[1].split("  func ", 1)[0]
            self.assertLess(body.index("recordSourcePartNativeAction"), body.index(call + "("))
            if method == "finishRound":
                self.assertLess(body.index(call + "("), body.index("recordSourcePartRoundResponse(result)"))
        context = source.split("private final class SourcePartBoundaryContext", 1)[1].split(
            "fileprivate struct IntakeBudgetViewInput", 1)[0]
        self.assertIn("private let nativeActionLock = NSLock()", context)
        self.assertNotIn("DispatchQueue.main.sync", context)
        self.assertIn('"nativeActionsAtStart": nativeActionSnapshot()', context)
        self.assertIn('intakes[index]["nativeActionsAtHome"] = actions', context)
        self.assertIn("present: display || acknowledgement", source)

    def test_actual_closed_terminal_reply_and_root_ack_are_required(self):
        for status in ("absent", "cancelled", "revoked"):
            with self.subTest(status=status):
                self.assert_mutation_rejected(lambda value: value["owners"][0]["terminalReply"].__setitem__("status", status))
        self.assert_mutation_rejected(lambda value: value["owners"][2]["terminalReply"].__setitem__("id", "f" * 64))
        self.assert_mutation_rejected(lambda value: value["owners"][0]["terminalReply"].__setitem__("retained", False))
        self.assert_mutation_rejected(lambda value: value["owners"][0].__setitem__("terminalReply", None))
        for index in range(3):
            self.assert_mutation_rejected(lambda value: value["intakes"][index]["rootReleaseReply"].__setitem__("status", "absent"))
            self.assert_mutation_rejected(lambda value: value["intakes"][index]["rootReleaseReply"].__setitem__("handle", "f" * 64))
            self.assert_mutation_rejected(lambda value: value["unifiedHandoffs"][index].__setitem__("rootReleaseCallbackObserved", False))
        self.assert_mutation_rejected(lambda value: value["intakes"][1]["rootReleaseReply"].__setitem__("generation", 999))

    def test_missing_root_ack_is_rejected_for_accepted_and_over_limit_cases(self):
        for index in range(3):
            with self.subTest(case=index):
                self.assert_mutation_rejected(lambda value: value["intakes"][index].pop("rootReleaseReply"))
                self.assert_mutation_rejected(lambda value: value["intakes"][index].__setitem__("rootReleaseReply", None))

    def test_wrong_id_root_ack_is_rejected_for_accepted_and_over_limit_cases(self):
        for index in range(3):
            with self.subTest(case=index):
                self.assert_mutation_rejected(lambda value: value["intakes"][index]["rootReleaseReply"].__setitem__("id", "f" * 64))

    def test_over_limit_root_observer_is_inside_native_success_before_flutter_reply(self):
        bridge = (ROOT / "app/ios/Runner/NativeBridge+ScanSession.swift").read_text()
        block = bridge.split('case "acknowledgeUnifiedScanCancelledHidden":', 1)[1].split('    case "', 1)[0]
        native = block.index("unifiedScans.acknowledgeCancelledHidden(request)")
        succeeded = block.index("case .success(let value):")
        observed = block.index("recordSourcePartRootAcknowledgement(value)")
        replied = block.index("result(value)")
        failed = block.index("case .failure(let failure):")
        self.assertLess(native, succeeded)
        self.assertLess(succeeded, observed)
        self.assertLess(observed, replied)
        self.assertLess(replied, failed)
        self.assertIn("#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)", block[succeeded:observed])

    def test_each_channel_rejects_obsolete_display_policy_fields(self):
        paths = [
            lambda v: (v["intakes"][0]["candidateEvent"]["result"], "lifetime"),
            lambda v: (v["intakes"][0]["adoptionReply"]["session"], "lifetime"),
            lambda v: (v["captures"][0]["responses"][0], "lifetime"),
            lambda v: (v["captures"][1]["responses"][-2], "lifetime"),
            lambda v: (v["owners"][0]["firstProgress"], "lifetime"),
            lambda v: (v["owners"][2]["lastProgress"], "lifetime"),
            lambda v: (v["owners"][0]["scanReady"], "lifetime"),
            lambda v: (v["owners"][2]["review"], "lifetime"),
        ]
        invalid = [{"kind": "timed", "remainingMs": 100_000},
                   {"kind": "untimed", "remainingMs": 0}, {}, {"kind": "unknown"},
                   {"kind": 2}, {"kind": True}, {"kind": None}, "untimed"]
        for position, locate in enumerate(paths):
            for lifetime in invalid:
                with self.subTest(position=position, lifetime=lifetime):
                    self.assert_mutation_rejected(lambda value: locate(value)[0].__setitem__(locate(value)[1], copy.deepcopy(lifetime)))
        self.assert_mutation_rejected(lambda value: value["intakes"][0]["nativeAdoption"].__setitem__("lifetimeKind", 1))
        self.assert_mutation_rejected(lambda value: value["intakes"][2]["nativeAdoption"].__setitem__("remainingMs", 1))
        self.assert_mutation_rejected(lambda value: value["intakes"][1]["nativeAdoption"].__setitem__("lifetimeKind", 2))

    def test_terminal_observer_runs_after_real_cleanup_before_reply_and_flushes_actual_root_ack(self):
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        bridge = (ROOT / "app/ios/Runner/NativeBridge+ScanSession.swift").read_text()
        block = bridge.split('case "terminateSigningOperation":', 1)[1].split('result(FlutterMethodNotImplemented)', 1)[0]
        block = block.split("signingRounds.terminate(id: id)", 1)[1]
        self.assertLess(block.index("completeUnifiedSelectedCleanup"), block.index("if closed {"))
        self.assertLess(block.index("if closed {"), block.index("recordSourcePartSigningRoundTermination(value)"))
        self.assertLess(block.index("recordSourcePartSigningRoundTermination(value)"), block.index("result(value)"))
        self.assertIn("#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)", block)
        hook = source.split("static func recordSourcePartSigningRoundTermination", 1)[1].split("static func", 1)[0]
        self.assertIn("guard let sourcePartBoundary else { return }", hook)
        self.assertIn("sourcePartBoundary.recordTermination(response)", hook)
        host = (ROOT / "app/ios/Runner/NativeBridge.swift").read_text()
        purpose = (ROOT / "app/ios/Runner/NativeBridge+Purpose.swift").read_text()
        self.assertNotIn("recordSourcePartSigningRoundCancellation", source + bridge + host + purpose)
        self.assertIn("sourcePartBoundary.recordTermination(response)", source)
        hook = source.split("static func recordSourcePartRootAcknowledgement", 1)[1].split("static func", 1)[0]
        self.assertLess(hook.index("recordRootAcknowledgement(response)"), hook.index("sourcePartRootAcknowledged()"))
        self.assertLess(hook.index("sourcePartRootAcknowledged()"), hook.index("writeEvidence()"))
        release = bridge.split('case "acknowledgeScanPresentation":', 1)[1].split('case "cancelUnifiedScan":', 1)[0]
        receipt = release.index("unifiedScans.acknowledgePresentation(command, onReleased:")
        reconcile = release.index("self?.notifyPrivacyCoverMayBeRemovedIfSafe()", receipt)
        self.assertLess(reconcile, release.index("recordSourcePartRootAcknowledgement(value)"))

    def test_ui_and_controller_share_frozen_resource_limit_copy(self):
        message = "This request exceeds the supported limits. Return to Vizor Wallet to prepare a new request."
        controller = (ROOT / "app/lib/features/signing/state/shared_request_controller.dart").read_text()
        catalog = (ROOT / "app/lib/core/copy/controller_copy.dart").read_text()
        self.assertRegex(
            controller,
            r"static const resourceLimitMessage\s*=\s*ControllerMessage\(\s*"
            r"ControllerMessageCode\.requestResourceLimit\s*,?\s*\)",
        )
        self.assertRegex(
            catalog,
            r"String controllerMessageText\(\s*ControllerMessage message,?\s*\)"
            r"\s*=>\s*switch\s*\(message\.code\)",
        )
        key = re.search(
            r"ControllerMessageCode\.requestResourceLimit\s*=>\s*l10n\.(\w+)\s*,", catalog,
        )
        self.assertIsNotNone(key)
        english = json.loads((ROOT / "app/lib/l10n/app_en.arb").read_text())
        self.assertEqual(english[key[1]], message)
        ui_message = "Return to Vizor Wallet to prepare a new request."
        self.assertTrue(message.endswith(ui_message))
        self.assertIn(
            f'wait("{ui_message}")',
            (ROOT / "app/ios/RunnerAppUITests/AppFlowUITests.swift").read_text(),
        )

    def test_review_must_match_generated_expected_review(self):
        value = evidence(self.manifest, self.review)
        value["owners"][2]["review"]["reviewBinding"] = "0" * 64
        with self.assertRaisesRegex(RuntimeError, "verified review"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_protected_read_must_follow_each_camera_stop(self):
        value = evidence(self.manifest, self.review)
        value["cameraStopProtectedReads"][0]["protectedReads"] += 1
        with self.assertRaisesRegex(RuntimeError, "after each camera-stop"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_manifest_tamper_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="source-parts-tamper-") as temporary:
            copied = Path(temporary) / "fixture"
            shutil.copytree(self.fixture, copied)
            manifest = json.loads((copied / "manifest.json").read_text())
            manifest["sourcePartLimit"] = 129
            (copied / "manifest.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(RuntimeError, "manifest digest"):
                LANE["validate_fixture_root"](copied)

    def test_app_identity_requires_injected_generated_fixture(self):
        with tempfile.TemporaryDirectory(prefix="source-parts-bundle-") as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
            with self.assertRaises(FileNotFoundError):
                LANE["app_identity"](bundle)
            shutil.copytree(self.fixture, bundle / "vault-app-e2e/source-parts")
            identity = LANE["app_identity"](bundle)
            self.assertIn("vault-app-e2e/source-parts/manifest.json", identity)

    def test_owned_resource_claim_accepts_explicit_booted_simulator(self):
        with tempfile.TemporaryDirectory(prefix="source-part-resources-") as temporary:
            resources = Path(temporary) / "resources.json"
            write_resource_manifest(resources)
            query = Mock(return_value=simulator_inventory())
            with patch.dict(LANE["parse_destination"].__globals__, {"checked": query}):
                simulator, resource_sha = LANE["parse_destination"](
                    DESTINATION, resources, RESOURCE_OWNER)
            self.assertEqual(simulator, SIMULATOR)
            self.assertEqual(resource_sha, LANE["RESOURCE_CLAIMS"]["digest"](resources))
            query.assert_called_once()

    def test_wrong_owner_or_manifest_udid_is_rejected_before_simctl(self):
        with tempfile.TemporaryDirectory(prefix="source-part-resources-") as temporary:
            resources = Path(temporary) / "resources.json"
            query = Mock(side_effect=AssertionError("simctl must not run"))
            for owner, simulator in (
                    ("wrong-owner", SIMULATOR),
                    (RESOURCE_OWNER, "11111111-2222-3333-4444-555555555555")):
                write_resource_manifest(resources, owner=owner, simulator=simulator)
                with self.subTest(owner=owner, simulator=simulator), patch.dict(
                        LANE["parse_destination"].__globals__, {"checked": query}), \
                        self.assertRaisesRegex(RuntimeError, "explicitly owned Simulator"):
                    LANE["parse_destination"](DESTINATION, resources, RESOURCE_OWNER)
            query.assert_not_called()

    def test_actual_udid_or_boot_state_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="source-part-resources-") as temporary:
            resources = Path(temporary) / "resources.json"
            write_resource_manifest(resources)
            for inventory in (
                    simulator_inventory(simulator="11111111-2222-3333-4444-555555555555"),
                    simulator_inventory(state="Shutdown")):
                query = Mock(return_value=inventory)
                with self.subTest(inventory=inventory), patch.dict(
                        LANE["parse_destination"].__globals__, {"checked": query}), \
                        self.assertRaisesRegex(RuntimeError, "boot state does not match"):
                    LANE["parse_destination"](DESTINATION, resources, RESOURCE_OWNER)
                query.assert_called_once()

    def test_resource_manifest_change_after_start_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="source-part-resources-") as temporary:
            resources = Path(temporary) / "resources.json"
            write_resource_manifest(resources)
            before = LANE["RESOURCE_CLAIMS"]["digest"](resources)
            LANE["verify_resource_manifest_unchanged"](resources, before)
            write_resource_manifest(resources, name="Changed Simulator")
            with self.assertRaisesRegex(RuntimeError, "manifest changed"):
                LANE["verify_resource_manifest_unchanged"](resources, before)

    def test_existing_output_is_rejected_before_generator_runs(self):
        artifacts = ROOT / "artifacts"
        remove_artifacts = not artifacts.exists()
        artifacts.mkdir(exist_ok=True)
        try:
            with tempfile.TemporaryDirectory(prefix="existing-source-part-output-", dir=artifacts) as temporary:
                output = Path(temporary)
                sentinel = output / "sentinel.txt"
                sentinel.write_text("keep")
                process = Mock(side_effect=AssertionError("subprocess must not run"))
                resource_query = Mock(side_effect=AssertionError("resource query must not run"))
                argv = [
                    "verify-ios-source-parts.py", "--simulator", SIMULATOR,
                    "--resource-manifest", "missing-resources.json",
                    "--resource-owner", RESOURCE_OWNER, "--output", str(output),
                ]
                with patch.object(LANE["sys"], "argv", argv), \
                        patch.object(LANE["subprocess"], "run", process), \
                        patch.dict(LANE["main"].__globals__, {"parse_destination": resource_query}):
                    with self.assertRaisesRegex(RuntimeError, "must be fresh"):
                        LANE["main"]()
                process.assert_not_called()
                resource_query.assert_not_called()
                self.assertEqual(sentinel.read_text(), "keep")
        finally:
            if remove_artifacts:
                artifacts.rmdir()


class IOSScreenshotShieldE2EGuardTests(unittest.TestCase):
    """The shield may be absent only where Release/Profile cannot compile."""

    GUARD = "#if !(DEBUG && VAULT_APP_E2E && targetEnvironment(simulator))"

    def test_scene_attaches_the_shield_outside_only_the_simulator_e2e_condition(self):
        lines = (ROOT / "app/ios/Runner/SceneDelegate.swift").read_text().splitlines()
        calls = [index for index, line in enumerate(lines)
                 if re.search(r"\bscreenshotShield\.(setEnabled|reassert)\(", line)]
        self.assertEqual([lines[index].strip() for index in calls],
                         ["screenshotShield.setEnabled(true)", "screenshotShield.reassert()"])
        for index in calls:
            self.assertEqual(lines[index - 1].strip(), self.GUARD)
            self.assertEqual(lines[index + 1].strip(), "#endif")
        self.assertNotIn("#else", "\n".join(lines[calls[0] - 1:calls[0] + 2]))

    def test_no_runner_source_disables_the_shield_another_way(self):
        shield = (ROOT / "app/ios/Runner/IOSScreenshotShield.swift").read_text()
        self.assertIn("static let isNativeBlankingEnabled = true", shield)
        runner = sorted((ROOT / "app/ios/Runner").glob("*.swift"))
        # An empty or moved source set must fail rather than pass every negative check.
        self.assertIn(ROOT / "app/ios/Runner/IOSScreenshotShield.swift", runner)
        for path in runner:
            source = path.read_text()
            with self.subTest(path=path.name):
                self.assertNotRegex(source, r"screenshotShield\.setEnabled\(\s*false")
                self.assertNotRegex(source, r"blankingEnabled:\s*false")
                self.assertNotRegex(source, r"isNativeBlankingEnabled\s*=\s*false")

    def test_only_debug_configurations_can_define_debug_or_e2e(self):
        project = (ROOT / "app/ios/Runner.xcodeproj/project.pbxproj").read_text()
        configurations = re.findall(
            r"isa = XCBuildConfiguration;\s*buildSettings = \{(.*?)\n\t\t\t\};\s*name = (\w+);",
            project, re.S)
        self.assertTrue(configurations)
        self.assertEqual({name for _, name in configurations}, {"Debug", "Profile", "Release"})
        # VAULT_APP_TEST_CONDITIONS is injected only by the E2E xcodebuild command.
        self.assertNotRegex(project, r"\bVAULT_APP_TEST_CONDITIONS\s*=")
        self.assertNotRegex(project, r"\bVAULT_APP_E2E\b(?!\s*=\s*AppE2E/)")
        for settings, name in configurations:
            conditions = re.findall(r"SWIFT_ACTIVE_COMPILATION_CONDITIONS = ([^;]*);", settings)
            with self.subTest(configuration=name):
                if name == "Debug":
                    continue
                self.assertEqual(conditions, [])
                self.assertNotIn("VAULT_APP_TEST_CONDITIONS", settings.replace(
                    "$(VAULT_E2E_ENTITLEMENTS_$(VAULT_APP_TEST_CONDITIONS))", ""))
        scheme = (ROOT / "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme").read_text()
        self.assertIn("<ProfileAction buildConfiguration='Profile'", scheme)
        self.assertIn("<ArchiveAction buildConfiguration='Release'", scheme)


if __name__ == "__main__":
    unittest.main()
