#!/usr/bin/env python3
"""Focused regressions for the excluded iOS intake-budget verifier."""
import copy
import hashlib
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
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-intake-budgets.py"))


def response_progress(handle, unique, expected):
    return {"ok": True, "handle": handle, "status": "incomplete",
            "uniqueFragments": unique, "expectedFragments": expected}


def event_progress(unique, expected):
    return {"uniqueFragments": unique, "expectedFragments": expected}


def review_owner(case, handle, identifier, review):
    binding = {field: "c" * 64 for field in LANE["REVIEW_BINDING_FIELDS"]}
    binding["handle"] = handle
    return {
        "case": case, "phase": "recovery", "handle": handle, "id": identifier,
        "eventCount": 107, "phaseCounts": {"scanProgress": 104, "scanReady": 1, "review": 1, "revoked": 1},
        "firstProgress": event_progress(1, 105), "lastProgress": event_progress(104, 105),
        "scanReady": {"handle": handle},
        "review": {"review": copy.deepcopy(review), "binding": binding},
        "error": None, "revoked": {"cause": "capture"}, "nativeCompletions": 105, "cameraEmissions": 105,
        "firstResponse": response_progress(handle, 1, 105),
        "lastResponse": {"ok": True, "handle": handle, "status": "sharedSpendAccepted"},
        "terminalResponse": None, "terminal": True,
    }


def failure_owner(case, handle, identifier):
    name, _, accepted, delivered, _, _, unique, source_parts, *_ = case
    camera_error = "camera_resource_limit" if accepted == 0 else "camera_native"
    first = ({"ok": False, "error": camera_error} if accepted == 0
             else response_progress(handle, 1, source_parts))
    return {
        "case": name, "phase": "failure", "handle": handle, "id": identifier,
        "eventCount": accepted + 1 if accepted else 1,
        "phaseCounts": ({"error": 1} if accepted == 0 else {"scanProgress": accepted, "error": 1}),
        "firstProgress": None if accepted == 0 else event_progress(1, source_parts),
        "lastProgress": None if accepted == 0 else event_progress(unique, source_parts),
        "scanReady": None, "review": None, "error": {"code": "native" if name == "conflicting-shard" else "resource_limit"}, "revoked": None,
        "nativeCompletions": 0 if accepted == 0 else delivered,
        "cameraEmissions": delivered if accepted == 0 else accepted,
        "firstResponse": first, "lastResponse": {"ok": False, "error": camera_error},
        "terminalResponse": {"ok": False, "error": camera_error}, "terminal": True,
    }


def evidence(manifest, review):
    handles = [f"{value:x}" * 64 for value in range(1, 9)]
    handles = [value[:64] for value in handles]
    owners = []
    for index, case in enumerate(LANE["CASES"]):
        owners += [failure_owner(case, handles[index * 2], "a" * 64),
                   review_owner(case[0], handles[index * 2 + 1], "b" * 64, review)]
    baseline = {"protectedReads": 7, "authenticationEvents": 3, "cameraStops": 2,
                "renderEvents": 1, "runtimeEvents": 0}
    # The app reports the sum of the owners' event counts; never hardcode it here.
    deltas = {"protectedReads": 4, "authenticationEvents": 8, "cameraStops": 4,
              "renderEvents": 0, "runtimeEvents": sum(owner["eventCount"] for owner in owners)}
    totals = {key: baseline[key] + deltas[key] for key in baseline}
    totals["nativeCreations"] = 1
    recovery_handles = handles[1::2]
    auth = []
    for sequence in range(4, 8):
        auth += [{"sequence": sequence, "event": "presented"},
                 {"sequence": sequence, "event": "resolved", "source": "allow"}]
    return {
        "schema": "vault.ios-intake-budgets.v1", "captureBoundary": "bounded-native-completion-aggregates",
        "fixture": manifest, "expectedReviewSha256": LANE["EXPECTED_REVIEW_SHA256"],
        "baseline": baseline, "totals": totals, "deltas": deltas, "owners": owners,
        "cameraStopProtectedReads": [
            {"handle": handle, "protectedReads": baseline["protectedReads"] + offset}
            for offset, handle in enumerate(recovery_handles)],
        "sharedSpendCameraStops": [
            {"handle": handle, "wasRunning": True, "confirmed": True} for handle in recovery_handles],
        "sharedSpendRenderEvents": [], "authenticationEvents": auth, "cameraAuthorization": 3,
    }


class IOSIntakeBudgetVerifierTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.generated = tempfile.TemporaryDirectory(prefix="ios-intake-budgets-unit-")
        cls.fixture = Path(cls.generated.name) / "fixture"
        subprocess.run(["cargo", "run", "--locked", "--offline", "-p", "vault-test-host", "--",
                        "intake-budget-fixtures", cls.fixture], cwd=ROOT, check=True,
                       capture_output=True, text=True, timeout=300)
        cls.manifest, cls.review = LANE["validate_fixture_root"](cls.fixture)

    @classmethod
    def tearDownClass(cls):
        cls.generated.cleanup()

    def test_generated_fixture_and_complete_bounded_evidence_are_accepted(self):
        LANE["verify_evidence"](evidence(self.manifest, self.review), self.manifest, self.review)

    def test_current_generator_keeps_exact_identity_and_budget_accounting(self):
        raw = (self.fixture / "manifest.json").read_bytes()
        self.assertEqual(hashlib.sha256(raw).hexdigest(),
                         "cd7a77de45874811930ca722b4e0850fcc44ace3560a96ab3a4088624f5f46d3")
        manifest = json.loads(raw)
        self.assertEqual(manifest["recovery"]["sourceParts"], 105)
        self.assertEqual([case["expectedError"] for case in manifest["failureCases"]],
                         ["IngestAttemptLimit", "CumulativeByteLimit", "MixedSession",
                          "UrFragmentTooLarge(4097)"])
        self.assertEqual(manifest["limits"], {"cumulativeBridgeBytes": 1572864,
            "decodedAsciiBytes": 4096, "ingestAttempts": 1024, "uniqueFragments": 512})
        request = (self.fixture / "request.cbor").read_bytes()
        self.assertEqual((len(request), hashlib.sha256(request).hexdigest()),
                         (manifest["requestBytes"], manifest["requestSha256"]))
        review = (self.fixture / "expected-review.json").read_bytes()
        self.assertEqual(hashlib.sha256(review).hexdigest(), manifest["expectedReviewSha256"])
        for record in [*manifest["failureCases"], manifest["recovery"]]:
            frames = (self.fixture / record["frames"]).read_bytes()
            self.assertEqual(hashlib.sha256(frames).hexdigest(), record["framesSha256"])

    def test_adapter_uses_bounded_aggregates_outside_global_capture_arrays(self):
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn("if let intakeBudget { return intakeBudget.begin(handle: handle) }", source)
        self.assertIn("var firstResponse: [String: Any]?", source)
        self.assertIn("var lastResponse: [String: Any]?", source)
        self.assertIn("var terminalResponse: [String: Any]?", source)
        self.assertNotIn('"responses": responses', source[source.index("private final class IntakeBudgetContext"):source.index("static let keychain")])

    def test_runtime_event_aggregate_is_the_owner_sum_the_app_reports(self):
        value = evidence(self.manifest, self.review)
        owner_sum = sum(owner["eventCount"] for owner in value["owners"])
        self.assertEqual(LANE["expected_runtime_events"](), owner_sum)
        self.assertEqual(value["deltas"]["runtimeEvents"], owner_sum)
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn('owners.reduce(0) { $0 + $1.eventCount })', source)

    def test_runtime_event_aggregate_drift_is_rejected(self):
        for delta in (-1, 1, 1452 - 2737):
            value = evidence(self.manifest, self.review)
            value["deltas"]["runtimeEvents"] += delta
            value["totals"]["runtimeEvents"] += delta
            with self.subTest(delta=delta), self.assertRaisesRegex(RuntimeError, "Unexpected intake-budget custody or terminal counts"):
                LANE["verify_evidence"](value, self.manifest, self.review)

    def test_revoked_causes_are_the_ones_the_app_emits_and_flutter_parses(self):
        causes = LANE["ios_revocation_causes"]()
        self.assertEqual(causes, {"capture", "other"})
        dart = (ROOT / "app/lib/features/signing/native/signing_round_client.dart").read_text()
        enum = re.search(r"enum SharedSpendRevocationCause \{([^}]*)\}", dart).group(1)
        self.assertEqual(causes, set(re.findall(r"[a-z]\w*", enum)))
        for cause in causes:
            self.assertIn(f"'{cause}' => SharedSpendRevocationCause.", dart)

    def test_every_emitted_revocation_cause_is_accepted(self):
        for cause in sorted(LANE["ios_revocation_causes"]()):
            value = evidence(self.manifest, self.review)
            for owner in value["owners"][1::2]:
                owner["revoked"] = {"cause": cause}
            with self.subTest(cause=cause):
                LANE["verify_evidence"](value, self.manifest, self.review)

    def test_revoked_shape_drift_is_rejected(self):
        # iOS always sends exactly one known cause; Android's empty map is not an iOS shape.
        for bad in ({}, None, "capture", {"cause": "unknown"}, {"cause": None},
                    {"cause": 1}, {"cause": "capture", "extra": True}, {"reason": "capture"}):
            for index in range(4):
                value = evidence(self.manifest, self.review)
                value["owners"][1::2][index]["revoked"] = bad
                with self.subTest(revoked=bad, owner=index), self.assertRaises(RuntimeError):
                    LANE["verify_evidence"](value, self.manifest, self.review)

    def test_native_resource_terminal_must_not_emit_after_owner_invalidation(self):
        value = evidence(self.manifest, self.review)
        value["owners"][0]["cameraEmissions"] += 1
        with self.assertRaisesRegex(RuntimeError, "Failure boundary changed"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_decoded_ascii_must_stop_before_native_intake(self):
        value = evidence(self.manifest, self.review)
        value["owners"][6]["nativeCompletions"] = 1
        with self.assertRaisesRegex(RuntimeError, "Failure boundary changed"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_each_failure_requires_a_distinct_recovery_owner(self):
        value = evidence(self.manifest, self.review)
        reused = value["owners"][1]["handle"]
        value["owners"][7]["handle"] = reused
        value["owners"][7]["lastResponse"]["handle"] = reused
        value["owners"][7]["scanReady"]["handle"] = reused
        value["owners"][7]["review"]["binding"]["handle"] = reused
        value["cameraStopProtectedReads"][3]["handle"] = reused
        value["sharedSpendCameraStops"][3]["handle"] = reused
        with self.assertRaisesRegex(RuntimeError, "reused a native owner"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_conflict_requires_two_distinct_accepted_shards(self):
        value = evidence(self.manifest, self.review)
        value["owners"][4]["lastProgress"]["uniqueFragments"] = 255
        with self.assertRaisesRegex(RuntimeError, "Failure progress aggregate changed"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_fixture_manifest_tamper_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="intake-budgets-tamper-") as temporary:
            copied = Path(temporary) / "fixture"
            shutil.copytree(self.fixture, copied)
            manifest = json.loads((copied / "manifest.json").read_text())
            manifest["limits"]["uniqueFragments"] = 255
            (copied / "manifest.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(RuntimeError, "manifest digest"):
                LANE["validate_fixture_root"](copied)

    def test_app_identity_requires_injected_generated_fixture(self):
        with tempfile.TemporaryDirectory(prefix="intake-budget-bundle-") as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
            with self.assertRaises(FileNotFoundError):
                LANE["app_identity"](bundle)
            shutil.copytree(self.fixture, bundle / "vault-app-e2e/intake-budgets")
            identity = LANE["app_identity"](bundle)
            self.assertIn("vault-app-e2e/intake-budgets/manifest.json", identity)

    def test_build_command_ignores_inherited_mainnet(self):
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = LANE["build_command"](LANE["OWNED_SIMULATOR"], Path("fresh-build"))
        self.assertEqual([part for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")],
                         ["VAULT_E2E_FIXTURE_NETWORK=" + LANE["TESTNET_FIXTURE_NETWORK"]])
        self.assertEqual(len(LANE["verify_build_command"](command)), 64)

    def test_result_requires_the_intake_budget_selector(self):
        counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
        device = {"deviceId": LANE["OWNED_SIMULATOR"], "platform": "iOS Simulator"}
        summary = {"result": "Passed", "totalTestCount": 1,
                   "devicesAndConfigurations": [{**counts, "device": device}], **counts}
        tests = {"devices": [device], "testNodes": [{"nodeType": "Test Case",
                 "nodeIdentifier": LANE["TEST"], "result": "Passed", "children": []}]}
        LANE["verify_test_result"](summary, tests, LANE["OWNED_SIMULATOR"])
        tests["testNodes"][0]["nodeIdentifier"] = "AppFlowUITests/testIOSSourcePartBoundaryRecovery()"
        with self.assertRaisesRegex(RuntimeError, "selector"):
            LANE["verify_test_result"](summary, tests, LANE["OWNED_SIMULATOR"])

    def test_existing_output_is_rejected_before_generator_runs(self):
        artifacts = ROOT / "artifacts"
        with tempfile.TemporaryDirectory(prefix="existing-intake-budget-output-", dir=artifacts) as temporary:
            output = Path(temporary)
            sentinel = output / "sentinel.txt"
            sentinel.write_text("keep")
            process = Mock(side_effect=AssertionError("subprocess must not run"))
            argv = ["verify-ios-intake-budgets.py", "--simulator", LANE["OWNED_SIMULATOR"],
                    "--output", str(output)]
            with patch.object(LANE["sys"], "argv", argv), patch.object(LANE["subprocess"], "run", process):
                with self.assertRaisesRegex(RuntimeError, "must be fresh"):
                    LANE["main"]()
            process.assert_not_called()
            self.assertEqual(sentinel.read_text(), "keep")


if __name__ == "__main__":
    unittest.main()
