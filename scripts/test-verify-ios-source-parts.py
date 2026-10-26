#!/usr/bin/env python3
"""Focused regressions for the iOS source-part boundary verifier."""
import copy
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


def progress(handle, unique, expected):
    return {
        "ok": True, "handle": handle, "status": "incomplete",
        "uniqueFragments": unique, "expectedFragments": expected, "remainingMs": 100_000,
    }


def owner(case, handle, identifier, expected, review):
    first = {"uniqueFragments": 1, "expectedFragments": expected, "remainingMs": 100_000}
    last = {"uniqueFragments": expected - 1, "expectedFragments": expected, "remainingMs": 90_000}
    binding = {field: "c" * 64 for field in LANE["BINDING_FIELDS"]}
    binding["handle"] = handle
    return {
        "case": case, "handle": handle, "id": identifier, "eventCount": expected + 2,
        "phaseCounts": {"scanProgress": expected - 1, "scanReady": 1, "review": 1, "revoked": 1},
        "firstProgress": first, "lastProgress": last,
        "scanReady": {"handle": handle, "remainingMs": 80_000},
        "review": {"review": copy.deepcopy(review), "binding": binding, "remainingMs": 70_000},
        "error": None, "revoked": {}, "terminal": True,
    }


def evidence(manifest, review):
    handles = ["1" * 64, "2" * 64, "3" * 64]
    captures = []
    for index, expected in ((0, 128), (2, 104)):
        responses = [progress(handles[index], unique, expected) for unique in range(1, expected)]
        responses.append({"ok": True, "handle": handles[index], "status": "sharedSpendAccepted"})
        captures.append((index, {"handle": handles[index], "responses": responses}))
    captures = [captures[0][1], {"handle": handles[1], "responses": [{"ok": False, "error": "camera_native"}]}, captures[1][1]]
    baseline = {
        "protectedReads": 7, "authenticationEvents": 3, "cameraStops": 2,
        "renderEvents": 1, "runtimeEvents": 0,
    }
    deltas = {
        "protectedReads": 2, "authenticationEvents": 4, "cameraStops": 2,
        "renderEvents": 0, "runtimeEvents": 237,
    }
    totals = {key: baseline[key] + deltas[key] for key in baseline}
    totals["nativeCreations"] = 1
    over = {
        "case": "over-source-limit", "handle": handles[1], "id": "b" * 64,
        "eventCount": 1, "phaseCounts": {"error": 1},
        "firstProgress": None, "lastProgress": None, "scanReady": None, "review": None,
        "error": {"code": "resource_limit"}, "revoked": None, "terminal": True,
    }
    return {
        "schema": "seal.ios-source-part-boundary.v1",
        "captureBoundary": "native-camera-completion", "fixture": manifest,
        "expectedReviewSha256": LANE["EXPECTED_REVIEW_SHA256"],
        "baseline": baseline, "totals": totals, "deltas": deltas, "captures": captures,
        "owners": [
            owner("at-source-limit", handles[0], "a" * 64, 128, review),
            over,
            owner("recovery-request", handles[2], "d" * 64, 104, review),
        ],
        "cameraStopProtectedReads": [
            {"handle": handles[0], "protectedReads": 7},
            {"handle": handles[2], "protectedReads": 8},
        ],
        "sharedSpendCameraStops": [
            {"handle": handles[0], "wasRunning": True, "confirmed": True},
            {"handle": handles[2], "wasRunning": True, "confirmed": True},
        ],
        "sharedSpendRenderEvents": [],
        "authenticationEvents": [
            {"sequence": 4, "event": "presented"},
            {"sequence": 4, "event": "resolved", "source": "allow"},
            {"sequence": 5, "event": "presented"},
            {"sequence": 5, "event": "resolved", "source": "allow"},
        ],
        "cameraAuthorization": 3,
    }


class IOSSourcePartVerifierTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.generated = tempfile.TemporaryDirectory(prefix="ios-source-parts-unit-")
        cls.fixture = Path(cls.generated.name) / "fixture"
        subprocess.run(
            ["cargo", "run", "--locked", "-p", "vault-test-host", "--",
             "source-part-boundary-fixtures", cls.fixture],
            cwd=ROOT, check=True, capture_output=True, text=True, timeout=300,
        )
        cls.manifest, cls.review = LANE["validate_fixture_root"](cls.fixture)

    @classmethod
    def tearDownClass(cls):
        cls.generated.cleanup()

    def test_generated_fixture_and_complete_evidence_are_accepted(self):
        LANE["verify_evidence"](evidence(self.manifest, self.review), self.manifest, self.review)

    def test_adapter_records_source_part_native_completions_before_emit(self):
        source = (ROOT / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.assertIn("intakeFault != nil || sourcePartBoundary != nil", source)

    def test_reused_recovery_owner_is_rejected(self):
        value = evidence(self.manifest, self.review)
        value["captures"][2]["handle"] = value["captures"][0]["handle"]
        with self.assertRaisesRegex(RuntimeError, "reused a native owner"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_over_limit_carrier_must_reject_on_first_frame(self):
        value = evidence(self.manifest, self.review)
        value["captures"][1]["responses"].insert(0, progress(value["captures"][1]["handle"], 1, 129))
        with self.assertRaisesRegex(RuntimeError, "reject on its first frame"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_over_limit_owner_requires_typed_resource_error(self):
        value = evidence(self.manifest, self.review)
        value["owners"][1]["error"] = {"code": "native"}
        with self.assertRaisesRegex(RuntimeError, "transport rejection boundary"):
            LANE["verify_evidence"](value, self.manifest, self.review)

    def test_ui_and_controller_share_frozen_resource_limit_copy(self):
        message = "This request exceeds the supported limits. Return to your wallet app to prepare a new request."
        controller = (ROOT / "app/lib/ui/shared_request_controller.dart").read_text()
        catalog = (ROOT / "app/lib/ui/copy/controller_copy.dart").read_text()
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
        self.assertRegex(
            catalog,
            r"ControllerMessageCode\.requestResourceLimit\s*=>\s*'"
            + re.escape(message) + r"'",
        )
        ui_message = "Return to your wallet app to prepare a new request."
        self.assertTrue(message.endswith(ui_message))
        self.assertIn(
            f'wait("{ui_message}")',
            (ROOT / "app/ios/RunnerAppUITests/AppFlowUITests.swift").read_text(),
        )

    def test_review_must_match_generated_expected_review(self):
        value = evidence(self.manifest, self.review)
        value["owners"][2]["review"]["review"]["fee_zat"] += 1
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

    def test_build_command_ignores_inherited_mainnet(self):
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = LANE["build_command"](LANE["OWNED_SIMULATOR"], Path("fresh-build"))
        definitions = [part for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")]
        self.assertEqual(definitions, ["VAULT_E2E_FIXTURE_NETWORK=" + LANE["TESTNET_FIXTURE_NETWORK"]])
        self.assertEqual(len(LANE["verify_build_command"](command)), 64)

    def test_app_identity_requires_injected_generated_fixture(self):
        with tempfile.TemporaryDirectory(prefix="source-parts-bundle-") as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
            with self.assertRaises(FileNotFoundError):
                LANE["app_identity"](bundle)
            shutil.copytree(self.fixture, bundle / "seal-app-e2e/source-parts")
            identity = LANE["app_identity"](bundle)
            self.assertIn("seal-app-e2e/source-parts/manifest.json", identity)

    def test_existing_output_is_rejected_before_generator_runs(self):
        artifacts = ROOT / "artifacts"
        with tempfile.TemporaryDirectory(prefix="existing-source-part-output-", dir=artifacts) as temporary:
            output = Path(temporary)
            sentinel = output / "sentinel.txt"
            sentinel.write_text("keep")
            process = Mock(side_effect=AssertionError("subprocess must not run"))
            argv = ["verify-ios-source-parts.py", "--simulator", LANE["OWNED_SIMULATOR"], "--output", str(output)]
            with patch.object(LANE["sys"], "argv", argv), patch.object(LANE["subprocess"], "run", process):
                with self.assertRaisesRegex(RuntimeError, "must be fresh"):
                    LANE["main"]()
            process.assert_not_called()
            self.assertEqual(sentinel.read_text(), "keep")


if __name__ == "__main__":
    unittest.main()
