#!/usr/bin/env python3

import importlib.util
import io
import json
from pathlib import Path
import re
import tarfile
import tempfile
import unittest
from unittest import mock


MODULE_PATH = Path(__file__).with_name("verify-android-signing-faults.py")
SPEC = importlib.util.spec_from_file_location("verify_android_signing_faults", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def valid_case(case_id):
    values = dict(zip(MODULE.COUNTERS, MODULE.EXPECTED_COUNTERS[case_id]))
    held = case_id in {
        "background_held_sign_completion", "expired_held_sign_completion",
    }
    values.update({
        "id": case_id,
        "terminal": MODULE.TERMINALS[case_id],
        "actualEventSequence": MODULE.REQUIRED_EVENT_SUBSEQUENCES[case_id].copy(),
        "exactUiStrings": MODULE.EXPECTED_UI[case_id].copy(),
        "permissionDialog": {
            "package": "com.google.android.permissioncontroller",
            "resource": "com.google.android.permissioncontroller:id/permission_deny_button",
            "text": "Don’t allow",
        } if case_id == "camera_permission_denied" else None,
        "ownerPhaseWhileHeld": "RETIRING"
            if case_id == "background_held_sign_completion" else None,
        "replacementAvailableWhileHeld": False
            if case_id == "background_held_sign_completion" else None,
        "oldCompletionAffectedReplacement": False
            if case_id == "background_held_sign_completion" else None,
        "configuredDeadlineMs": 120_000
            if case_id == "expired_held_sign_completion" else None,
        "releasedAfterDeadline": True
            if case_id == "expired_held_sign_completion" else None,
        "replayStatus": 6 if case_id == "consumed_lease_replay" else None,
        "replayResponseBytes": 0 if case_id == "consumed_lease_replay" else None,
        "heldPhase": 8 if held else None,
        "heldNativeRemainingMs": 119_900 if held else None,
        "heldElapsedMs": 120_250 if case_id == "expired_held_sign_completion"
            else 250 if held else None,
        "requestOwnersAfter": 0,
        "cameraOwnersAfter": 0,
        "nativeVaultBusyAfter": False,
        "ownerPhase": "none",
        "responseRetained": False,
        "frameRetained": False,
        "cleanupFault": False,
        "authenticationEvents": [
            dict(event) for event in MODULE.EXPECTED_AUTHENTICATION_EVENTS[case_id]
        ],
    })
    return values


def valid_evidence():
    return {
        "schema": "vault.android-signing-faults.v1",
        "syntheticCustodyOnly": True,
        "fixtureSchema": "vizor.app-fault-fixtures.v2",
        "head": "0" * 40,
        "apkSha256": {"app": "1" * 64, "test": "2" * 64},
        "device": {
            "serial": MODULE.OWNED_SERIAL,
            "avd": MODULE.OWNED_AVD,
            "model": "BASIC test emulator",
            "api": 35,
        },
        "signerNetwork": MODULE.FIXTURE_NETWORK,
        "fixtureManifestSha256": "3" * 64,
        "runStartedMonotonicMs": 100,
        "runFinishedMonotonicMs": 121_000,
        "cases": [valid_case(case_id) for case_id in MODULE.CASE_ORDER],
    }


class AndroidSigningFaultVerifierTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        (MODULE.ROOT / "artifacts").mkdir(exist_ok=True)

    def test_accepts_exact_nine_case_contract(self):
        value = valid_evidence()
        self.assertIs(MODULE.verify_evidence(value), value)

    def test_rejects_missing_duplicate_unknown_and_reordered_cases(self):
        mutations = []
        missing = valid_evidence()
        missing["cases"].pop()
        mutations.append(missing)
        duplicate = valid_evidence()
        duplicate["cases"][-1] = duplicate["cases"][0]
        mutations.append(duplicate)
        unknown = valid_evidence()
        unknown["cases"][0]["id"] = "unknown"
        mutations.append(unknown)
        reordered = valid_evidence()
        reordered["cases"] = list(reversed(reordered["cases"]))
        mutations.append(reordered)
        for value in mutations:
            with self.subTest(ids=[case.get("id") for case in value["cases"]]):
                with self.assertRaises(RuntimeError):
                    MODULE.verify_evidence(value)

    def test_rejects_non_numeric_or_wrong_boundary_counter(self):
        for replacement in (True, "1", 2):
            with self.subTest(replacement=replacement):
                value = valid_evidence()
                value["cases"][1]["reviewKeyLoadAttempts"] = replacement
                with self.assertRaisesRegex(RuntimeError, "boundary counters"):
                    MODULE.verify_evidence(value)

    def test_rejects_unbound_source_build_device_and_timing(self):
        mutations = []
        bad_head = valid_evidence()
        bad_head["head"] = "0" * 39
        mutations.append(bad_head)
        bad_apk = valid_evidence()
        bad_apk["apkSha256"]["test"] = "not-a-hash"
        mutations.append(bad_apk)
        bad_device = valid_evidence()
        bad_device["device"]["serial"] = "emulator-5554"
        mutations.append(bad_device)
        bad_time = valid_evidence()
        bad_time["runFinishedMonotonicMs"] = 99
        mutations.append(bad_time)
        for value in mutations:
            with self.assertRaises(RuntimeError):
                MODULE.verify_evidence(value)

    def test_rejects_owner_retention_and_boolean_strings(self):
        for field, replacement in (
            ("requestOwnersAfter", 1),
            ("cameraOwnersAfter", True),
            ("nativeVaultBusyAfter", "false"),
            ("responseRetained", True),
            ("frameRetained", True),
            ("cleanupFault", True),
        ):
            with self.subTest(field=field):
                value = valid_evidence()
                value["cases"][2][field] = replacement
                with self.assertRaises(RuntimeError):
                    MODULE.verify_evidence(value)

    def test_rejects_missing_or_reordered_boundary_events(self):
        value = valid_evidence()
        value["cases"][2]["actualEventSequence"].remove("signKeyLoadAttempt")
        with self.assertRaisesRegex(RuntimeError, "ordered boundary event"):
            MODULE.verify_evidence(value)
        value = valid_evidence()
        value["cases"][7]["actualEventSequence"].reverse()
        with self.assertRaisesRegex(RuntimeError, "ordered boundary event"):
            MODULE.verify_evidence(value)

    def test_rejects_missing_malformed_or_wrong_authentication_events(self):
        mutations = []
        missing = valid_evidence()
        missing["cases"][1]["authenticationEvents"] = []
        mutations.append(missing)
        wrong_outcome = valid_evidence()
        wrong_outcome["cases"][2]["authenticationEvents"][-1]["source"] = "allow"
        mutations.append(wrong_outcome)
        merged_prompts = valid_evidence()
        merged_prompts["cases"][7]["authenticationEvents"][2]["sequence"] = 1
        mutations.append(merged_prompts)
        extra_field = valid_evidence()
        extra_field["cases"][1]["authenticationEvents"][0]["reason"] = "review"
        mutations.append(extra_field)
        for value in mutations:
            with self.subTest(events=value["cases"][1]["authenticationEvents"]):
                with self.assertRaisesRegex(RuntimeError, "authentication event sequence"):
                    MODULE.verify_evidence(value)

    def test_camera_case_requires_no_authentication_prompt(self):
        value = valid_evidence()
        value["cases"][0]["authenticationEvents"] = [
            {"sequence": 1, "event": "presented"},
        ]
        with self.assertRaisesRegex(RuntimeError, "authentication event sequence"):
            MODULE.verify_evidence(value)

    def test_rejects_mocked_permission_denial(self):
        value = valid_evidence()
        value["cases"][0]["permissionDialog"]["package"] = MODULE.PACKAGE
        with self.assertRaisesRegex(RuntimeError, "permission-controller"):
            MODULE.verify_evidence(value)

    def test_rejects_short_expiry_and_non_native_replay(self):
        value = valid_evidence()
        value["cases"][4]["heldElapsedMs"] = 119_999
        with self.assertRaisesRegex(RuntimeError, "120-second"):
            MODULE.verify_evidence(value)
        value = valid_evidence()
        value["cases"][-1]["replayStatus"] = 5
        with self.assertRaisesRegex(RuntimeError, "InvalidLease"):
            MODULE.verify_evidence(value)
        value = valid_evidence()
        value["cases"][-1]["replayResponseBytes"] = 1
        with self.assertRaisesRegex(RuntimeError, "InvalidLease"):
            MODULE.verify_evidence(value)

    def test_rejects_replacement_during_drain_or_stale_effect(self):
        for field in ("replacementAvailableWhileHeld", "oldCompletionAffectedReplacement"):
            value = valid_evidence()
            value["cases"][3][field] = True
            with self.subTest(field=field), self.assertRaisesRegex(RuntimeError, "drain"):
                MODULE.verify_evidence(value)

    def test_rejects_protected_or_transport_evidence(self):
        value = valid_evidence()
        value["cases"][0]["authenticationEvents"] = [{"seed": "public-test-only"}]
        with self.assertRaisesRegex(RuntimeError, "protected or transport"):
            MODULE.verify_evidence(value)

    def test_existing_output_is_refused_before_tool_or_device_lookup(self):
        with tempfile.TemporaryDirectory(dir=MODULE.ROOT / "artifacts") as temporary:
            output = Path(temporary)
            sentinel = output / "sentinel"
            sentinel.write_bytes(b"preserve")
            argv = [
                str(MODULE_PATH), "--serial", MODULE.OWNED_SERIAL,
                "--avd", MODULE.OWNED_AVD, "--output", str(output),
            ]
            with mock.patch("sys.argv", argv), \
                    mock.patch.object(MODULE.runpy, "run_path") as inspect, \
                    self.assertRaisesRegex(RuntimeError, "already exists"):
                MODULE.main()
            inspect.assert_not_called()
            self.assertEqual(sentinel.read_bytes(), b"preserve")

    def test_failed_instrumentation_preserves_stdout_and_stderr(self):
        completed = mock.Mock(returncode=1, stdout="partial stdout\n", stderr="failure stderr\n")
        with tempfile.TemporaryDirectory() as temporary, \
                mock.patch.object(MODULE.subprocess, "run", return_value=completed):
            raw = Path(temporary) / "raw.txt"
            with self.assertRaisesRegex(RuntimeError, "exited 1"):
                MODULE.run_instrumentation(
                    ["adb", "-s", MODULE.OWNED_SERIAL],
                    "signing-faults",
                    raw,
                    timeout=1,
                )
            text = raw.read_text()
            self.assertIn("partial stdout", text)
            self.assertIn("failure stderr", text)

    def test_refuses_physical_or_different_emulator_before_output_creation(self):
        for serial, avd in (
            ("0123456789ABCDEF", MODULE.OWNED_AVD),
            ("emulator-5554", MODULE.OWNED_AVD),
            (MODULE.OWNED_SERIAL, "unowned-avd"),
        ):
            with tempfile.TemporaryDirectory(dir=MODULE.ROOT / "artifacts") as parent:
                output = Path(parent) / "new"
                argv = [str(MODULE_PATH), "--serial", serial, "--avd", avd, "--output", str(output)]
                with mock.patch("sys.argv", argv), self.assertRaisesRegex(RuntimeError, "owned BASIC"):
                    MODULE.main()
                self.assertFalse(output.exists())

    def test_static_adapter_is_closed_and_uses_real_boundaries(self):
        activity = (
            MODULE.ROOT / "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EMainActivity.kt"
        ).read_text()
        instrumentation = (
            MODULE.ROOT /
            "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt"
        ).read_text()
        wires = re.findall(r'\("([a-z_]+)"\)', activity[activity.index("internal enum class SigningFaultScenario"):activity.index("internal enum class E2EProtectedStage")])
        self.assertEqual(wires, MODULE.CASE_ORDER)
        self.assertIn("NativeBridge.vaultSpendFinish(lease, payload)", activity)
        self.assertIn("NativeBridge.spendPhase(lease)", activity)
        self.assertIn("SystemClock.elapsedRealtime()", instrumentation)
        self.assertIn("heldAt + 120_250L", instrumentation)
        self.assertIn("activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)", instrumentation)
        self.assertNotIn("activateFlutterAssistive(currentSharedSigningAction())", instrumentation)
        assistive = instrumentation.split(
            "private fun activateFlutterAssistive(id: FlutterControlRole)", 1,
        )[1].split("private fun assistiveApprovalCopy(", 1)[0]
        self.assertIn("flutterNode(id, action = true)", assistive)
        self.assertIn("assistiveApprovalCopy(id, role)", assistive)
        self.assertLess(assistive.index("assistiveApprovalCopy(id, role)"),
                        assistive.index("performAction(AccessibilityNodeInfo.ACTION_CLICK)"))
        oracle = instrumentation.split("private fun assistiveApprovalCopy(", 1)[1].split(
            "private fun clickFlutter(ids:", 1)[0]
        for role in ("REVIEW_APPROVE", "ACCOUNT_EXPORT_APPROVE", "PHRASE_APPROVE", "RETIREMENT_APPROVE"):
            self.assertIn("FlutterControlId." + role, oracle)
        self.assertIn("check(matches.size == 1)", oracle)
        self.assertIn("|shield|move funds|delegate|keep in wallet)$", oracle)
        self.assertIn("permissioncontroller", instrumentation)
        self.assertNotIn("Thread.sleep(120_000)", activity)

    def test_host_preserves_state_before_clear_and_has_only_two_invocations(self):
        source = MODULE_PATH.read_text()
        main_source = source[source.index("def main():"):]
        self.assertLess(
            main_source.index("preserve_existing(target, output)"),
            main_source.index('"pm", "clear", PACKAGE'),
        )
        self.assertLess(
            main_source.index("restored_state = verify_restored_state(target, preserved)"),
            main_source.index('report_value["preexistingStateRestored"] = True'),
        )
        self.assertIn('"complete-e2e-app-data.tar"', source)
        self.assertNotIn('"public-e2e-testdata.tar"', source)
        self.assertEqual(source.count('"signing-fault-permission"'), 1)
        self.assertEqual(source.count('"signing-faults"'), 1)
        self.assertIn('"clear-permission-flags"', source)
        self.assertEqual(MODULE.ALLOWED_CHANGES, {
            "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EMainActivity.kt",
            "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt",
            "scripts/verify-android-signing-faults.py",
            "scripts/test-verify-android-signing-faults.py",
        })

    def test_archive_manifest_binds_all_files_and_rejects_links(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / "data.tar"
            with tarfile.open(archive, "w") as value:
                directory = tarfile.TarInfo("./shared_prefs")
                directory.type = tarfile.DIRTYPE
                directory.mode = 0o700
                value.addfile(directory)
                payload = b"public synthetic state"
                file_info = tarfile.TarInfo("./shared_prefs/state.xml")
                file_info.mode = 0o600
                file_info.size = len(payload)
                value.addfile(file_info, io.BytesIO(payload))
            manifest = MODULE._archive_manifest(archive)
            self.assertEqual(manifest["shared_prefs/state.xml"]["size"], len(payload))
            self.assertEqual(
                manifest["shared_prefs/state.xml"]["sha256"],
                MODULE.hashlib.sha256(payload).hexdigest(),
            )

            with tarfile.open(archive, "w") as value:
                link = tarfile.TarInfo("./escape")
                link.type = tarfile.SYMTYPE
                link.linkname = "../outside"
                value.addfile(link)
            with self.assertRaisesRegex(RuntimeError, "unsupported entry"):
                MODULE._archive_manifest(archive)

    def test_camera_permission_snapshot_parses_api_36_dumpsys_state(self):
        raw = """Packages:
  Package [com.keplr.vizor.vault.e2e] (19f6fb4):
    userId=10218
    User 0: ceDataInode=17255 installed=true hidden=false suspended=false
      gids=[3002, 3003]
      runtime permissions:
        android.permission.CAMERA: granted=true, flags=[ USER_SET|USER_SENSITIVE_WHEN_GRANTED|USER_SENSITIVE_WHEN_DENIED]
Dexopt state:
"""
        self.assertEqual(MODULE._parse_camera_permission_state(raw), {
            "granted": True,
            "restorableFlags": {"user-set": True, "user-fixed": False},
            "systemDerivedFlags": {
                "user-sensitive-when-granted": True,
                "user-sensitive-when-denied": True,
            },
        })

    def test_camera_permission_snapshot_rejects_ambiguous_or_unknown_state(self):
        raw = """Packages:
  Package [com.keplr.vizor.vault.e2e] (19f6fb4):
    User 0: installed=true
      runtime permissions:
        android.permission.CAMERA: granted=true, flags=[ USER_SENSITIVE_WHEN_GRANTED|USER_SENSITIVE_WHEN_DENIED]
"""
        mutations = {
            "unsupported flags": raw.replace(
                "USER_SENSITIVE_WHEN_DENIED", "USER_SENSITIVE_WHEN_DENIED|ONE_TIME",
            ),
            "exactly one CAMERA": raw.replace(
                "        android.permission.CAMERA:",
                "        android.permission.CAMERA: granted=false, flags=[ ]\n"
                "        android.permission.CAMERA:",
            ),
            "exactly one User 0": raw + "    User 1: installed=true\n",
            "exactly one E2E package": raw + (
                "  Package [com.keplr.vizor.vault.e2e] (duplicate):\n"
                "    User 0: installed=true\n"
            ),
        }
        for error, value in mutations.items():
            with self.subTest(error=error), self.assertRaisesRegex(RuntimeError, error):
                MODULE._parse_camera_permission_state(value)

    def test_camera_permission_snapshot_uses_one_dumpsys_query(self):
        raw = """Packages:
  Package [com.keplr.vizor.vault.e2e] (19f6fb4):
    User 0: installed=true
      runtime permissions:
        android.permission.CAMERA: granted=false, flags=[ USER_FIXED]
"""
        result = mock.Mock(returncode=0, stdout=raw)
        with mock.patch.object(MODULE, "run_optional", return_value=result) as run_optional:
            state = MODULE._camera_permission_state(["adb", "-s", "serial"])
        self.assertFalse(state["granted"])
        run_optional.assert_called_once_with([
            "adb", "-s", "serial", "shell", "dumpsys", "package", MODULE.PACKAGE,
        ])

    def test_restore_writes_only_restorable_permission_flags(self):
        preserved = {
            "packages": [{
                "package": MODULE.PACKAGE,
                "path": "scripts/test-verify-android-signing-faults.py",
            }],
            "appData": None,
            "cameraPermission": {
                "granted": True,
                "restorableFlags": {"user-set": True, "user-fixed": False},
                "systemDerivedFlags": {
                    "user-sensitive-when-granted": True,
                    "user-sensitive-when-denied": True,
                },
            },
        }
        with mock.patch.object(MODULE, "run") as run, \
                mock.patch.object(MODULE, "run_optional"):
            MODULE.restore_existing(["adb"], preserved)
        commands = [call.args[0] for call in run.call_args_list]
        self.assertIn([
            "adb", "shell", "pm", "set-permission-flags", MODULE.PACKAGE,
            MODULE.CAMERA_PERMISSION, "user-set",
        ], commands)
        flattened = [item for command in commands for item in command]
        self.assertNotIn("user-sensitive-when-granted", flattened)
        self.assertNotIn("user-sensitive-when-denied", flattened)

    def test_verify_restored_state_compares_apks_data_and_permission(self):
        original_manifest = {
            ".": {"type": "directory", "mode": 0o700},
            "files/state": {
                "type": "file", "mode": 0o600, "size": 1,
                "sha256": MODULE.hashlib.sha256(b"x").hexdigest(),
            },
        }
        with tempfile.TemporaryDirectory(dir=MODULE.ROOT / "artifacts") as temporary:
            archive = Path(temporary) / "data.tar"
            with tarfile.open(archive, "w") as value:
                root = tarfile.TarInfo(".")
                root.type = tarfile.DIRTYPE
                root.mode = 0o700
                value.addfile(root)
                item = tarfile.TarInfo("./files/state")
                item.mode = 0o600
                item.size = 1
                value.addfile(item, io.BytesIO(b"x"))
            relative = archive.relative_to(MODULE.ROOT)
            preserved = {
                "packages": [{"package": MODULE.PACKAGE, "sha256": "a" * 64}],
                "appData": {
                    "path": str(relative),
                    "manifestSha256": MODULE._manifest_sha256(original_manifest),
                },
                "cameraPermission": {
                    "granted": False,
                    "restorableFlags": {"user-set": True, "user-fixed": False},
                    "systemDerivedFlags": {
                        "user-sensitive-when-granted": True,
                        "user-sensitive-when-denied": True,
                    },
                },
            }

            def capture(_target, destination):
                destination.write_bytes(archive.read_bytes())

            with mock.patch.object(MODULE, "collect_package_state", return_value=[{
                    "package": MODULE.PACKAGE, "installed": True, "sha256": "a" * 64,
                    "remotePath": "/data/app/base.apk",
                }]), mock.patch.object(MODULE, "_capture_app_data", side_effect=capture), \
                    mock.patch.object(MODULE, "_camera_permission_state",
                                      return_value=preserved["cameraPermission"]):
                verified = MODULE.verify_restored_state(["adb"], preserved)
            self.assertEqual(
                verified["appDataManifestSha256"], preserved["appData"]["manifestSha256"],
            )

            changed = dict(preserved)
            changed["cameraPermission"] = {
                "granted": True,
                "restorableFlags": {"user-set": True, "user-fixed": False},
                "systemDerivedFlags": {
                    "user-sensitive-when-granted": True,
                    "user-sensitive-when-denied": True,
                },
            }
            with mock.patch.object(MODULE, "collect_package_state", return_value=[{
                    "package": MODULE.PACKAGE, "installed": True, "sha256": "a" * 64,
                    "remotePath": "/data/app/base.apk",
                }]), mock.patch.object(MODULE, "_capture_app_data", side_effect=capture), \
                    mock.patch.object(MODULE, "_camera_permission_state",
                                      return_value=preserved["cameraPermission"]), \
                    self.assertRaisesRegex(RuntimeError, "CAMERA permission"):
                MODULE.verify_restored_state(["adb"], changed)


if __name__ == "__main__":
    unittest.main()
