#!/usr/bin/env python3
"""Focused regressions for the excluded iOS byte-boundary verifier."""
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
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-byte-boundaries.py"))


def response_progress(handle, unique, expected):
    return {"ok": True, "handle": handle, "status": "incomplete",
            "uniqueFragments": unique, "expectedFragments": expected}


def event_progress(unique, expected):
    return {"uniqueFragments": unique, "expectedFragments": expected}


def review_owner(case, phase, handle, identifier, spec, review):
    count = spec["sourceParts"]
    binding = {field: "c" * 64 for field in LANE["REVIEW_BINDING_FIELDS"]}
    binding["handle"] = handle
    return {
        "case": case, "phase": phase, "category": "review", "handle": handle, "id": identifier,
        "eventCount": count + 2,
        "phaseCounts": {"scanProgress": count - 1, "scanReady": 1, "review": 1, "revoked": 1},
        "firstProgress": event_progress(1, count), "lastProgress": event_progress(count - 1, count),
        "scanReady": {"handle": handle},
        "review": {"review": copy.deepcopy(review), "binding": binding},
        "error": None, "revoked": {"cause": "capture"}, "nativeCompletions": count, "cameraEmissions": count,
        "firstResponse": response_progress(handle, 1, count),
        "lastResponse": {"ok": True, "handle": handle, "status": "sharedSpendAccepted"},
        "terminalResponse": None, "terminal": True,
    }


def failure_owner(case, handle, identifier):
    count = case["deliveredAttempts"]
    code = "native" if case["category"] == "invalid_input" else "resource_limit"
    return {
        "case": case["id"], "phase": "boundary", "category": case["category"],
        "handle": handle, "id": identifier, "eventCount": count,
        "phaseCounts": {"scanProgress": count - 1, "error": 1} if count > 1 else {"error": 1},
        "firstProgress": event_progress(1, count) if count > 1 else None, "lastProgress": event_progress(count - 1, count) if count > 1 else None,
        "scanReady": None, "review": None, "error": {"code": code}, "revoked": None,
        "nativeCompletions": count, "cameraEmissions": count - 1,
        "firstResponse": response_progress(handle, 1, count) if count > 1 else {"ok": False, "error": "camera_native"},
        "lastResponse": {"ok": False, "error": "camera_native"},
        "terminalResponse": {"ok": False, "error": "camera_native"}, "terminal": True,
    }


def evidence(manifest, boundary_review, recovery_review):
    handles = [str(value) * 64 for value in range(1, 8)]
    owners = [review_owner(LANE["CASES"][0]["id"], "boundary", handles[0], "a" * 64,
                           LANE["CASES"][0], boundary_review)]
    for index, case in enumerate(LANE["CASES"][1:], 1):
        owners += [failure_owner(case, handles[index * 2 - 1], "b" * 64),
                   review_owner(case["id"], "recovery", handles[index * 2], "c" * 64,
                                LANE["RECOVERY"], recovery_review)]
    baseline = {"protectedReads": 7, "authenticationEvents": 3, "cameraStops": 2,
                "renderEvents": 1, "runtimeEvents": 0}
    # The app reports the sum of the owners' event counts; never hardcode it here.
    deltas = {"protectedReads": 4, "authenticationEvents": 8, "cameraStops": 4,
              "renderEvents": 0, "runtimeEvents": sum(owner["eventCount"] for owner in owners)}
    totals = {key: baseline[key] + deltas[key] for key in baseline}
    totals["nativeCreations"] = 1
    review_handles = [handles[index] for index in (0, 2, 4, 6)]
    auth = []
    for sequence in range(4, 8):
        auth += [{"sequence": sequence, "event": "presented"},
                 {"sequence": sequence, "event": "resolved", "source": "allow"}]
    return {
        "schema": "vault.ios-byte-boundaries.v1", "captureBoundary": "bounded-native-completion-aggregates",
        "fixture": manifest, "boundaryReviewSha256": LANE["BOUNDARY_REVIEW_SHA256"],
        "recoveryReviewSha256": LANE["RECOVERY_REVIEW_SHA256"],
        "baseline": baseline, "totals": totals, "deltas": deltas, "owners": owners,
        "cameraStopProtectedReads": [
            {"handle": handle, "protectedReads": baseline["protectedReads"] + offset}
            for offset, handle in enumerate(review_handles)],
        "sharedSpendCameraStops": [
            {"handle": handle, "wasRunning": True, "confirmed": True} for handle in review_handles],
        "sharedSpendRenderEvents": [], "authenticationEvents": auth, "cameraAuthorization": 3,
    }


class IOSByteBoundaryVerifierTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.generated = tempfile.TemporaryDirectory(prefix="ios-byte-boundaries-unit-")
        cls.fixture = Path(cls.generated.name) / "fixture"
        subprocess.run(["cargo", "run", "--locked", "--offline", "-p", "vault-test-host", "--",
                        "byte-boundary-fixtures", cls.fixture], cwd=ROOT, check=True,
                       capture_output=True, text=True, timeout=300)
        cls.manifest, cls.boundary_review, cls.recovery_review = LANE["validate_fixture_root"](cls.fixture)

    @classmethod
    def tearDownClass(cls):
        cls.generated.cleanup()

    def test_generated_fixture_and_complete_bounded_evidence_are_accepted(self):
        LANE["verify_evidence"](evidence(self.manifest, self.boundary_review, self.recovery_review),
                                self.manifest, self.boundary_review, self.recovery_review)

    def test_current_generator_keeps_exact_identity_and_boundary_accounting(self):
        raw = (self.fixture / "manifest.json").read_bytes()
        self.assertEqual(hashlib.sha256(raw).hexdigest(),
                         "a05d19f47f7943595f78d7b67d049da852f3bca26b6ab466d52a2177885de324")
        manifest = json.loads(raw)
        self.assertEqual(manifest["recovery"]["sourceParts"], 105)
        self.assertEqual([case["expectedTerminal"] for case in manifest["cases"]],
                         ["preflightComplete", "resource_limit", "invalid_input", "resource_limit"])
        self.assertEqual(manifest["limits"], {"cumulativeBridgeBytes": 1572864,
            "envelopeBytes": 131072, "fragmentDataBytes": 1024,
            "fragmentTextBytes": 4096, "pcztBytes": 65536, "sourceParts": 256})
        self.assertEqual([record["pcztBytes"] for record in manifest["cases"]],
                         [65536, 65537, None, None])
        for record in [*manifest["cases"], manifest["recovery"]]:
            payload = (self.fixture / record["payload"]).read_bytes()
            frames = (self.fixture / record["frames"]).read_bytes()
            self.assertEqual((len(payload), hashlib.sha256(payload).hexdigest()),
                             (record["payloadBytes"], record["payloadSha256"]))
            self.assertEqual(hashlib.sha256(frames).hexdigest(), record["framesSha256"])
            if record["expectedReview"] is not None:
                review = (self.fixture / record["expectedReview"]).read_bytes()
                self.assertEqual(hashlib.sha256(review).hexdigest(), record["expectedReviewSha256"])

    def test_fee_warning_requires_boolean_even_when_expected_facts_agree(self):
        for bad in (None, 0, 1, "false"):
            changed = copy.deepcopy(self.boundary_review)
            changed["fee_above_standard"] = bad
            value = evidence(self.manifest, changed, self.recovery_review)
            with self.subTest(value=bad), self.assertRaisesRegex(RuntimeError, "Exact review evidence changed"):
                LANE["verify_evidence"](value, self.manifest, changed, self.recovery_review)
        changed = copy.deepcopy(self.boundary_review)
        del changed["fee_above_standard"]
        with self.assertRaisesRegex(RuntimeError, "Exact review evidence changed"):
            LANE["verify_evidence"](evidence(self.manifest, changed, self.recovery_review),
                self.manifest, changed, self.recovery_review)

    def test_runtime_event_aggregate_is_the_owner_sum_the_app_reports(self):
        value = evidence(self.manifest, self.boundary_review, self.recovery_review)
        owner_sum = sum(owner["eventCount"] for owner in value["owners"])
        self.assertEqual(LANE["expected_runtime_events"](), owner_sum)
        self.assertEqual(value["deltas"]["runtimeEvents"], owner_sum)
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn('owners.reduce(0) { $0 + $1.eventCount })', source)

    def test_runtime_event_aggregate_drift_is_rejected(self):
        for delta in (-1, 1, 592 - 710):
            value = evidence(self.manifest, self.boundary_review, self.recovery_review)
            value["deltas"]["runtimeEvents"] += delta
            value["totals"]["runtimeEvents"] += delta
            with self.subTest(delta=delta), self.assertRaisesRegex(RuntimeError, "Unexpected byte-boundary custody or event counts"):
                LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_revoked_causes_are_the_ones_the_app_emits_and_flutter_parses(self):
        causes = LANE["COMMON"]["ios_revocation_causes"]()
        self.assertEqual(causes, {"capture", "other"})
        dart = (ROOT / "app/lib/features/signing/native/signing_round_client.dart").read_text()
        enum = re.search(r"enum SharedSpendRevocationCause \{([^}]*)\}", dart).group(1)
        self.assertEqual(causes, set(re.findall(r"[a-z]\w*", enum)))
        for cause in causes:
            self.assertIn(f"'{cause}' => SharedSpendRevocationCause.", dart)

    def test_every_emitted_revocation_cause_is_accepted(self):
        for cause in sorted(LANE["COMMON"]["ios_revocation_causes"]()):
            value = evidence(self.manifest, self.boundary_review, self.recovery_review)
            for owner in [o for o in value["owners"] if o["category"] == "review"]:
                owner["revoked"] = {"cause": cause}
            with self.subTest(cause=cause):
                LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_revoked_shape_drift_is_rejected(self):
        # iOS always sends exactly one known cause; Android's empty map is not an iOS shape.
        for bad in ({}, None, "capture", {"cause": "unknown"}, {"cause": None},
                    {"cause": 1}, {"cause": "capture", "extra": True}, {"reason": "capture"}):
            for index in range(4):
                value = evidence(self.manifest, self.boundary_review, self.recovery_review)
                [o for o in value["owners"] if o["category"] == "review"][index]["revoked"] = bad
                with self.subTest(revoked=bad, owner=index), self.assertRaises(RuntimeError):
                    LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_exact_pczt_limit_must_reach_the_boundary_review(self):
        value = evidence(self.manifest, self.boundary_review, self.recovery_review)
        value["owners"][0]["review"]["review"] = copy.deepcopy(self.recovery_review)
        with self.assertRaisesRegex(RuntimeError, "Exact review evidence changed"):
            LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_envelope_at_limit_remains_semantic_invalid_input(self):
        value = evidence(self.manifest, self.boundary_review, self.recovery_review)
        value["owners"][3]["error"] = {"code": "resource_limit"}
        with self.assertRaisesRegex(RuntimeError, "Rejected byte boundary changed"):
            LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_rejected_terminal_callback_must_not_emit_after_invalidation(self):
        value = evidence(self.manifest, self.boundary_review, self.recovery_review)
        value["owners"][1]["cameraEmissions"] += 1
        with self.assertRaisesRegex(RuntimeError, "Rejected byte boundary changed"):
            LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_every_rejection_requires_a_distinct_recovery_owner(self):
        value = evidence(self.manifest, self.boundary_review, self.recovery_review)
        reused = value["owners"][2]["handle"]
        owner = value["owners"][6]
        owner["handle"] = reused
        owner["scanReady"]["handle"] = reused
        owner["review"]["binding"]["handle"] = reused
        owner["lastResponse"]["handle"] = reused
        value["cameraStopProtectedReads"][3]["handle"] = reused
        value["sharedSpendCameraStops"][3]["handle"] = reused
        with self.assertRaisesRegex(RuntimeError, "reused a native owner"):
            LANE["verify_evidence"](value, self.manifest, self.boundary_review, self.recovery_review)

    def test_adapter_keeps_byte_evidence_outside_global_response_arrays(self):
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn("if let byteBoundary { return byteBoundary.begin(handle: handle) }", source)
        bounded = source[source.index("private final class ByteBoundaryContext"):source.index("static let keychain")]
        self.assertNotIn('"responses": responses', bounded)

    def test_fixture_manifest_tamper_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="byte-boundaries-tamper-") as temporary:
            copied = Path(temporary) / "fixture"
            shutil.copytree(self.fixture, copied)
            manifest = json.loads((copied / "manifest.json").read_text())
            manifest["limits"]["pcztBytes"] = 65_535
            (copied / "manifest.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(RuntimeError, "manifest digest"):
                LANE["validate_fixture_root"](copied)

    def test_app_identity_requires_injected_generated_fixture(self):
        with tempfile.TemporaryDirectory(prefix="byte-boundary-bundle-") as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
            with self.assertRaises(FileNotFoundError):
                LANE["app_identity"](bundle)
            shutil.copytree(self.fixture, bundle / "vault-app-e2e/byte-boundaries")
            identity = LANE["app_identity"](bundle)
            self.assertIn("vault-app-e2e/byte-boundaries/manifest.json", identity)

    def test_build_command_ignores_inherited_mainnet(self):
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = LANE["build_command"](LANE["OWNED_SIMULATOR"], Path("fresh-build"))
        self.assertEqual([part for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")],
                         ["VAULT_E2E_FIXTURE_NETWORK=" + LANE["TESTNET_FIXTURE_NETWORK"]])
        self.assertEqual(len(LANE["verify_build_command"](command)), 64)

    def test_result_requires_the_byte_boundary_selector(self):
        counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
        device = {"deviceId": LANE["OWNED_SIMULATOR"], "platform": "iOS Simulator"}
        summary = {"result": "Passed", "totalTestCount": 1,
                   "devicesAndConfigurations": [{**counts, "device": device}], **counts}
        tests = {"devices": [device], "testNodes": [{"nodeType": "Test Case",
                 "nodeIdentifier": LANE["TEST"], "result": "Passed", "children": []}]}
        LANE["verify_test_result"](summary, tests, LANE["OWNED_SIMULATOR"])
        tests["testNodes"][0]["nodeIdentifier"] = "AppFlowUITests/testIOSIntakeBudgetRecovery()"
        with self.assertRaisesRegex(RuntimeError, "selector"):
            LANE["verify_test_result"](summary, tests, LANE["OWNED_SIMULATOR"])

    def test_existing_output_is_rejected_before_generator_runs(self):
        artifacts = ROOT / "artifacts"
        with tempfile.TemporaryDirectory(prefix="existing-byte-boundary-output-", dir=artifacts) as temporary:
            output = Path(temporary)
            sentinel = output / "sentinel.txt"
            sentinel.write_text("keep")
            process = Mock(side_effect=AssertionError("subprocess must not run"))
            argv = ["verify-ios-byte-boundaries.py", "--simulator", LANE["OWNED_SIMULATOR"],
                    "--output", str(output)]
            with patch.object(LANE["sys"], "argv", argv), patch.object(LANE["subprocess"], "run", process):
                with self.assertRaisesRegex(RuntimeError, "must be fresh"):
                    LANE["main"]()
            process.assert_not_called()
            self.assertEqual(sentinel.read_text(), "keep")


if __name__ == "__main__":
    unittest.main()
