#!/usr/bin/env python3
"""Focused failure regressions for the iOS intake-fault packager and verifier."""
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-intake-fault-e2e.py"))


def progress(handle, unique):
    return {
        "ok": True, "handle": handle, "status": "incomplete",
        "uniqueFragments": unique, "expectedFragments": 5, "remainingMs": 100_000,
    }


def progress_event(identifier, unique):
    return {
        "id": identifier, "phase": "scanProgress",
        "result": {"uniqueFragments": unique, "expectedFragments": 5, "remainingMs": 100_000},
    }


def evidence(case, index):
    primary_handle, replacement_handle = "1" * 64, "2" * 64
    primary_id, replacement_id = "a" * 64, "b" * 64
    progress_count = 0 if case == "malformed" else 4
    primary_responses = [progress(primary_handle, value) for value in range(1, progress_count + 1)]
    if case in {"wrong-account", "valid-review-cancel"}:
        primary_responses.append({"ok": True, "handle": primary_handle, "status": "sharedSpendAccepted"})
    else:
        primary_responses.append({"ok": False, "error": "camera_native"})
    events = [progress_event(primary_id, value) for value in range(1, progress_count + 1)]
    if case in {"wrong-account", "valid-review-cancel"}:
        events.append({"id": primary_id, "phase": "scanReady", "result": {
            "handle": primary_handle, "remainingMs": 90_000,
        }})
    if case == "valid-review-cancel":
        binding = {field: "c" * 64 for field in LANE["REVIEW_BINDING_FIELDS"]}
        binding["handle"] = primary_handle
        events += [
            {"id": primary_id, "phase": "review", "result": {
                "review": {}, "binding": binding, "remainingMs": 80_000,
            }},
            {"id": primary_id, "phase": "revoked", "result": {}},
        ]
    else:
        events.append({"id": primary_id, "phase": "error", "result": {"code": "native"}})
    events += [
        progress_event(replacement_id, 1),
        {"id": replacement_id, "phase": "revoked", "result": {}},
    ]
    protected = 1 if case in {"wrong-account", "valid-review-cancel"} else 0
    authentication = 2 if protected else 0
    camera_stops = 1 if protected else 0
    baseline = {
        "protectedReads": 7, "corruptFixtureReads": 0, "authenticationEvents": 3,
        "sharedSpendEvents": 4, "cameraStops": 2, "renderEvents": 1,
    }
    deltas = {
        "protectedReads": protected, "corruptFixtureReads": 0, "authenticationEvents": authentication,
        "sharedSpendEvents": len(events), "cameraStops": camera_stops, "renderEvents": 0,
    }
    totals = {key: baseline[key] + deltas[key] for key in baseline}
    totals["nativeCreations"] = 1
    auth = [] if not authentication else [
        {"sequence": 4, "event": "presented"},
        {"sequence": 4, "event": "resolved", "source": "allow"},
    ]
    replacement_response = progress(replacement_handle, 1)
    return {
        "schema": "vault.ios-intake-fault.v1", "captureBoundary": "native-camera-completion",
        "case": case, "fixture": index,
        "baseline": baseline, "totals": totals, "deltas": deltas,
        "captures": [
            {"handle": primary_handle, "responses": primary_responses},
            {"handle": replacement_handle, "responses": [replacement_response]},
        ],
        "sharedSpendEvents": events,
        "sharedSpendCameraStops": [] if not camera_stops else [{
            "handle": primary_handle, "wasRunning": True, "confirmed": True,
        }],
        "sharedSpendRenderEvents": [], "authenticationEvents": auth,
        "staleAdmission": {
            "retiredHandle": primary_handle, "replacementHandle": replacement_handle,
            "response": {"ok": False, "error": "camera_inactive"},
        },
        "replacementProbe": {
            "handle": replacement_handle,
            "frameSha256": index["validProbe"]["frameSha256"],
            "response": replacement_response,
        },
        "cameraAuthorization": 3,
    }


class IntakeFaultVerifierTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        default = ROOT / "artifacts/companion-return-faults-af2a2bd/frozen-v2"
        cls.fixture_root = Path(os.environ.get("VAULT_IOS_INTAKE_FAULT_TEST_FIXTURE_ROOT", default))
        if cls.fixture_root.is_dir():
            cls.index, _ = LANE["validate_fixture_root"](cls.fixture_root)
        else:
            cls.index = None

    def require_fixture(self):
        if self.index is None:
            self.skipTest("frozen-v2 input is not available")

    def test_all_four_case_reducers_accept_baseline_relative_evidence(self):
        self.require_fixture()
        for case in LANE["CASE_ORDER"]:
            with self.subTest(case=case):
                LANE["verify_case_evidence"](evidence(case, self.index), case, self.index)

    def test_extra_protected_read_is_rejected(self):
        self.require_fixture()
        value = evidence("wrong-account", self.index)
        value["deltas"]["protectedReads"] += 1
        value["totals"]["protectedReads"] += 1
        with self.assertRaisesRegex(RuntimeError, "custody or presentation counts"):
            LANE["verify_case_evidence"](value, "wrong-account", self.index)

    def test_stale_admission_must_fail_before_replacement_progress(self):
        self.require_fixture()
        value = evidence("malformed", self.index)
        value["staleAdmission"]["response"]["error"] = "camera_native"
        with self.assertRaisesRegex(RuntimeError, "Retired camera admission"):
            LANE["verify_case_evidence"](value, "malformed", self.index)

    def test_camera_authorization_is_required(self):
        self.require_fixture()
        value = evidence("wrong-network", self.index)
        value["cameraAuthorization"] = 0
        with self.assertRaisesRegex(RuntimeError, "authorized camera"):
            LANE["verify_case_evidence"](value, "wrong-network", self.index)

    def test_replacement_progress_must_remain_bounded(self):
        self.require_fixture()
        value = evidence("malformed", self.index)
        replacement_id = value["sharedSpendEvents"][-2]["id"]
        value["sharedSpendEvents"][-2] = {
            "id": replacement_id, "phase": "scanProgress",
            "result": {"uniqueFragments": 1, "expectedFragments": 5, "remainingMs": 0},
        }
        with self.assertRaisesRegex(RuntimeError, "Replacement event"):
            LANE["verify_case_evidence"](value, "malformed", self.index)

    def test_build_command_ignores_inherited_mainnet(self):
        self.require_fixture()
        with patch.dict(os.environ, {"VAULT_E2E_FIXTURE_NETWORK": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0"}):
            command = LANE["build_command"](
                LANE["OWNED_SIMULATOR"], Path("fresh-build"), self.fixture_root)
        definitions = [part for part in command if part.startswith("VAULT_E2E_FIXTURE_NETWORK=")]
        self.assertEqual(definitions, ["VAULT_E2E_FIXTURE_NETWORK=" + LANE["TESTNET_FIXTURE_NETWORK"]])
        self.assertEqual(len(LANE["verify_build_command"](command)), 64)

    def test_packager_rejects_tampered_manifest(self):
        self.require_fixture()
        temporary = Path(tempfile.mkdtemp(prefix="intake-fault-tamper-"))
        try:
            copied = temporary / "frozen-v2"
            shutil.copytree(self.fixture_root, copied)
            manifest = json.loads((copied / "manifest.json").read_text())
            manifest["synthetic"] = False
            (copied / "manifest.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(RuntimeError, "manifest digest"):
                LANE["validate_fixture_root"](copied)
        finally:
            shutil.rmtree(temporary)

    def test_packager_rejects_symlink_root(self):
        temporary = Path(tempfile.mkdtemp(prefix="intake-fault-link-"))
        try:
            real = temporary / "real"
            real.mkdir()
            link = temporary / "link"
            link.symlink_to(real, target_is_directory=True)
            with self.assertRaisesRegex(RuntimeError, "real directory"):
                LANE["validate_fixture_root"](link)
        finally:
            shutil.rmtree(temporary)

    def test_packager_copies_only_exact_selected_frames(self):
        self.require_fixture()
        with tempfile.TemporaryDirectory(prefix="intake-fault-package-") as temporary:
            destination = Path(temporary) / "packaged"
            index, index_bytes = LANE["package_intake_fault_fixtures"](
                self.fixture_root, destination)
            self.assertEqual(json.loads((destination / "index.json").read_bytes()), index)
            self.assertEqual((destination / "index.json").read_bytes(), index_bytes)
            self.assertEqual(
                sorted(str(path.relative_to(destination)) for path in destination.rglob("*") if path.is_file()),
                [
                    "index.json", "malformed-envelope/frames.json", "valid-current-request/frames.json",
                    "wrong-account-request/frames.json", "wrong-network-request/frames.json",
                ],
            )

    def test_existing_output_is_untouched_before_any_subprocess(self):
        artifacts = ROOT / "artifacts"
        with tempfile.TemporaryDirectory(prefix="existing-intake-output-", dir=artifacts) as temporary:
            output = Path(temporary)
            sentinel = output / "sentinel.txt"
            sentinel.write_bytes(b"keep-existing-output")
            command = [
                "verify-ios-intake-fault-e2e.py",
                "--simulator", LANE["OWNED_SIMULATOR"],
                "--fixture-root", str(self.fixture_root),
                "--output", str(output),
            ]
            process = Mock(side_effect=AssertionError("subprocess must not run"))
            with patch.object(sys, "argv", command), patch.object(LANE["subprocess"], "run", process):
                with self.assertRaisesRegex(RuntimeError, "must be fresh"):
                    LANE["main"]()
            process.assert_not_called()
            self.assertEqual(sentinel.read_bytes(), b"keep-existing-output")

    def test_failed_case_preserves_owned_identity_and_native_evidence(self):
        with tempfile.TemporaryDirectory(prefix="intake-fault-failure-") as temporary:
            root = Path(temporary)
            case_dir = root / "wrong-network"
            case_dir.mkdir()
            (case_dir / "test.log").write_text("failed test output\n")
            app = root / "Runner.app"
            app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
            data = root / "data"
            evidence = data / "Documents/vault-ios-intake-fault-evidence.json"
            evidence.parent.mkdir(parents=True)
            evidence.write_bytes(b'{"schema":"partial-native-evidence"}\n')
            installed_hashes = {"Info.plist": "a" * 64}

            def fake_run(command, **_):
                if command[-1] == "app":
                    return str(app)
                if command[-1] == "data":
                    return str(data)
                raise AssertionError(command)

            globals_map = LANE["preserve_case_failure"].__globals__
            with patch.dict(globals_map, {
                "ROOT": root,
                "run": fake_run,
                "app_identity": lambda _: installed_hashes,
            }):
                failure = LANE["preserve_case_failure"](
                    case_dir, "wrong-network", LANE["OWNED_SIMULATOR"], installed_hashes,
                    "test-without-building", 65,
                    "xcodebuild exited with 65")
            receipt = json.loads(failure.read_text())
            self.assertEqual(receipt["stage"], "test-without-building")
            self.assertEqual(receipt["exitCode"], 65)
            self.assertEqual(receipt["installedAppHashes"], installed_hashes)
            self.assertTrue(receipt["installedAppMatchesBuild"])
            self.assertEqual(receipt["captureErrors"], [])
            copied = case_dir / "native-evidence.failed.json"
            self.assertEqual(copied.read_bytes(), evidence.read_bytes())
            self.assertEqual(receipt["nativeEvidenceSha256"], LANE["sha256"](evidence.read_bytes()))

    def test_debug_bundle_identity_hashes_empty_runtime_files_but_fixtures_stay_nonempty(self):
        with tempfile.TemporaryDirectory(prefix="intake-debug-bundle-") as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": LANE["PACKAGE"]}))
            assets = bundle / "vault-app-e2e/intake-faults"
            assets.mkdir(parents=True)
            (assets / "index.json").write_bytes(b"{}")
            for spec in LANE["CASE_SPECS"].values():
                directory = assets / spec["directory"].removeprefix("signer/")
                directory.mkdir(exist_ok=True)
                (directory / "frames.json").write_bytes(b"[]")
            empty = bundle / "Frameworks/App.framework/flutter_assets/vm_snapshot_data"
            empty.parent.mkdir(parents=True)
            empty.write_bytes(b"")
            identity = LANE["app_identity"](bundle)
            self.assertEqual(identity[str(empty.relative_to(bundle))], LANE["sha256"](b""))
            with self.assertRaisesRegex(RuntimeError, "invalid fixture"):
                LANE["regular_bytes"](empty, 1024)


if __name__ == "__main__":
    unittest.main()
