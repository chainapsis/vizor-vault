#!/usr/bin/env python3
"""Host regressions for the fail-closed signing UI execution gate."""
from __future__ import annotations

import argparse
from contextlib import nullcontext
from threading import Barrier
import copy
import hashlib
import json
import os
from pathlib import Path
import runpy
import sys
import tempfile
import threading
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
GATE = runpy.run_path(str(ROOT / "scripts/verify-signing-ui-gate.py"))
GateError = GATE["GateError"]


class SigningUiGateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        _, cls.cases = GATE["load_manifest"](ROOT / "scripts/signing-ui-cases.json")
        cls.case = cls.cases["ios-ordinary-completion"]
        cls.invocation = cls.case["invocations"][0]

    def setUp(self):
        self.identity = {"head": "1" * 40, "tree": "2" * 40,
                         "filesSha256": "3" * 64, "dirty": False}
        self.result = {
            "schema": "vizor.signing-ui-result.v1", "caseId": self.case["id"],
            "invocationId": self.invocation["id"], "platform": self.case["platform"],
            "flow": self.case["flow"], "testId": self.invocation["testId"],
            "source": copy.deepcopy(self.identity),
            "build": {"source": copy.deepcopy(self.identity), "appSha256": "4" * 64,
                      "testArtifactSha256": "5" * 64},
            "execution": {
                "phase": "ui-test", "selectedTestId": self.invocation["testId"],
                "result": "Passed", "counts": {
                    "total": 1, "executed": 1, "passed": 1, "failed": 0,
                    "skipped": 0, "notRun": 0, "expectedFailures": 0,
                },
            },
            "completion": {"preseededWallet": False, "observed": True, "label": self.invocation["completion"],
                           "evidenceSha256": "6" * 64, "installedArtifactsSha256": "8" * 64,
                           "nativeFinalHome": {
                               "source": "NativeBridge.signingRounds.hasOwner",
                               "witness": "post-done-home", "canonicalOwnerPresent": False,
                               "observations": 1, "unifiedOwnerPresent": False, "unifiedPassivePresent": False}},
            "originalPczt": {"required": True, "verified": True,
                             "verifier": "existing-original-pczt-verifier",
                             "receiptSha256": "7" * 64},
        }

    def assert_result_fails(self, mutate):
        result = copy.deepcopy(self.result)
        mutate(result)
        with self.assertRaises(GateError):
            GATE["validate_result"](result, self.case, self.invocation, self.identity)

    def ios_adapter_receipt(self, case, output=Path("/tmp/output")):
        return {
            "schema": "vizor.signing-ui-adapter-receipt.v1", "caseId": case["id"],
            "source": copy.deepcopy(self.identity), "manifestSha256": "8" * 64,
            "resourceManifestSha256": "9" * 64,
            "resourceOwner": "expected-owner", "runId": "run-id",
            "build": {
                "source": copy.deepcopy(self.identity), "command": ["xcodebuild"],
                "exitCode": 0, "startedNs": 1, "finishedNs": 2,
                "logSha256": "4" * 64, "appSha256": "5" * 64,
                "testArtifactSha256": "6" * 64, "xctestrunSha256": "7" * 64,
                "verifierSha256": "8" * 64,
                "signatures": {
                    "app": {"bundleSha256": "5" * 64, "verifySha256": "1" * 64,
                            "displaySha256": "2" * 64, "entitlements": {"state": "present", "plistSha256": "3" * 64,
                                "fileExtractionExitCode": 0, "fileExtractionLogSha256": "4" * 64}},
                    "uiRunner": {"bundleSha256": "6" * 64, "verifySha256": "1" * 64,
                                 "displaySha256": "2" * 64, "entitlements": {"state": "present", "plistSha256": "3" * 64,
                                "fileExtractionExitCode": 0, "fileExtractionLogSha256": "4" * 64}},
                    "uiTest": {"bundleSha256": "4" * 64, "verifySha256": "1" * 64,
                               "displaySha256": "2" * 64, "entitlements": {"state": "present", "plistSha256": "3" * 64,
                                "fileExtractionExitCode": 0, "fileExtractionLogSha256": "4" * 64}},
                },
            },
            "invocations": [{
                "id": item["id"], "nonce": "nonce", "command": ["xcodebuild"],
                "exitCode": 0, "startedNs": 3, "finishedNs": 4,
                "xctestrunSha256": "9" * 64, "testLogSha256": "a" * 64,
                "installedArtifactsSha256": "b" * 64,
                "resultPath": str((output / item["id"] / "result.json").absolute()),
                "resultSha256": "b" * 64,
            } for item in case["invocations"]],
        }

    def adapter_arguments(self, case):
        if case["platform"] == "ios":
            return ["--destination", "platform=iOS Simulator,id=01234567-89AB-CDEF-0123-456789ABCDEF",
                    "--resource-manifest", "/tmp/resources.json",
                    "--resource-owner", "expected-owner",
                    "--derived-data", "/tmp/derived"]
        return ["--resource-manifest", "/tmp/resources.json",
                "--resource-owner", "expected-owner",
                "--serial", "emulator-5582", "--avd", "owned-avd"]

    def test_manifest_has_eight_semantic_cases_and_ten_invocations(self):
        self.assertEqual(set(self.cases), GATE["CASE_IDS"])
        self.assertEqual(sum(len(case["invocations"]) for case in self.cases.values()), 10)
        for platform in ("android", "ios"):
            ids = {item["id"] for item in self.cases[f"{platform}-voting-completion"]["invocations"]}
            self.assertEqual(ids, {"voting-single", "voting-multi"})

    def test_android_apk_hash_reports_only_exit_and_safe_context_without_retry(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        target = ["adb", "-s", "private-serial"]
        remote = "/data/app/private-install/base.apk"
        package = android["TEST_PACKAGE"]
        for stderr, reason in (
            (b"adb: error: failed to stat remote object: No such file or directory", "missing file"),
            (b"private-serial: /private/path: Permission denied", "permission denied"),
            (b"device offline", "device offline"),
            (b"No space left on device", "no space"),
            (b"private-serial /private/path secret", "unclassified"),
            (b"", "no stderr"),
        ):
            with self.subTest(reason=reason), mock.patch("subprocess.run") as run:
                run.side_effect = [
                    argparse.Namespace(returncode=0, stdout="package:" + remote, stderr=""),
                    argparse.Namespace(returncode=17, stderr=stderr, stdout=b"private output"),
                ]
                with self.assertRaises(android["AdapterError"]) as failure:
                    android["installed_apk"](target, package, Path("private-output.apk"), "0" * 64)
                self.assertEqual(str(failure.exception),
                                 f"failed to hash installed artifact for {package} "
                                 f"(adb sha256sum exit 17, {reason})")
                self.assertEqual(run.call_count, 2)
                self.assertEqual(run.call_args.args[0], target + ["shell", "sha256sum", remote])

    def test_android_successful_apk_hash_still_requires_selected_digest(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        with tempfile.TemporaryDirectory() as temporary, mock.patch("subprocess.run") as run:
            dest = Path(temporary) / "installed.apk"
            dest.write_bytes(b"synthetic")
            hashed = hashlib.sha256(dest.read_bytes()).hexdigest().encode()
            run.side_effect = [
                argparse.Namespace(returncode=0, stdout="package:/data/app/sample/base.apk", stderr=""),
                argparse.Namespace(returncode=0, stdout=hashed + b"  /data/app/sample/base.apk\n", stderr=b""),
            ] * 2
            capture = android["installed_apk"]
            expected = hashlib.sha256(dest.read_bytes()).hexdigest()
            self.assertEqual(capture(["adb"], android["PACKAGE"], dest, expected)["sha256"], expected)
            with self.assertRaisesRegex(android["AdapterError"], "differs from selected artifact"):
                capture(["adb"], android["PACKAGE"], dest, "0" * 64)

    def test_android_install_names_real_package_manager_error(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        package = android["PACKAGE"]
        target = ["adb", "-s", "emulator-5584"]
        cases = (
            ("Performing Streamed Install\nadb: failed to install /tmp/app.apk: "
             "Failure [INSTALL_FAILED_VERSION_DOWNGRADE: Downgrade detected: "
             "Update version code 1 is older than current 2026102114]\n",
             "", "Failure [INSTALL_FAILED_VERSION_DOWNGRADE: Downgrade detected: "
                 "Update version code 1 is older than current 2026102114]"),
            ("", "adb: error: failed to install: INSTALL_FAILED_UPDATE_INCOMPATIBLE\n",
             "INSTALL_FAILED_UPDATE_INCOMPATIBLE"),
        )
        for stdout, stderr, expected in cases:
            with self.subTest(expected=expected), mock.patch("subprocess.run") as run:
                run.return_value = argparse.Namespace(returncode=1, stdout=stdout, stderr=stderr)
                with self.assertRaises(android["AdapterError"]) as failure:
                    android["install_e2e_package"](target, package, Path("app-e2e.apk"))
                self.assertEqual(
                    str(failure.exception),
                    f"failed to install {package} (adb install exit 1, {expected})",
                )
                self.assertNotIn("adb failed with exit", str(failure.exception))
                self.assertEqual(run.call_args.args[0],
                                 target + ["install", "-r", "app-e2e.apk"])
                self.assertTrue(run.call_args.kwargs["capture_output"])
                self.assertTrue(run.call_args.kwargs["text"])
                self.assertEqual(run.call_args.kwargs["timeout"], 180)

    def test_android_existing_e2e_install_is_removed_before_fresh_install(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        target = ["adb", "-s", "emulator-5584"]
        for initially_installed in (True, False):
            with self.subTest(initially_installed=initially_installed), \
                    tempfile.TemporaryDirectory() as temporary, \
                    mock.patch("subprocess.run") as run:
                events = []
                installed = {android["PACKAGE"]: initially_installed,
                             android["TEST_PACKAGE"]: initially_installed}

                def process(arguments, **kwargs):
                    arguments = [str(item) for item in arguments]
                    if arguments[3:6] == ["shell", "pm", "path"]:
                        package = arguments[6]
                        events.append(("pm-path", package))
                        if installed[package]:
                            return argparse.Namespace(
                                returncode=0, stdout="package:/data/app/old/base.apk\n", stderr="")
                        return argparse.Namespace(returncode=1, stdout="", stderr="")
                    events.append(("run", arguments))
                    if arguments[3] == "uninstall":
                        package = arguments[4]
                        self.assertTrue(installed[package])
                        installed[package] = False
                        return argparse.Namespace(returncode=0, stdout="Success\n", stderr="")
                    self.assertEqual(arguments[3:5], ["install", "-r"])
                    return argparse.Namespace(returncode=0, stdout="Success\n", stderr="")

                run.side_effect = process
                globals_ = android["install_build"].__globals__
                with mock.patch.dict(globals_, {
                    "verify_apk_package": lambda *_: None,
                    "matches_installation": lambda *_: False,
                    "digest": lambda path: "a" * 64 if str(path) == "/app.apk" else "b" * 64,
                    "installed_apk": lambda target, package, destination, sha: {
                        "package": package, "sha256": sha},
                }):
                    build, _ = android["install_build"](
                        target, Path("/aapt"), Path("/app.apk"), Path("/test.apk"),
                        Path(temporary),
                    )
                self.assertEqual(build,
                                 {"appSha256": "a" * 64, "testArtifactSha256": "b" * 64})
                expected = []
                if initially_installed:
                    for package in (android["TEST_PACKAGE"], android["PACKAGE"]):
                        expected.extend([
                            ("pm-path", package),
                            ("run", target + ["uninstall", package]),
                            ("pm-path", package),
                        ])
                else:
                    expected.extend([
                        ("pm-path", android["TEST_PACKAGE"]),
                        ("pm-path", android["PACKAGE"]),
                    ])
                expected.extend([
                    ("run", target + ["install", "-r", "/app.apk"]),
                    ("run", target + ["install", "-r", "/test.apk"]),
                ])
                self.assertEqual(events, expected)

    def test_android_package_paths_distinguishes_missing_from_device_errors(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        target = ["adb", "-s", "emulator-5584"]
        package = android["PACKAGE"]
        with mock.patch("subprocess.run") as run:
            run.return_value = argparse.Namespace(
                returncode=0, stdout="package:/data/app/sample/base.apk\n", stderr="")
            self.assertEqual(android["package_paths"](target, package),
                             ["package:/data/app/sample/base.apk"])
            self.assertEqual(run.call_args.args[0],
                             target + ["shell", "pm", "path", package])
        with mock.patch("subprocess.run") as run:
            run.return_value = argparse.Namespace(returncode=1, stdout="", stderr="")
            self.assertEqual(android["package_paths"](target, package), [])
        for code, stdout, stderr, expected in (
            (1, "", "adb: device offline\n", "adb: device offline"),
            (2, "", "", "adb pm path exit 2"),
            (0, "", "unexpected warning\n", "unexpected warning"),
            (1, "package:/unexpected/base.apk\n", "", "package:/unexpected/base.apk"),
        ):
            with self.subTest(code=code, stderr=stderr), mock.patch("subprocess.run") as run:
                run.return_value = argparse.Namespace(
                    returncode=code, stdout=stdout, stderr=stderr)
                with self.assertRaises(android["AdapterError"]) as failure:
                    android["package_paths"](target, package)
                self.assertIn(expected, str(failure.exception))

    def test_android_package_manager_waits_for_pm_path_before_first_case(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        target = ["adb", "-s", "emulator-5584"]
        sleeps = []
        calls = []
        responses = [
            android["AdapterError"]("device offline"), [],
            ["package:/system/framework/framework-res.apk"],
        ]

        def package_paths(source, package):
            calls.append((source, package))
            item = responses.pop(0)
            if isinstance(item, Exception):
                raise item
            return item

        with mock.patch.dict(android["wait_for_package_manager"].__globals__, {
            "package_paths": package_paths,
            "time": argparse.Namespace(sleep=sleeps.append),
        }):
            android["wait_for_package_manager"](target, attempts=5)
        self.assertEqual(calls, [(target, "android")] * 3)
        self.assertEqual(sleeps, [1, 1])

        sleeps = []
        with mock.patch.dict(android["wait_for_package_manager"].__globals__, {
            "package_paths": lambda *a: [],
            "time": argparse.Namespace(sleep=sleeps.append),
        }):
            with self.assertRaisesRegex(
                    android["AdapterError"], "did not answer pm path before the first case"):
                android["wait_for_package_manager"](target, attempts=3)
        self.assertEqual(sleeps, [1, 1])

    def test_android_run_case_waits_for_pm_path_before_preflight_or_install(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        events = []

        class PreflightReached(Exception):
            pass

        def preflight(*args, **kwargs):
            events.append("preflight")
            raise PreflightReached()

        def wait(source):
            events.append(("wait", source))

        with tempfile.TemporaryDirectory() as temporary:
            args = argparse.Namespace(
                case_id="android-ordinary-completion", output=Path(temporary) / "output",
                resource_manifest=Path("/resources.json"), resource_owner="owner",
                serial="emulator-5584", avd="owned-avd", prebuilt=Path("/preflight"),
                build_only=False,
            )
            with mock.patch.dict(android["run_case"].__globals__, {
                "load_resources": lambda *_: ({}, "0" * 64),
                "source_identity": lambda: {"dirty": False},
                "find_android_tools": lambda: (Path("/adb"), Path("/aapt")),
                "validate_owned_emulator": lambda *_: (["adb"], {"serial": "emulator-5584"}),
                "wait_for_package_manager": wait,
                "load_prebuilt": lambda *_: ({}, None, None),
                "install_build": lambda *_: ({}, {}),
                "CAPTURE_PREFLIGHT": {"preflight": preflight},
            }):
                with self.assertRaises(PreflightReached):
                    android["run_case"](args)
        self.assertEqual(events, [("wait", ["adb"]), "preflight"])

    def test_pq16_requires_dedicated_profiles_and_complete_screenshots(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        ios = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
        ios["validate_manifest_contract"]("ios-pq16-completion")
        invocation, = self.cases["android-pq16-completion"]["invocations"]
        command = android["instrumentation_command"]([], invocation["id"])
        self.assertEqual(command[command.index("signingRoundProfile") + 1], "pq16")
        self.assertEqual(android["EXPECTED_ROUNDS"]["pq16"], (("pq16", 0),))
        rows = [{
            "suggestedHumanReadableName": f"native-producer-pq16-signed-response-frame-{n:03d}_0_{'a' * 36}.png",
            "isAssociatedWithFailure": False, "deviceId": "owned",
        } for n in range(1, 143)]

        def select(records):
            return ios["response_rows"](records, "pq16", "signed-response", "owned")

        self.assertEqual(select(rows), rows)
        for invalid in (rows[:-1], rows[:-1] + rows[:1], rows + rows[:1]):
            with self.assertRaises(ios["AdapterError"]):
                select(invalid)

    def test_ios_verify_response_cycle_parallel_preserves_order_and_rejects_bad_frames(self):
        ios = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
        verify = ios["verify_response_cycle"]
        png_bytes = b"\x89PNG\r\n\x1a\n"
        expected_frames = [[8, 1, 16, 5, n, 0, 255] for n in range(1, 7)]

        def run_cycle(file_map, *, fail_index=None, override_frame=None,
                      reject_order=False, remove_index=None):
            with tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                exported = root / "att"
                output = root / "out"
                exported.mkdir()
                output.mkdir()
                rows = []
                for n, payload in enumerate(file_map, start=1):
                    name = f"frame-{n:03d}.png"
                    if n != remove_index:
                        (exported / name).write_bytes(png_bytes + bytes(payload))
                    rows.append({"exportedFileName": name})

                def fake_execute(arguments, *, timeout, stdout_path=None):
                    cmd = [str(part) for part in arguments]
                    if cmd[0] == "swiftc":
                        Path(cmd[cmd.index("-o") + 1]).write_text("binary")
                        return argparse.Namespace(returncode=0, stdout="", stderr="")
                    if cmd[-3].endswith("decode-qr-screenshot.swift") or Path(cmd[0]).name == "decode-qr-screenshot":
                        screenshot = Path(cmd[-2])
                        decoded = Path(cmd[-1])
                        idx = int(screenshot.stem.split("-")[1])
                        if idx == fail_index:
                            return argparse.Namespace(returncode=1, stdout="", stderr="bad qr")
                        # Finish later frames earlier to prove parallel output stays ordered.
                        time.sleep(max(0.0, (len(file_map) - idx) * 0.005))
                        frame = list(screenshot.read_bytes()[len(png_bytes):])
                        if override_frame and idx == override_frame[0]:
                            frame = override_frame[1]
                        decoded.write_text(json.dumps({
                            "synthetic": True,
                            "decoder": "stub",
                            "width": 100,
                            "height": 100,
                            "frames": [frame],
                        }))
                        return argparse.Namespace(returncode=0, stdout="", stderr="")
                    # Original-PCZT verifier stub
                    frames = json.loads(Path(cmd[-1]).read_text())
                    if reject_order and frames != expected_frames:
                        return argparse.Namespace(returncode=1, stdout="", stderr="swapped")
                    receipt = {
                        "case": "ordinary",
                        "roundIndex": 0,
                        "responseSha256": "a" * 64,
                        "childCount": 1,
                        "signatureCount": 1,
                    }
                    return argparse.Namespace(returncode=0, stdout=json.dumps(receipt), stderr="")

                with mock.patch.dict(verify.__globals__, {"execute": fake_execute}):
                    result = verify(rows, exported, output, "ordinary", 0,
                                    root / "verifier", 5)
                decoded_frames = json.loads((output / "decoded-frames.json").read_text())
                verification = json.loads(Path(result["path"]).read_text())
                return decoded_frames, verification

        import time
        decoded_frames, verification = run_cycle(expected_frames, reject_order=True)
        self.assertEqual(decoded_frames, expected_frames)
        self.assertEqual(len(verification["screenshots"]), len(expected_frames))
        self.assertEqual(
            [item["bytes"] for item in verification["screenshots"]],
            [len(png_bytes) + len(f) for f in expected_frames],
        )

        # Wrong frame: decoder failure and wrong frame kind must both fail.
        with self.assertRaises(ios["AdapterError"]):
            run_cycle(expected_frames, fail_index=3)
        with self.assertRaises(ios["AdapterError"]):
            run_cycle(expected_frames, override_frame=(2, [8, 1, 16, 4, 0]))

        # Missing frame: missing screenshot attachment must fail.
        with self.assertRaises(FileNotFoundError):
            run_cycle(expected_frames, remove_index=4)

        # Swapped frame: verifier receives the swapped order and rejects it.
        swapped = list(expected_frames)
        swapped[0], swapped[1] = swapped[1], swapped[0]
        with self.assertRaises(ios["AdapterError"]):
            run_cycle(swapped, reject_order=True)

    def test_android_pq16_requires_all_signatures_and_the_bound_response(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        verify = android["verify_original_pczt"]
        case = {"case": "pq16", "round": 0, "decodedResponseFrames": [],
                "acceptedFixtureResponseSha256": "a" * 64}
        receipt = {"case": "pq16", "roundIndex": 0, "childCount": 1,
                   "signatureCount": 16, "responseSha256": "a" * 64}

        def run(**changes):
            def verifier(command, *, stdout, **kwargs):
                self.assertEqual(command[-3:-1], ["pq16", "0"])
                stdout.write(json.dumps({**receipt, **changes}).encode())
                return argparse.Namespace(returncode=0)

            with mock.patch("subprocess.run", verifier), tempfile.TemporaryDirectory() as temporary:
                return verify([case], Path(temporary))[0]

        self.assertEqual(run(), [receipt])
        for invalid in ({"signatureCount": 15}, {"childCount": 16}, {"responseSha256": "b" * 64}):
            with self.assertRaises(android["AdapterError"]):
                run(**invalid)

    def test_pq16_cannot_be_replaced_by_an_ordinary_invocation(self):
        for platform in ("android", "ios"):
            manifest = json.loads(GATE["DEFAULT_MANIFEST"].read_text())
            case = next(c for c in manifest["cases"] if c["id"] == f"{platform}-pq16-completion")
            case["invocations"] = self.cases[f"{platform}-ordinary-completion"]["invocations"]
            with tempfile.TemporaryDirectory() as temporary:
                path = Path(temporary) / "cases.json"
                path.write_text(json.dumps(manifest))
                with self.assertRaises(GateError):
                    GATE["load_manifest"](path)

    def test_run_case_cli_delimiter_does_not_reach_the_fixed_adapter(self):
        observed = []

        def capture(args, case):
            command = GATE["adapter_command"](case, args.adapter_output, args.adapter_arguments)
            observed.append(command)

        arguments = [
            "verify-signing-ui-gate.py", "run-case", "--case", self.case["id"],
            "--adapter-output", "/tmp/unused-adapter", "--output", "/tmp/unused-receipts",
            "--", *self.adapter_arguments(self.case),
        ]
        with mock.patch.object(sys, "argv", arguments), mock.patch.dict(
            GATE["main"].__globals__, {"run_case": capture}
        ):
            self.assertEqual(GATE["main"](), 0)
        self.assertEqual(len(observed), 1)
        self.assertNotIn("--", observed[0])

    def exercise_preflight(self, directory, events, *, runner_exit=0, runner_artifact=True, overlap=None):
        configured = [
            {"id": case["id"], "adapterOutput": str(directory / case["id"]),
             "arguments": self.adapter_arguments(case)}
            for case in sorted(self.cases.values(), key=lambda case: case["id"])
        ]
        config = directory / "config.json"
        config.write_text(json.dumps({"schema": "vizor.signing-ui-run-config.v1", "cases": configured}))
        output = directory / "gate"

        def adapter_build(command):
            self.assertEqual(command[-1], "--build-only")
            target = Path(command[command.index("--output") + 1])
            events.append(("build", target.name))
            target.mkdir()
            log = target / "build.log"
            log.write_text("mock build")
            GATE["atomic_json"](target / "build-receipt.json", {
                "source": self.identity, "build": {
                    "exitCode": 0, "startedNs": 1, "finishedNs": 2,
                    "logSha256": GATE["digest"](log), "appSha256": "a" * 64, "testArtifactSha256": "b" * 64,
                },
            })
            return 0, 1, 2

        def native_build(command, **kwargs):
            self.assertEqual(command[:1], ["xcodebuild"])
            self.assertEqual(command[command.index("-scheme") + 1], "Runner")
            self.assertEqual(command[-1], "build-for-testing")
            events.append(("build", "RunnerTests"))
            if runner_artifact:
                derived = Path(command[command.index("-derivedDataPath") + 1])
                artifact = derived / "Build/Products/Debug-iphonesimulator/Runner.app/PlugIns/RunnerTests.xctest/RunnerTests"
                artifact.parent.mkdir(parents=True)
                artifact.write_bytes(b"native test executable")
            return mock.Mock(returncode=runner_exit)

        def run_case(args, case):
            self.assertEqual(args.prebuilt, output / "builds" / GATE["build_name"](case))
            if overlap:
                overlap(case)
            events.append(("runtime", case["id"]))

        args = argparse.Namespace(config=config, output=output, manifest=GATE["DEFAULT_MANIFEST"],
                                  parallel=overlap is not None)
        with mock.patch.dict(GATE["run_all"].__globals__, {
            "source_identity": lambda: self.identity, "run_command": adapter_build,
            "run_case": run_case, "evaluate": lambda *_: events.append(("evaluate", None)),
        }), mock.patch.object(GATE["subprocess"], "run", native_build):
            GATE["run_all"](args, self.cases)

    def test_run_all_builds_every_target_before_the_first_runtime_case(self):
        events = []
        with tempfile.TemporaryDirectory() as temporary:
            self.exercise_preflight(Path(temporary), events)
            preflight = GATE["bounded_json"](Path(temporary) / "gate/builds/preflight.json")
        builds = {("build", name) for name in ("android", "ios", "RunnerTests")}
        self.assertEqual(set(events[:3]), builds)
        self.assertLess(events.index(("build", "ios")), events.index(("build", "RunnerTests")))
        self.assertEqual(set(preflight["builds"].keys()), {"android", "ios", "RunnerTests"})
        self.assertEqual(events[3:], [("runtime", name) for name in sorted(self.cases)] + [("evaluate", None)])
        self.assertEqual({target for record in preflight["builds"].values() for target in record["targets"]},
                         {":app:assembleE2e", ":app:assembleE2eAndroidTest", "RunnerTests", "RunnerAppUITests"})

    def test_parallel_gate_preserves_device_order_and_propagates_failure(self):
        for fail in (False, True):
            events = []
            barrier = Barrier(2, timeout=5)

            def overlap(case):
                if case["flow"] == "batch":
                    barrier.wait()
                if fail and case["id"] == "android-ordinary-completion":
                    raise GateError("failed adapter")

            with self.subTest(fail=fail), tempfile.TemporaryDirectory() as temporary, mock.patch.object(
                runpy, "run_path", return_value={"parallel_bridge": lambda _: nullcontext()}
            ):
                if fail:
                    with self.assertRaisesRegex(GateError, "failed adapter"):
                        self.exercise_preflight(Path(temporary), events, overlap=overlap)
                    self.assertNotIn(("evaluate", None), events)
                else:
                    self.exercise_preflight(Path(temporary), events, overlap=overlap)
                    self.assertEqual(events[-1], ("evaluate", None))
                    for platform in ("android", "ios"):
                        self.assertEqual([name for phase, name in events if phase == "runtime"
                                          and name.startswith(platform)],
                                         sorted(k for k in self.cases if k.startswith(platform)))

    def test_collect_preflight_overlaps_android_with_sequential_ios_and_runner_tests(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "builds"
            configured = [
                {"id": case["id"], "adapterOutput": str(Path(temporary) / case["id"]),
                 "arguments": self.adapter_arguments(case)}
                for case in sorted(self.cases.values(), key=lambda case: case["id"])
            ]
            overlap = threading.Barrier(2, timeout=2)
            lock = threading.Lock()
            active_ios = []
            ios_collisions = []
            timeline = []

            def adapter_build(command):
                target = Path(command[command.index("--output") + 1])
                if target.name == "ios":
                    with lock:
                        if active_ios:
                            ios_collisions.append(("ios", list(active_ios)))
                        active_ios.append("ios")
                        timeline.append(("start", "ios"))
                else:
                    with lock:
                        timeline.append(("start", target.name))
                # Both android and ios must be in flight simultaneously to pass the barrier.
                overlap.wait()
                target.mkdir()
                log = target / "build.log"
                log.write_text("mock build")
                GATE["atomic_json"](target / "build-receipt.json", {
                    "source": self.identity, "build": {
                        "exitCode": 0, "startedNs": 1, "finishedNs": 2,
                        "logSha256": GATE["digest"](log), "appSha256": "a" * 64, "testArtifactSha256": "b" * 64,
                    },
                })
                with lock:
                    if target.name == "ios":
                        active_ios.remove("ios")
                    timeline.append(("end", target.name))
                return 0, 1, 2

            def native_build(command, **kwargs):
                with lock:
                    if active_ios:
                        ios_collisions.append(("RunnerTests", list(active_ios)))
                    active_ios.append("RunnerTests")
                    timeline.append(("start", "RunnerTests"))
                derived = Path(command[command.index("-derivedDataPath") + 1])
                artifact = derived / "Build/Products/Debug-iphonesimulator/Runner.app/PlugIns/RunnerTests.xctest/RunnerTests"
                artifact.parent.mkdir(parents=True)
                artifact.write_bytes(b"native test executable")
                with lock:
                    active_ios.remove("RunnerTests")
                    timeline.append(("end", "RunnerTests"))
                return mock.Mock(returncode=0)

            with mock.patch.dict(GATE["collect_preflight"].__globals__, {"run_command": adapter_build}), \
                    mock.patch.object(GATE["subprocess"], "run", native_build):
                GATE["collect_preflight"](directory, configured, self.cases, self.identity)

            self.assertEqual(ios_collisions, [])
            self.assertLess(timeline.index(("end", "ios")), timeline.index(("start", "RunnerTests")))
            preflight = GATE["bounded_json"](directory / "preflight.json")
            self.assertEqual(set(preflight["builds"].keys()), {"android", "ios", "RunnerTests"})

    def test_failed_or_unbuilt_later_target_stops_before_any_runtime(self):
        for options in ({"runner_exit": 1}, {"runner_artifact": False}):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as temporary:
                events = []
                with self.assertRaisesRegex(GateError, "required build failed for RunnerTests"):
                    self.exercise_preflight(Path(temporary), events, **options)
                self.assertEqual(len(events), 3)
                self.assertEqual(set(events), {("build", "android"), ("build", "ios"), ("build", "RunnerTests")})
                self.assertLess(events.index(("build", "ios")), events.index(("build", "RunnerTests")))
                self.assertTrue(all(phase == "build" for phase, _ in events))
                preflight = GATE["bounded_json"](Path(temporary) / "gate/builds/preflight.json")
                self.assertNotIn("receiptSha256", preflight["builds"]["RunnerTests"])

    def test_android_build_requires_both_gradle_targets_to_run(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        for outcome in (b"", b"> Task :app:assembleE2eAndroidTest SKIPPED\n"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as temporary:
                def build(command, *, stdout, **kwargs):
                    self.assertIn("--console=plain", command)
                    stdout.write(b"> Task :app:assembleE2e UP-TO-DATE\n" + outcome)
                    return mock.Mock(returncode=0)

                with mock.patch.object(android["subprocess"], "run", build):
                    with self.assertRaisesRegex(android["AdapterError"], "omitted or skipped :app:assembleE2eAndroidTest"):
                        android["run_build"](Path(temporary))

    def test_ios_preflight_install_is_removed_before_xctest_installs_the_fixture(self):
        ios = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
        events = []
        device = {"fixtureInstalled": False, "appearance": None, "keyboardChecked": False}

        class UiBoundaryReached(Exception):
            pass

        def preflight(*args, **kwargs):
            self.assertIsNone(kwargs["app"])
            self.assertTrue(kwargs["skip_app_container"])
            device.update(fixtureInstalled=False, appearance="light", keyboardChecked=True)
            events.append("preflight")

        def reset(*args):
            device["fixtureInstalled"] = False
            events.append("reset")

        def execute(*args, **kwargs):
            self.assertFalse(device["fixtureInstalled"], "XCTest must perform a fresh installation")
            self.assertEqual(device["appearance"], "light")
            self.assertTrue(device["keyboardChecked"])
            events.append("xctest")
            raise UiBoundaryReached()

        sha = "8" * 64
        build = {"source": self.identity, "command": ["build"], "exitCode": 0,
                 "verifierSha256": sha, "appSha256": sha,
                 "testArtifactSha256": sha, "xctestrunSha256": sha}
        built = {"app": Path("/built/Runner.app"), "manifest": Path("/built/tests.xctestrun"),
                 "appSha256": sha, "testArtifactSha256": sha, "xctestrunSha256": sha}
        with tempfile.TemporaryDirectory() as temporary:
            args = argparse.Namespace(
                case_id=self.case["id"], destination="owned-simulator",
                resource_manifest=Path("/resources.json"), resource_owner="owner",
                output=Path(temporary) / "output", derived_data=Path(temporary) / "derived",
                prebuilt=Path("/preflight"), build_only=False,
            )
            with mock.patch.dict(ios["run_case"].__globals__, {
                "validate_manifest_contract": lambda *_: None,
                "parse_destination": lambda *_: ("owned-simulator", sha),
                "source_identity": lambda: self.identity,
                "strict_json": lambda *_: {"source": self.identity, "build": build},
                "build_command": lambda *_: ["build"], "resolve_build": lambda *_: built,
                "digest": lambda *_: sha, "atomic_json": lambda *_: None,
                "packaged_fixture_contract": lambda *_: {}, "packaged_voting_reviews": lambda *_: {},
                "inject_manifest": lambda *_: sha, "test_command": lambda *_: ["xctest"],
                "reset_fixture_installation": reset,
                "verify_resource_manifest_unchanged": lambda *_: None,
                "CAPTURE_PREFLIGHT": {"preflight": preflight}, "execute": execute,
            }):
                with self.assertRaises(UiBoundaryReached):
                    ios["run_case"](args)
        self.assertEqual(events[-3:], ["preflight", "reset", "xctest"])

    def test_ios_batch_selects_two_independent_requests(self):
        batch = self.cases["ios-batch-completion"]
        self.assertIs(batch["implemented"], True)
        self.assertEqual(batch["invocations"][0]["id"], "independent")
        self.assertEqual(
            batch["invocations"][0]["testId"],
            "RunnerAppUITests/AppFlowUITests/testCanonicalSigningRoundIndependentRequests",
        )

    def test_independent_scans_require_both_handoffs_and_distinct_owners(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        ios = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
        cases = self.cases["android-batch-completion"]["invocations"]
        self.assertEqual([item["id"] for item in cases], ["independent"])
        self.assertEqual(android["PROFILES"]["independent"], "independent")
        _, leaf, profile, cycles = ios["CASES"]["ios-batch-completion"]["invocations"][0]
        self.assertTrue(self.cases["ios-batch-completion"]["invocations"][0]["testId"].endswith("/" + leaf))
        self.assertEqual([index for _, index, _ in cycles], [0, 1])
        records = [{"sourceHandle": str(i), "selectedHandle": str(i + 10)} for i in range(6)]
        validate = android["validate_unified_handoffs"]
        with mock.patch.dict(validate.__globals__, validate_synthetic_request_handoff=mock.Mock()) as scope:
            validate(records, "ordinary", [8, 8, 3, 29, 30])
            self.assertEqual([call.args[1] for call in scope["validate_synthetic_request_handoff"].call_args_list],
                             [8, 3, 8, 3, 29, 30])
            validate(records[:2], "independent", [8, 3])
            for invalid in (records[:1], [records[0], records[0]]):
                with self.assertRaises(android["AdapterError"]):
                    validate(invalid, "independent", [8, 3])

        authorization = {"rootRecordReadDelta": 2, "selectedPasscodePromptDelta": 1,
                         "syntheticOsAuthenticationPromptDelta": 0}
        signing = {"profile": profile, "preseededWallet": True, "scanCount": 2, "reviewCalls": 2, "approveCalls": 2,
                   "finishCalls": 2, "finalHome": self.result["completion"]["nativeFinalHome"],
                   "pairingSha256": "a" * 64,
                   "selectedAuthorizations": [authorization, authorization], "unifiedHandoffs": records[:2]}
        value = {"schema": "vault.ios-signing-round-app-e2e.v2", "network": "testnet",
                 "syntheticOnly": ios["SIGNING_SYNTHETIC_ONLY"], "signingRound": signing}
        validate = ios["validate_app_evidence"]
        with mock.patch.dict(validate.__globals__, validate_ios_request_handoff=mock.Mock()):
            validate(value, profile, [8, 3], "a" * 64)
            signing["unifiedHandoffs"] = records[:1]
            with self.assertRaises(ios["AdapterError"]):
                validate(value, profile, [8], "a" * 64)
            signing["unifiedHandoffs"] = [records[0], records[0]]
            with self.assertRaises(ios["AdapterError"]):
                validate(value, profile, [8, 3], "a" * 64)

    def test_ios_observed_pairing_digest_and_final_home_count_are_checked(self):
        ios = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
        validate = ios["validate_app_evidence"]
        signing = {
            "profile": "ordinary", "preseededWallet": False, "scanCount": 1, "reviewCalls": 1,
            "approveCalls": 1, "finishCalls": 1, "pairingSha256": "a" * 64,
            "finalHome": copy.deepcopy(self.result["completion"]["nativeFinalHome"]),
            "selectedAuthorizations": [{
                "rootRecordReadDelta": 2, "selectedPasscodePromptDelta": 1,
                "syntheticOsAuthenticationPromptDelta": 0,
            }],
            "unifiedHandoffs": [{"sourceHandle": "1", "selectedHandle": "2"}],
        }
        value = {"schema": "vault.ios-signing-round-app-e2e.v2", "network": "testnet",
                 "syntheticOnly": ios["SIGNING_SYNTHETIC_ONLY"], "signingRound": signing}
        with mock.patch.dict(validate.__globals__, validate_ios_request_handoff=mock.Mock()):
            validate(value, "ordinary", [8], "a" * 64)
            changed = copy.deepcopy(value)
            changed["signingRound"]["pairingSha256"] = "b" * 64
            with self.assertRaisesRegex(ios["AdapterError"], "pairing digest differs"):
                validate(changed, "ordinary", [8], "a" * 64)
            changed = copy.deepcopy(value)
            changed["signingRound"].pop("pairingSha256")
            with self.assertRaisesRegex(ios["AdapterError"], "pairing digest differs"):
                validate(changed, "ordinary", [8], "a" * 64)
            with self.assertRaisesRegex(ios["AdapterError"], "pairing digest differs"):
                validate(value, "ordinary", [8], "b" * 64)
            for observations in (0, 2, True, "1", None):
                changed = copy.deepcopy(value)
                changed["signingRound"]["finalHome"]["observations"] = observations
                with self.subTest(observations=observations), \
                        self.assertRaisesRegex(ios["AdapterError"], "owner-zero observation"):
                    validate(changed, "ordinary", [8], "a" * 64)

    def test_android_second_request_cancellation_observation_is_checked(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        validate = android["validate_second_request_cancellation"]
        observed = {
            "selectedPayloadReadsBefore": 1,
            "selectedPayloadReadsAfter": 1,
            "selectedPayloadReadDelta": 0,
            "backActionReturned": True,
            "ownerPhaseAfterBack": "REVIEW",
            "selectedPayloadReadsAfterBack": 1,
            "selectedPayloadReadsAfterCancel": 1,
            "requestOwnersAfterCancel": 0,
        }
        validate(observed, "ordinary")
        for invocation in ("independent", "pq16", "voting-single", "voting-multi"):
            validate(None, invocation)
            with self.assertRaises(android["AdapterError"]):
                validate(observed, invocation)
        for field, value in (
            ("selectedPayloadReadsBefore", 0), ("selectedPayloadReadsBefore", 2),
            ("selectedPayloadReadsBefore", True), ("selectedPayloadReadsAfter", 0),
            ("selectedPayloadReadsAfter", 2), ("selectedPayloadReadDelta", 1),
            ("backActionReturned", False), ("backActionReturned", 1),
            ("backActionReturned", None),
            ("ownerPhaseAfterBack", "none"), ("ownerPhaseAfterBack", "RESPONSE"),
            ("selectedPayloadReadsAfterBack", 2), ("selectedPayloadReadsAfterBack", True),
            ("selectedPayloadReadsAfterCancel", 2), ("selectedPayloadReadsAfterCancel", True),
            ("requestOwnersAfterCancel", 1), ("requestOwnersAfterCancel", False),
        ):
            changed = copy.deepcopy(observed)
            changed[field] = value
            with self.subTest(field=field, value=value), \
                    self.assertRaises(android["AdapterError"]):
                validate(changed, "ordinary")
        for mutated in (
            None,
            *({key: value for key, value in observed.items() if key != missing}
              for missing in observed),
            {**observed, "extra": 0},
        ):
            with self.subTest(mutated=mutated), self.assertRaises(android["AdapterError"]):
                validate(mutated, "ordinary")

    def test_ordinary_requires_cold_restore_and_only_selected_profiles_can_seed(self):
        android = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
        for invocation in ("ordinary", "independent", "pq16", "voting-single", "voting-multi"):
            argv = android["instrumentation_command"](["adb"], invocation)
            self.assertEqual("preseededWallet" in argv, invocation != "ordinary")
        result = copy.deepcopy(self.result)
        result["completion"]["preseededWallet"] = True
        with self.assertRaises(GateError):
            GATE["validate_result"](result, self.case, self.invocation, self.identity)

    def test_valid_exact_result_passes(self):
        GATE["validate_result"](self.result, self.case, self.invocation, self.identity)

    def test_wrong_source_and_build_binding_fail(self):
        self.assert_result_fails(lambda result: result["source"].update(head="8" * 40))
        self.assert_result_fails(lambda result: result["build"]["source"].update(tree="9" * 40))

    def test_wrong_id_and_build_only_result_fail(self):
        self.assert_result_fails(lambda result: result.update(invocationId="other"))
        self.assert_result_fails(lambda result: result["execution"].update(selectedTestId="RunnerTests/meta"))
        self.assert_result_fails(lambda result: result["execution"].update(phase="build"))

    def test_missing_skipped_not_run_and_failed_stats_fail(self):
        for field in ("skipped", "notRun", "failed"):
            def mutate(result, field=field):
                result["execution"]["counts"].update({field: 1, "passed": 0})
            self.assert_result_fails(mutate)
        self.assert_result_fails(lambda result: result["execution"]["counts"].update(total=0, executed=0, passed=0))
        self.assert_result_fails(lambda result: result["execution"].update(result="Failed"))

    def test_expected_failure_completion_and_pczt_fail_closed(self):
        self.assert_result_fails(lambda result: result["execution"]["counts"].update(expectedFailures=1, passed=0))
        self.assert_result_fails(lambda result: result["completion"].update(observed=False))
        self.assert_result_fails(lambda result: result["originalPczt"].update(verified=False))

    def test_ios_completion_rejects_missing_retained_or_noncanonical_owner_evidence(self):
        self.assert_result_fails(lambda result: result["completion"].pop("nativeFinalHome"))
        for key, values in {"canonicalOwnerPresent": [True, 0, "false", None],
                            "unifiedOwnerPresent": [True, 0, "false", None],
                            "unifiedPassivePresent": [True, 0, "false", None],
                            "witness": ["setup"], "source": ["sharedSpends.hasOwner"],
                            "observations": [0, 2, True]}.items():
            for value in values:
                self.assert_result_fails(
                    lambda result, key=key, value=value:
                    result["completion"]["nativeFinalHome"].update({key: value}))

    def test_command_is_the_fixed_repository_adapter(self):
        command = GATE["adapter_command"](
            self.case, Path("/tmp/ios-output"), self.adapter_arguments(self.case))
        self.assertEqual(command[1], str(ROOT / "scripts/signing-ui-ios.py"))
        self.assertEqual(command[2:6], ["--case-id", self.case["id"],
                                       "--output", "/tmp/ios-output"])

    def test_run_arguments_cannot_override_or_nest_adapter_execution(self):
        for arguments in (["--case-id", "other"], ["--case-id=other"],
                          ["--output", "/tmp/other"], ["--output=/tmp/other"],
                          ["--", "echo", "Passed"]):
            with self.assertRaises(GateError):
                GATE["adapter_command"](
                    self.case, Path("/tmp/output"),
                    self.adapter_arguments(self.case) + arguments)

    def test_nonzero_build_and_test_execution_records_fail(self):
        for label in ("build", "test"):
            with self.assertRaises(GateError):
                GATE["validate_execution_record"](
                    {"exitCode": 1, "startedNs": 1, "finishedNs": 2}, label)

    def test_signature_entitlements_require_explicit_observed_absence(self):
        case = self.cases["ios-ordinary-completion"]
        receipt = self.ios_adapter_receipt(case)
        entitlements = {"state": "absent", "fileExtractionExitCode": 0,
                        "fileExtractionLogSha256": "1" * 64, "stdoutExtractionExitCode": 0,
                        "stdoutSha256": hashlib.sha256(b"").hexdigest(), "stdoutLogSha256": "2" * 64}
        receipt["build"]["signatures"]["app"]["entitlements"] = entitlements
        GATE["validate_adapter_receipt"](receipt, case, self.identity, Path("/tmp/output"))
        for key, bad in (("state", "unknown"), ("stdoutSha256", "3" * 64),
                         ("fileExtractionExitCode", 1), ("stdoutExtractionExitCode", False)):
            changed = copy.deepcopy(receipt)
            changed["build"]["signatures"]["app"]["entitlements"][key] = bad
            with self.subTest(key=key), self.assertRaises(GateError):
                GATE["validate_adapter_receipt"](changed, case, self.identity, Path("/tmp/output"))
        changed = copy.deepcopy(receipt)
        changed["build"]["signatures"]["app"]["entitlements"].pop("stdoutExtractionExitCode")
        with self.assertRaises(GateError):
            GATE["validate_adapter_receipt"](changed, case, self.identity, Path("/tmp/output"))

    def test_receipt_rejects_missing_second_voting_invocation(self):
        case = self.cases["ios-voting-completion"]
        adapter_receipt = self.ios_adapter_receipt(case)
        receipt = {
            "schema": "vizor.signing-ui-execution-receipt.v1", "caseId": case["id"],
            "source": self.identity, "manifestSha256": "8" * 64,
            "adapter": {
                "command": GATE["adapter_command"](
                    case, Path("/tmp/output"), self.adapter_arguments(case)),
                "exitCode": 0, "startedNs": 1, "finishedNs": 2,
                "receiptSha256": hashlib.sha256(GATE["canonical"](adapter_receipt)).hexdigest(),
                "receipt": adapter_receipt,
            },
            "invocations": [],
        }
        with self.assertRaises(GateError):
            GATE["validate_receipt"](receipt, case, "8" * 64, self.identity)

    def test_adapter_receipt_rejects_wrong_source_and_missing_invocation(self):
        case = self.cases["ios-voting-completion"]
        receipt = self.ios_adapter_receipt(case)
        GATE["validate_adapter_receipt"](receipt, case, self.identity, Path("/tmp/output"))
        wrong = copy.deepcopy(receipt)
        wrong["source"]["head"] = "9" * 40
        with self.assertRaises(GateError):
            GATE["validate_adapter_receipt"](
                wrong, case, self.identity, Path("/tmp/output"))
        receipt["invocations"].pop()
        with self.assertRaises(GateError):
            GATE["validate_adapter_receipt"](
                receipt, case, self.identity, Path("/tmp/output"))

    def test_run_config_requires_exactly_eight_distinct_cases(self):
        configured = [
            {"id": case_id, "adapterOutput": f"/tmp/{case_id}",
             "arguments": self.adapter_arguments(self.cases[case_id])}
            for case_id in sorted(self.cases)
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "config.json"
            path.write_text(json.dumps({"schema": "vizor.signing-ui-run-config.v1",
                                        "cases": configured}))
            self.assertEqual(len(GATE["load_run_config"](path, self.cases)), 8)
            configured.pop()
            path.write_text(json.dumps({"schema": "vizor.signing-ui-run-config.v1",
                                        "cases": configured}))
            with self.assertRaises(GateError):
                GATE["load_run_config"](path, self.cases)

    def test_manifest_rejects_a_missing_case(self):
        manifest = json.loads((ROOT / "scripts/signing-ui-cases.json").read_text())
        manifest["cases"].pop()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "manifest.json"
            path.write_text(json.dumps(manifest))
            with self.assertRaises(GateError):
                GATE["load_manifest"](path)

    def test_signing_verifier_uses_same_target_on_both_platforms(self):
        for setting, target in (("", ROOT / "target"), ("artifacts/cargo", ROOT / "artifacts/cargo"),
                                ("/tmp/isolated-cargo", Path("/tmp/isolated-cargo"))):
            with self.subTest(setting=setting), mock.patch.dict(os.environ, {"CARGO_TARGET_DIR": setting}):
                for platform in ("ios", "android"):
                    adapter = runpy.run_path(str(ROOT / f"scripts/signing-ui-{platform}.py"))
                    self.assertEqual(adapter["VERIFIER"], target / "debug/verify_signing_round_app_response")

    def test_ios_prebuilt_command_matches_accepts_other_simulator_uuid_only(self):
        ios = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
        dest_a = "platform=iOS Simulator,id=8CC0263E-C675-41E1-94C9-4C6FD1AA4277"
        dest_b = "platform=iOS Simulator,id=4D6E641D-9432-4166-9E7B-BF0C38C748BB"
        derived = Path("/private/tmp/shared-dd")
        cmd_a = ios["build_command"](dest_a, derived)
        self.assertTrue(ios["prebuilt_command_matches"](cmd_a, dest_a, derived))
        self.assertTrue(ios["prebuilt_command_matches"](cmd_a, dest_b, derived))
        # Different derived data path must be rejected.
        self.assertFalse(ios["prebuilt_command_matches"](cmd_a, dest_b, Path("/private/tmp/other-dd")))
        # Changed signing or extra build arg must be rejected.
        unsigned = [item.replace("CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_ALLOWED=NO") for item in cmd_a]
        self.assertFalse(ios["prebuilt_command_matches"](unsigned, dest_b, derived))
        self.assertFalse(ios["prebuilt_command_matches"](cmd_a + ["-jobs", "4"], dest_b, derived))
        # Non-UUID destination must be rejected.
        generic = ios["build_command"]("generic/platform=iOS Simulator", derived)
        self.assertFalse(ios["prebuilt_command_matches"](generic, dest_b, derived))


if __name__ == "__main__":
    unittest.main()
