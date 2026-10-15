#!/usr/bin/env python3
"""Focused host tests for the Android-companion two-app runner contract."""
from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

SCRIPT = Path(__file__).with_name("two-app-android-companion-e2e.py")
SPEC = importlib.util.spec_from_file_location("two_app_android_companion_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class AndroidCompanionContractTest(unittest.TestCase):
    namespace = "0123456789abcdef"
    emulator = "emulator-5554"

    def setUp(self):
        self.package = MODULE.companion_package(self.namespace)
        self.exchange = MODULE.android_exchange_path(self.package, self.namespace)
        self.ready = {
            "schema": "vizor.offline-ordinary-input-ready.v1",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "bundle": self.package,
            "simulator": self.emulator,
            "supportDirectory": self.exchange,
            "walletDbDestination": f"{self.exchange}/wallet.db",
            "fixtureManifestDestination": f"{self.exchange}/fixture-manifest.json",
            "fixtureReadyGate": f"{self.exchange}/fixture-ready.json",
            "signerReadyGate": f"{self.exchange}/signer-ready.json",
            "requestStagedGate": f"{self.exchange}/request-staged.json",
            "responseFramesDestination": f"{self.exchange}/response-frames.json",
        }

    def test_accepts_exact_owned_android_ready_contract(self):
        self.assertEqual(
            MODULE.validate_companion_ready(
                self.ready, self.namespace, self.package, self.emulator
            ),
            self.exchange,
        )

    def test_manual_companion_build_is_arm64_only(self):
        command = MODULE.companion_build_command(["EXAMPLE=true"])
        self.assertEqual(command[:4], ["fvm", "flutter", "build", "apk"])
        self.assertEqual(command.count("--target-platform=android-arm64"), 1)
        self.assertNotIn("android-arm", command)
        self.assertNotIn("android-x64", command)
        self.assertIn(
            "--target=integration_test/offline_ordinary_send_test.dart", command
        )
        self.assertIn("--dart-define=EXAMPLE=true", command)

    def test_rejects_foreign_package_and_escaped_destination(self):
        for key, value in (
            ("bundle", "com.keplr.vizor"),
            ("walletDbDestination", "/data/local/tmp/wallet.db"),
            ("namespace", "fedcba9876543210"),
        ):
            changed = dict(self.ready)
            changed[key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                MODULE.validate_companion_ready(
                    changed, self.namespace, self.package, self.emulator
                )

    def test_package_requires_fresh_bounded_namespace(self):
        for namespace in ("ABCDEF0123456789", "0123", "0" * 17, "../owned-path-test"):
            with self.subTest(namespace=namespace), self.assertRaises(RuntimeError):
                MODULE.companion_package(namespace)

    def test_receipt_requires_exact_response_and_durable_retirement(self):
        response_hash = "ab" * 32
        fixture_url = "http://127.0.0.1:43127"
        receipt = {
            "schema": "vizor.offline-ordinary-receipt.v1",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "status": "broadcasted",
            "responseSha256": response_hash,
            "lightwalletdUrl": fixture_url,
            "nativeHistoryObserved": True,
            "outboxAbsentAfterAck": True,
            "transientOwnerRetired": True,
        }
        MODULE.validate_receipt(receipt, self.namespace, response_hash, fixture_url)
        for key, value in (
            ("responseSha256", "cd" * 32),
            ("status", "submitted"),
            ("nativeHistoryObserved", False),
            ("outboxAbsentAfterAck", False),
            ("transientOwnerRetired", False),
        ):
            changed = dict(receipt)
            changed[key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                MODULE.validate_receipt(
                    changed, self.namespace, response_hash, fixture_url
                )

    def test_retained_synthetic_signer_evidence_stays_bound_after_completion(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            response = root / "signer-response.cbor"
            copied = root / "response.cbor"
            payload = b"fresh synthetic signer response"
            response.write_bytes(payload)
            copied.write_bytes(payload)
            response_hash = MODULE.hashlib.sha256(payload).hexdigest()
            native = {"bytes": len(payload), "sha256": response_hash}

            evidence = MODULE.validate_retained_signer_test_evidence(
                response, copied, response_hash, native, dict(native)
            )

            self.assertEqual(
                evidence,
                {
                    "classification": "synthetic-signer-test-evidence",
                    "bytes": len(payload),
                    "sha256": response_hash,
                },
            )

    def test_retained_signer_evidence_rejects_tampering_and_changed_completion(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            response = root / "signer-response.cbor"
            copied = root / "response.cbor"
            payload = b"fresh synthetic signer response"
            response.write_bytes(payload)
            copied.write_bytes(payload)
            response_hash = MODULE.hashlib.sha256(payload).hexdigest()
            native = {"bytes": len(payload), "sha256": response_hash}

            response.write_bytes(b"tampered synthetic signer response")
            with self.assertRaisesRegex(RuntimeError, "differs from"):
                MODULE.validate_retained_signer_test_evidence(
                    response, copied, response_hash, native, dict(native)
                )
            response.write_bytes(payload)
            changed = {"bytes": len(payload), "sha256": "cd" * 32}
            with self.assertRaisesRegex(RuntimeError, "completion changed"):
                MODULE.validate_retained_signer_test_evidence(
                    response, copied, response_hash, native, changed
                )

    def test_retained_signer_evidence_rejects_symlink_hardlink_and_oversize_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "target.cbor"
            response = root / "signer-response.cbor"
            copied = root / "response.cbor"
            payload = b"fresh synthetic signer response"
            target.write_bytes(payload)
            response.symlink_to(target)
            copied.write_bytes(payload)
            response_hash = MODULE.hashlib.sha256(payload).hexdigest()
            native = {"bytes": len(payload), "sha256": response_hash}
            with self.assertRaisesRegex(RuntimeError, "missing or unsafe"):
                MODULE.validate_retained_signer_test_evidence(
                    response, copied, response_hash, native, dict(native)
                )

            response.unlink()
            oversized = b"x" * (MODULE.SIGNER_TEST_EVIDENCE_LIMIT + 1)
            response.write_bytes(oversized)
            with self.assertRaisesRegex(RuntimeError, "bounded single-linked"):
                MODULE.validate_retained_signer_test_evidence(
                    response,
                    copied,
                    response_hash,
                    native,
                    dict(native),
                )

            response.unlink()
            response.write_bytes(payload)
            os.link(response, root / "second-link.cbor")
            with self.assertRaisesRegex(RuntimeError, "bounded single-linked"):
                MODULE.validate_retained_signer_test_evidence(
                    response, copied, response_hash, native, dict(native)
                )

    def test_reverse_listing_requires_one_exact_port_mapping(self):
        self.assertEqual(
            MODULE.validate_reverse_listing(
                ["host-20 tcp:43127 tcp:43127"], 43127
            ),
            "host-20",
        )
        for listing in (
            [],
            ["host-20 tcp:43128 tcp:43128"],
            ["host-20 tcp:43127 tcp:43128"],
            [
                "host-20 tcp:43127 tcp:43127",
                "host-21 tcp:43127 tcp:43127",
            ],
        ):
            with self.subTest(listing=listing), self.assertRaises(RuntimeError):
                MODULE.validate_reverse_listing(listing, 43127)

    def test_selected_android_device_requires_exact_serial_and_avd(self):
        MODULE.validate_selected_android_device(
            self.emulator,
            self.emulator,
            ["vizor_offline_mvp_01a12dcd", "OK"],
            "vizor_offline_mvp_01a12dcd",
        )
        for serial_reply, avd_lines in (
            ("emulator-5556", ["vizor_offline_mvp_01a12dcd", "OK"]),
            (self.emulator, ["another_avd", "OK"]),
            (self.emulator, ["vizor_offline_mvp_01a12dcd", "another_avd"]),
        ):
            with self.subTest(serial=serial_reply, avd=avd_lines), self.assertRaises(
                RuntimeError
            ):
                MODULE.validate_selected_android_device(
                    serial_reply,
                    self.emulator,
                    avd_lines,
                    "vizor_offline_mvp_01a12dcd",
                )

    def test_reverse_command_state_tracks_success_before_listing_verification(self):
        self.assertIsNone(
            MODULE.record_reverse_acquisition(
                None, False, self.emulator, 43127
            )
        )
        acquired = MODULE.record_reverse_acquisition(
            None, True, self.emulator, 43127
        )
        self.assertEqual(
            acquired,
            {
                "serial": self.emulator,
                "port": 43127,
                "backendLabel": None,
                "verified": False,
            },
        )
        verified = MODULE.verify_reverse_acquisition(
            acquired, ["host-20 tcp:43127 tcp:43127"]
        )
        self.assertEqual(verified["verified"], True)
        self.assertEqual(verified["backendLabel"], "host-20")

        for listing in (
            [
                "host-20 tcp:43127 tcp:43127",
                "host-21 tcp:43127 tcp:43127",
            ],
        ):
            with self.subTest(listing=listing), self.assertRaises(RuntimeError):
                MODULE.verify_reverse_acquisition(acquired, listing)
            self.assertEqual(acquired["verified"], False)

        with self.assertRaises(RuntimeError):
            MODULE.verify_reverse_acquisition(
                verified, ["host-21 tcp:43127 tcp:43127"]
            )

    def test_installed_artifact_must_equal_selected_apk_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            selected = root / "selected.apk"
            installed = root / "installed.apk"
            selected.write_bytes(b"selected-build")
            installed.write_bytes(b"selected-build")
            self.assertEqual(
                MODULE.validate_artifact_bytes(selected, installed),
                MODULE.digest(selected),
            )
            installed.write_bytes(b"rebuilt-with-different-identity")
            with self.assertRaises(RuntimeError):
                MODULE.validate_artifact_bytes(selected, installed)

    def test_marker_pid_must_match_the_selected_device_process(self):
        marker = {"pid": 4172}
        self.assertEqual(MODULE.validate_marker_pid(marker, "4172\n"), 4172)
        for value, pidof in (({"pid": 0}, "0"), (marker, "4173"), (marker, "4172 4173")):
            with self.subTest(value=value, pidof=pidof), self.assertRaises(RuntimeError):
                MODULE.validate_marker_pid(value, pidof)

    def test_pull_failure_preserves_diagnostics_after_acquisition_proof(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            selected = root / "selected.apk"
            selected.write_bytes(b"selected synthetic apk")
            fake_adb = root / "adb"
            fake_adb.write_text(
                f"#!{sys.executable}\n"
                "import os,sys\n"
                "os.write(1,b'pull stdout')\n"
                "os.write(2,b'pull stderr')\n"
                "raise SystemExit(7)\n"
            )
            fake_adb.chmod(0o755)

            active = object.__new__(MODULE.Run)
            active.environment = dict(os.environ)
            active.report = {"status": "incomplete", "commands": []}
            snapshots = []
            active.save = lambda: snapshots.append(
                json.loads(json.dumps(active.report))
            )
            ownership = {
                "serial": self.emulator,
                "package": self.package,
                "appRemotePath": "/data/app/owned/base.apk",
                "appSha256": "ab" * 32,
            }
            acquisition = active.persist_companion_acquisition(
                ownership, 4172, selected
            )
            self.assertEqual(snapshots[0]["companionAcquisition"], acquisition)
            self.assertEqual(acquisition["selectedSha256"], MODULE.digest(selected))
            self.assertEqual(acquisition["pid"], 4172)

            with self.assertRaisesRegex(RuntimeError, "separated CLI diagnostics"):
                active.run_cli(
                    "pull-installed-companion",
                    [fake_adb, "-s", self.emulator, "pull", "/remote.apk", root / "copy.apk"],
                )
            failure = active.report["commands"][-1]
            self.assertEqual(failure["returnCode"], 7)
            self.assertEqual(failure["stdout"]["text"], "pull stdout")
            self.assertEqual(failure["stderr"]["text"], "pull stderr")
            self.assertEqual(snapshots[0]["commands"], [])

            with self.assertRaises(subprocess.CalledProcessError):
                active.capture([fake_adb, "get-serialno"])
            capture = active.report["adbCaptureFailures"][-1]
            self.assertEqual(capture["returnCode"], 7)
            self.assertEqual(capture["stdout"]["text"], "pull stdout")
            self.assertEqual(capture["stderr"]["text"], "pull stderr")

    def test_android_private_read_uses_binary_no_pty_shell_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fake_adb = root / "adb"
            fake_adb.write_text(
                f"#!{sys.executable}\n"
                "import os,sys\n"
                "args=sys.argv[1:]\n"
                f"expected=['-s',{self.emulator!r},'shell','-T','run-as',{self.package!r},'cat']\n"
                "if args[:-1] != expected:\n"
                "    os.write(2, ('unexpected argv: '+repr(args)+'\\n').encode())\n"
                "    raise SystemExit(91)\n"
                "remote=args[-1]\n"
                "name=remote.rsplit('/',1)[-1]\n"
                "if name == 'payload.bin':\n"
                "    os.write(1,b'\\x00\\xffbinary\\r\\n')\n"
                "elif name == 'missing.json':\n"
                "    os.write(2,f'cat: {remote}: No such file or directory\\n'.encode())\n"
                "    raise SystemExit(1)\n"
                "elif name == 'uninstalled.json':\n"
                f"    os.write(2,b'run-as: unknown package: {self.package}\\n')\n"
                "    raise SystemExit(1)\n"
                "elif name == 'unknown.json':\n"
                "    os.write(2,b'run-as: permission denied\\n')\n"
                "    raise SystemExit(1)\n"
                "elif name == 'empty.json':\n"
                "    pass\n"
                "elif name == 'oversize.bin':\n"
                "    os.write(1,b'x'*65)\n"
                "elif name == 'malformed.json':\n"
                "    os.write(1,b'{')\n"
                "elif name == 'stdout-error.json':\n"
                f"    os.write(1,b'run-as: unknown package: {self.package}\\n')\n"
                "else:\n"
                "    raise SystemExit(92)\n"
            )
            fake_adb.chmod(0o755)
            target = [fake_adb, "-s", self.emulator]
            prefix = f"files/offline-ordinary-e2e/{self.namespace}"
            self.assertEqual(
                MODULE.read_android_private_bytes(
                    target, self.package, f"{prefix}/payload.bin", 64
                ),
                b"\x00\xffbinary\r\n",
            )
            for name in ("missing.json", "uninstalled.json"):
                with self.subTest(name=name):
                    self.assertIsNone(
                        MODULE.read_android_private_bytes(
                            target,
                            self.package,
                            f"{prefix}/{name}",
                            64,
                            missing_ok=True,
                        )
                    )
            for name in ("unknown.json", "empty.json"):
                with self.subTest(name=name), self.assertRaises(RuntimeError):
                    MODULE.read_android_private_bytes(
                        target,
                        self.package,
                        f"{prefix}/{name}",
                        64,
                        missing_ok=True,
                    )
            with self.assertRaises(RuntimeError):
                MODULE.read_android_private_bytes(
                    target, self.package, f"{prefix}/oversize.bin", 64
                )

            active = object.__new__(MODULE.Run)
            active.adb_target = target
            active.companion_package = self.package
            active.namespace = self.namespace
            for name in ("malformed.json", "stdout-error.json"):
                with self.subTest(name=name), self.assertRaises(ValueError):
                    active.android_json(name, missing_ok=True)

    def test_cleanup_requires_the_exact_acquired_identity(self):
        expected = {
            "serial": self.emulator,
            "package": self.package,
            "appSha256": "ab" * 32,
        }
        self.assertTrue(MODULE.cleanup_ownership_matches(expected, dict(expected)))
        for key, value in (
            ("serial", "emulator-5556"),
            ("package", "com.keplr.vizor"),
            ("appSha256", "ef" * 32),
        ):
            changed = dict(expected)
            changed[key] = value
            with self.subTest(key=key):
                self.assertFalse(MODULE.cleanup_ownership_matches(expected, changed))

    def test_cleanup_target_requires_exact_namespace_identity_and_emulator(self):
        expected = {
            "serial": self.emulator,
            "package": self.package,
            "appRemotePath": "/data/app/owned/base.apk",
            "appSha256": "ab" * 32,
        }
        self.assertTrue(
            MODULE.exact_synthetic_cleanup_target(
                expected,
                dict(expected),
                self.namespace,
                self.package,
                self.emulator,
            )
        )
        for namespace, package, emulator in (
            ("fedcba9876543210", self.package, self.emulator),
            (self.namespace, "com.keplr.vizor", self.emulator),
            (self.namespace, self.package, "physical-device"),
        ):
            with self.subTest(namespace=namespace, package=package, emulator=emulator):
                self.assertFalse(
                    MODULE.exact_synthetic_cleanup_target(
                        expected,
                        dict(expected),
                        namespace,
                        package,
                        emulator,
                    )
                )

    def cleanup_run(self):
        active = object.__new__(MODULE.Run)
        active.fixture_stop = None
        active.children = []
        active.namespace = self.namespace
        active.online = self.emulator
        active.adb_target = ["adb", "-s", self.emulator]
        active.companion_package = self.package
        active.owned_companion = {
            "serial": self.emulator,
            "package": self.package,
            "appRemotePath": "/data/app/owned/base.apk",
            "appSha256": "ab" * 32,
        }
        active.companion_artifacts_copied = True
        active.reverse_owner = None
        active.report = {"status": "pass"}
        active.save = lambda: None
        return active

    def test_close_uninstalls_only_after_second_exact_identity_check(self):
        active = self.cleanup_run()
        ownership_calls = []
        active.current_companion_ownership = lambda: (
            ownership_calls.append(True) or dict(active.owned_companion)
        )
        commands = []

        def run(command, **_kwargs):
            commands.append(command)
            stdout = b"Success\n" if "uninstall" in command else b""
            return subprocess.CompletedProcess(command, 0, stdout, b"")

        with mock.patch.object(MODULE.subprocess, "run", side_effect=run):
            active.close()

        self.assertEqual(len(ownership_calls), 2)
        self.assertEqual(commands[0][-3:], ["am", "force-stop", self.package])
        self.assertEqual(commands[1][-2:], ["uninstall", self.package])
        self.assertEqual(active.report["companionCleanup"]["uninstalled"], True)
        self.assertEqual(active.report["companionCleanup"]["retained"], False)

    def test_close_retains_package_if_identity_changes_before_uninstall(self):
        active = self.cleanup_run()
        changed = dict(active.owned_companion)
        changed["appSha256"] = "cd" * 32
        ownership = iter([dict(active.owned_companion), changed])
        active.current_companion_ownership = lambda: next(ownership)
        commands = []

        def run(command, **_kwargs):
            commands.append(command)
            return subprocess.CompletedProcess(command, 0, b"", b"")

        with mock.patch.object(MODULE.subprocess, "run", side_effect=run):
            with self.assertRaisesRegex(RuntimeError, "identity changed before uninstall"):
                active.close()

        self.assertEqual(len(commands), 1)
        self.assertNotIn("uninstall", commands[0])
        self.assertEqual(active.report["companionCleanup"]["retained"], True)
        self.assertEqual(active.report["status"], "fail")

    def test_close_records_uninstall_failure_as_cleanup_failure(self):
        active = self.cleanup_run()
        active.current_companion_ownership = lambda: dict(active.owned_companion)

        def run(command, **_kwargs):
            if "uninstall" in command:
                return subprocess.CompletedProcess(command, 1, b"Failure\n", b"denied\n")
            return subprocess.CompletedProcess(command, 0, b"", b"")

        with mock.patch.object(MODULE.subprocess, "run", side_effect=run):
            with self.assertRaisesRegex(RuntimeError, "owned companion uninstall failed"):
                active.close()

        cleanup = active.report["companionCleanup"]
        self.assertEqual(cleanup["uninstallAttempted"], True)
        self.assertEqual(cleanup["uninstalled"], False)
        self.assertEqual(cleanup["retained"], True)
        self.assertEqual(cleanup["uninstallFailure"]["returnCode"], 1)

    def test_force_stop_failure_retains_package_without_second_identity_query(self):
        active = self.cleanup_run()
        ownership_calls = []
        active.current_companion_ownership = lambda: (
            ownership_calls.append(True) or dict(active.owned_companion)
        )
        commands = []

        def run(command, **_kwargs):
            commands.append(command)
            return subprocess.CompletedProcess(command, 7, b"force stdout\n", b"denied\n")

        with mock.patch.object(MODULE.subprocess, "run", side_effect=run):
            with self.assertRaisesRegex(RuntimeError, "owned companion force-stop failed"):
                active.close()

        self.assertEqual(len(ownership_calls), 1)
        self.assertEqual(len(commands), 1)
        self.assertNotIn("uninstall", commands[0])
        cleanup = active.report["companionCleanup"]
        self.assertEqual(cleanup["uninstallAttempted"], False)
        self.assertEqual(cleanup["retained"], True)
        self.assertEqual(cleanup["retainedForForceStopFailure"], True)
        self.assertEqual(cleanup["failure"]["returnCode"], 7)
        self.assertEqual(cleanup["failure"]["stdout"]["text"], "force stdout\n")
        self.assertEqual(cleanup["failure"]["stderr"]["text"], "denied\n")

    def test_interrupted_close_retains_package_for_uncopied_artifacts(self):
        active = self.cleanup_run()
        active.companion_artifacts_copied = False
        active.report = {"status": "fail", "error": "interrupted run"}
        active.current_companion_ownership = lambda: dict(active.owned_companion)
        commands = []

        def run(command, **_kwargs):
            commands.append(command)
            return subprocess.CompletedProcess(command, 0, b"", b"")

        with mock.patch.object(MODULE.subprocess, "run", side_effect=run):
            active.close()

        self.assertEqual(len(commands), 1)
        self.assertNotIn("uninstall", commands[0])
        cleanup = active.report["companionCleanup"]
        self.assertEqual(cleanup["retainedForArtifactRecovery"], True)
        self.assertEqual(cleanup["retained"], True)
        self.assertEqual(active.report["error"], "interrupted run")

    def test_cleanup_preserves_separated_capture_failure(self):
        active = object.__new__(MODULE.Run)
        active.fixture_stop = None
        active.children = []
        active.owned_companion = {
            "serial": self.emulator,
            "package": self.package,
            "appRemotePath": "/data/app/owned/base.apk",
            "appSha256": "ab" * 32,
        }
        active.reverse_owner = None
        active.companion_package = self.package
        active.report = {"status": "pass"}
        active.current_companion_ownership = lambda: (_ for _ in ()).throw(
            subprocess.CalledProcessError(
                9,
                ["adb", "shell", "pm", "path", self.package],
                output="pm stdout",
                stderr="pm stderr",
            )
        )
        active.save = lambda: None

        with self.assertRaises(RuntimeError):
            active.close()
        failure = active.report["companionCleanup"]["failure"]
        self.assertEqual(failure["returnCode"], 9)
        self.assertEqual(failure["stdout"]["text"], "pm stdout")
        self.assertEqual(failure["stderr"]["text"], "pm stderr")

    def test_flutter_result_and_cleanup_failure_are_bound_to_report_status(self):
        MODULE.validate_flutter_test_log(
            "sends a synthetic ordinary transaction through the offline signer apps\n"
            "All tests passed!\n"
        )
        with self.assertRaises(RuntimeError):
            MODULE.validate_flutter_test_log("All tests passed!\n")

        report = {"status": "pass"}
        message = MODULE.apply_cleanup_result(
            report, ["owned reverse cleanup could not be verified"]
        )
        self.assertEqual(report["status"], "fail")
        self.assertEqual(report["error"], message)
        failed_report = {"status": "fail", "error": "primary failure"}
        self.assertIsNone(
            MODULE.apply_cleanup_result(failed_report, ["cleanup also failed"])
        )
        self.assertEqual(failed_report["error"], "primary failure")

    def test_close_persists_failed_status_and_retains_unverified_reverse(self):
        active = object.__new__(MODULE.Run)
        active.fixture_stop = None
        active.children = []
        active.owned_companion = None
        active.reverse_owner = {
            "serial": self.emulator,
            "port": 43127,
            "backendLabel": None,
            "verified": False,
        }
        active.adb_target = ["adb", "-s", self.emulator]
        active.report = {"status": "pass"}
        active.capture = lambda _: "host-20 tcp:43127 tcp:43127"
        saves = []
        active.save = lambda: saves.append(dict(active.report))

        with self.assertRaises(RuntimeError):
            active.close()
        self.assertEqual(active.report["status"], "fail")
        self.assertEqual(active.report["reverseCleanup"]["retained"], True)
        self.assertEqual(active.report["reverseCleanup"]["removed"], False)
        self.assertEqual(saves[-1]["status"], "fail")

    def test_failed_no_rebind_collision_is_never_deleted(self):
        collision = ["host-20 tcp:43127 tcp:43127"]
        self.assertEqual(
            MODULE.validate_reverse_listing(collision, 43127),
            "host-20",
        )
        active = object.__new__(MODULE.Run)
        active.fixture_stop = None
        active.children = []
        active.owned_companion = None
        active.reverse_owner = MODULE.record_reverse_acquisition(
            None, False, self.emulator, 43127
        )
        active.report = {"status": "pass"}
        captures = []
        active.capture = lambda command: captures.append(command)
        active.save = lambda: None
        active.close()
        self.assertNotIn("reverseCleanup", active.report)
        self.assertEqual(captures, [])

    def test_run_timeout_drains_only_its_synthetic_process_group(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            descendant_pid = root / "descendant.pid"
            script = (
                "import pathlib,signal,subprocess,sys,time\n"
                "child=subprocess.Popen([sys.executable,'-c','import time;time.sleep(60)'])\n"
                "def stop(*_):\n"
                "    child.poll() is not None or child.terminate()\n"
                "    child.wait()\n"
                "    raise SystemExit(0)\n"
                "signal.signal(signal.SIGTERM,stop)\n"
                f"pathlib.Path({str(descendant_pid)!r}).write_text(str(child.pid))\n"
                "time.sleep(60)\n"
            )
            active = object.__new__(MODULE.Run)
            active.output = root
            active.environment = dict(os.environ)
            active.report = {"status": "incomplete", "commands": []}
            saves = []
            active.save = lambda: saves.append(dict(active.report))

            with self.assertRaisesRegex(RuntimeError, "owned process group drained"):
                active.run(
                    "synthetic-timeout",
                    [sys.executable, "-c", script],
                    timeout=0.5,
                )
            self.assertTrue(descendant_pid.is_file())
            pid = int(descendant_pid.read_text())
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.05)
            else:
                self.fail("synthetic descendant survived its owned process-group timeout")
            self.assertEqual(active.report["status"], "fail")
            self.assertEqual(active.report["commands"][-1]["timedOut"], True)
            cleanup = active.report["commands"][-1]["ownedGroupCleanup"]
            self.assertEqual(cleanup["sentTerm"], True)
            self.assertFalse(MODULE.owned_group_alive(cleanup["processGroup"]))
            self.assertEqual(saves[-1]["status"], "fail")


if __name__ == "__main__":
    unittest.main()
