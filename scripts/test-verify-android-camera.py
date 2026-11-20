#!/usr/bin/env python3
"""Pure-Python tests for the Android virtual-scene camera verifier."""

import copy
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest import mock


SCRIPT = Path(__file__).with_name("verify-android-camera.py")
SPEC = importlib.util.spec_from_file_location("verify_android_camera", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
camera = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(camera)
camera.ROOT.joinpath("artifacts").mkdir(exist_ok=True)


class CameraInputTests(unittest.TestCase):
    def scene_resources(self, root):
        sdk = root / "sdk"
        posters = sdk / "emulator/resources/Toren1BD.posters"
        posters.parent.mkdir(parents=True)
        posters.write_text(
            "poster wall\nsize 2 2\nposition -0.807 0.320 5.316\nrotation 0 -150 0\ndefault poster.png\n\n"
            "poster table\nsize 1 1\nposition -2.205 -0.077 3.949\nrotation -90 0 120\n"
        )
        return sdk, posters

    def test_fixed_pose_records_exact_macro_and_owned_console(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            sdk, _ = self.scene_resources(root)
            target = [Path("/sdk/platform-tools/adb"), "-s", "emulator-5580"]

            def execute(_command, *, stage, **_options):
                return {
                    "pose console inspection": "'play <filename>': start playing back the macro\nOK\n",
                    "instrumentation ownership inspection": "no active test runners\n",
                    "fixed camera positioning": "OK\n",
                }[stage]

            with mock.patch.object(camera, "OUTPUT", root), mock.patch.object(
                camera, "run", side_effect=execute
            ) as run, mock.patch.object(camera.time, "sleep"):
                evidence = camera.position_virtual_scene(target, sdk, [])
            self.assertEqual(evidence["bytes"], 114)
            self.assertEqual(evidence["sha256"], "c3768ba3d9430af1ce010d6315a7174f4ce98d186746ada59c75d96789b7b927")
            self.assertEqual((root / "wall-camera-pose.macro").read_bytes(), camera.SCENE_POSE)
            self.assertEqual(
                run.call_args_list[-1].args[0],
                [*target, "emu", "automation", "play", str((root / "wall-camera-pose.macro").resolve())],
            )

    def test_changed_scene_geometry_is_rejected_before_console_or_output(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            sdk, posters = self.scene_resources(root)
            posters.write_text(posters.read_text().replace("size 2 2", "size 3 3"))
            with mock.patch.object(camera, "OUTPUT", root), mock.patch.object(camera, "run") as run:
                with self.assertRaisesRegex(RuntimeError, "geometry differs"):
                    camera.position_virtual_scene(["adb", "-s", "emulator-5580"], sdk, [])
            run.assert_not_called()
            self.assertFalse((root / "wall-camera-pose.macro").exists())

    def test_unknown_pose_console_is_rejected_before_output(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            sdk, _ = self.scene_resources(root)
            with mock.patch.object(camera, "OUTPUT", root), mock.patch.object(camera, "run", return_value="OK") as run:
                with self.assertRaisesRegex(RuntimeError, "pose playback command"):
                    camera.position_virtual_scene(["adb", "-s", "emulator-5580"], sdk, [])
            self.assertEqual(run.call_count, 1)
            self.assertFalse((root / "wall-camera-pose.macro").exists())

    def test_existing_instrumentation_is_rejected_before_pose_write(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            sdk, _ = self.scene_resources(root)
            answers = ["'play <filename>': start playback\nOK\n", "Active instrumentation:\n"]
            with mock.patch.object(camera, "OUTPUT", root), mock.patch.object(camera, "run", side_effect=answers) as run:
                with self.assertRaisesRegex(RuntimeError, "Existing instrumentation"):
                    camera.position_virtual_scene(["adb", "-s", "emulator-5580"], sdk, [])
            self.assertEqual(run.call_count, 2)
            self.assertFalse((root / "wall-camera-pose.macro").exists())

    def test_pgm_conversion_produces_bounded_grayscale_png(self):
        pgm = b"P5\n3 3\n255\n" + bytes([0, 255, 0, 255, 0, 255, 0, 255, 0])
        png, width, height = camera.png_from_pgm(pgm)
        self.assertEqual((width, height), (3, 3))
        self.assertEqual(camera.png_dimensions(png), (3, 3))
        self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))

    def test_malformed_or_nonbinary_pgm_is_rejected(self):
        for value in (
            b"P2\n1 1\n255\n0",
            b"P5\n2 1\n255\n\x00\xff",
            b"P5\n1 1\n255\n\x01",
            b"P5\n1 1\n255\n",
        ):
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                camera.png_from_pgm(value)

    def test_special_and_linked_inputs_are_rejected_without_reading(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            regular = root / "regular.png"
            regular.write_bytes(b"public")
            symlink = root / "symlink.png"
            symlink.symlink_to(regular)
            hardlink = root / "hardlink.png"
            os.link(regular, hardlink)
            fifo = root / "fifo.png"
            os.mkfifo(fifo)
            for candidate in (symlink, hardlink, fifo):
                with self.subTest(candidate=candidate), self.assertRaises(RuntimeError):
                    camera.file_identity(candidate, 1024)

    def test_virtual_scene_uses_exact_owned_serial_and_absolute_png(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            image = Path(temporary) / "frame.png"
            image.write_bytes(b"public synthetic png")
            identity = camera.file_identity(image, 1024)[0]
            target = [Path("/sdk/platform-tools/adb"), "-s", "emulator-5580"]
            with mock.patch.object(camera, "run", return_value="OK") as execute, mock.patch.object(
                camera.time, "sleep"
            ):
                camera.present_image(target, image, identity)
            self.assertEqual(
                execute.call_args.args[0],
                [
                    *target,
                    "emu",
                    "virtualscene-image",
                    "wall",
                    str(image.resolve()),
                ],
            )

    def test_virtual_scene_console_support_is_checked_exactly(self):
        target = [Path("/sdk/platform-tools/adb"), "-s", "emulator-5580"]
        supported = (
            "Usage: virtualscene-image <wall|table> [path-to-image]\n"
            "If path-to-image is void, restore default image.\nOK\n"
        )
        with mock.patch.object(camera, "run", return_value=supported) as execute:
            digest = camera.verify_virtual_scene_console(target)
        self.assertEqual(digest, camera.hashlib.sha256(supported.encode()).hexdigest())
        self.assertEqual(execute.call_args.args[0], [*target, "emu", "help", "virtualscene-image"])

        with mock.patch.object(camera, "run", return_value="unknown command\nKO\n"), self.assertRaisesRegex(
            RuntimeError, "does not expose"
        ):
            camera.verify_virtual_scene_console(target)

    def test_wall_is_primed_with_public_prefix_and_withholds_final_fragment(self):
        paths = [Path("prefix.png"), Path("final.png")]
        records = [{"sha256": "11" * 32}, {"sha256": "22" * 32}]
        with mock.patch.object(camera, "present_image") as present:
            selected = camera.prime_incomplete_wall(["adb", "-s", "emulator-5580"], paths, records)
        self.assertEqual(selected, records[0]["sha256"])
        present.assert_called_once_with(["adb", "-s", "emulator-5580"], paths[0], records[0])

    def test_gradle_build_is_offline_with_strict_dependency_verification(self):
        expected = [
            "./gradlew",
            "--offline",
            "--dependency-verification",
            "strict",
            "-PvaultNativeE2e=true",
            "assembleE2e",
            "assembleE2eAndroidTest",
        ]
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            log = Path(temporary) / "build.log"

            def completed(command, **options):
                options["stdout"].write("mock Gradle task state\n")
                self.assertEqual(command, expected)
                self.assertEqual(options["cwd"], camera.ROOT / "app/android")
                return types.SimpleNamespace(returncode=0)

            with mock.patch.object(camera.subprocess, "run", side_effect=completed) as execute:
                camera.run_gradle_build(log)
            execute.assert_called_once()
            self.assertEqual(log.read_text(), "mock Gradle task state\n")

    def test_wrong_png_is_independently_decoded_to_manifest_address(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            generated = root / "generated"
            generated.mkdir()
            png = camera.png_from_pgm(b"P5\n1 1\n255\n\x00")[0]
            (generated / "frame-000.png").write_bytes(png)
            manifest = {
                "schema": "vault.receive-qr-decoded.v1",
                "syntheticOnly": True,
                "cases": [{"address": "utest1public"}],
            }
            (generated / "receive-qr-decoded.json").write_text(json.dumps(manifest))

            def decode(_command, **_options):
                (root / "decoded" / "decoded-frames.json").write_text(
                    json.dumps(
                        {
                            "synthetic": True,
                            "decoder": "macOS Vision QR software raster",
                            "frames": ["utest1public"],
                        }
                    )
                )
                return "decoded"

            with mock.patch.object(camera, "run", side_effect=decode):
                _, record = camera.prepare_wrong_png(generated, root / "decoded")
            self.assertEqual(record["sourceValueSha256"], camera.hashlib.sha256(b"utest1public").hexdigest())

            def wrong_decode(_command, **_options):
                (root / "decoded" / "decoded-frames.json").write_text(
                    json.dumps(
                        {
                            "synthetic": True,
                            "decoder": "macOS Vision QR software raster",
                            "frames": ["different"],
                        }
                    )
                )
                return "decoded"

            with mock.patch.object(camera, "run", side_effect=wrong_decode), self.assertRaisesRegex(
                RuntimeError, "exact public address"
            ):
                camera.prepare_wrong_png(generated, root / "decoded")

    def test_mutable_build_log_and_output_directory_reject_aliases(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            protected = root / "selected.apk"
            protected.write_bytes(b"public")
            hardlink = root / "build.log"
            os.link(protected, hardlink)
            with self.assertRaisesRegex(RuntimeError, "aliases a protected input"):
                camera.prepare_mutable_file(hardlink, [protected], "build log")
            self.assertEqual(protected.read_bytes(), b"public")

            outside = root / "outside"
            outside.mkdir()
            linked_directory = root / "request-png"
            linked_directory.symlink_to(outside, target_is_directory=True)
            with self.assertRaisesRegex(RuntimeError, "symbolic link"):
                camera.prepare_output_directory(linked_directory, [protected], "request PNG output")
            self.assertEqual(list(outside.iterdir()), [])

            prior_output = root / "prior-request-png"
            prior_output.mkdir()
            os.link(protected, prior_output / "frame-000.png")
            with self.assertRaisesRegex(RuntimeError, "unsafe prior output"):
                camera.prepare_output_directory(prior_output, [protected], "request PNG output")
            self.assertEqual(protected.read_bytes(), b"public")

    def test_installed_fragment_mismatch_fails_before_png_generation(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            generated = root / "generated"
            generated.mkdir()
            source = (camera.ROOT / "fixtures/native-vault/request-frames.json").read_bytes()
            (generated / "frames.json").write_bytes(source)
            installed = json.loads(source)
            installed["frames"][0] = installed["frames"][0] + "a"

            with self.assertRaisesRegex(RuntimeError, "fragments differ"):
                camera.prepare_request_pngs(generated, installed, root / "output")
            self.assertFalse((root / "output").exists())


class CameraReportTests(unittest.TestCase):
    @staticmethod
    def camera_x_runtime():
        frame_count = len(json.loads(
            (camera.ROOT / "fixtures/native-vault/request-frames.json").read_text()
        )["frames"])
        names = [
            ("cameraXOpen", "OPEN"),
            ("cameraXPreviewStreaming", "STREAMING"),
            ("cameraXClosing", "CLOSING"),
            ("captureRecordUnbound", None),
            ("cameraXClosed", "CLOSED"),
            ("captureRecordCameraClosed", None),
            ("captureRecordAppWorkDrained", None),
            ("presentationHostReleased", None),
            ("captureRecordPresentationReleased", None),
        ]
        return {
            "schema": "vizor.sm25.production-camera-x-transfer.v1",
            "provenance": "production-camera-x",
            "syntheticCameraEvidence": False,
            "available": True,
            "productionViewClass": "com.keplr.vizor.vault.QrCameraView",
            "viewCount": 1,
            "sourcePurpose": "UNIFIED",
            "sourceHandle": "1" * 64,
            "sourceToken": 7,
            "sourceViewId": 11,
            "sourceGeneration": 0,
            "selectedHandle": "2" * 64,
            "selectedPurpose": "SHARED_SPEND",
            "selectedToken": 7,
            "selectedViewId": 11,
            "selectedGeneration": 0,
            "samePhysicalCapture": True,
            "consumerEpoch": 2,
            "cameraXEvents": [
                {"ordinal": index, "name": name, "detail": detail}
                for index, (name, detail) in enumerate(names, start=1)
            ],
            "captureDebts": {
                "STARTUP": 0, "WORKER": 0, "NATIVE": 0, "MAIN": 0, "IMAGE": 0,
            },
            "selectedMailboxStatus": "retired",
            "selectedMailboxRevision": frame_count,
            "selectedMailboxPhase": "scanReady",
            "selectedMailboxConsumed": True,
            "selectedMailboxRetired": True,
            "admissionActive": False,
            "unboundObserved": True,
            "cameraClosedObserved": True,
            "channelRetired": True,
            "captureUseClosed": True,
            "appWorkDrained": True,
            "closedAndDrained": True,
            "presentationReleased": True,
            "providerBound": False,
            "previewBound": False,
            "analysisBound": False,
            "hostChildCount": 0,
            "streamState": "IDLE",
        }

    @classmethod
    def camera_path_report(cls):
        manifest = json.loads((camera.ROOT / "fixtures/native-vault/manifest.json").read_text())
        return {
            "schema": "vault.android-camera-path.v2",
            "syntheticOnly": [
                "vault custody", "authentication", "presented QR fixture pixels",
            ],
            "productionFactorySelected": True,
            "productionViewCount": 1,
            "injectedRequestCaptures": 0,
            "cameraXRuntime": cls.camera_x_runtime(),
            "addressCameraXCoverage": False,
            "requestDigest": manifest["request_digest"],
            "reviewHash": manifest["review_hash"],
            "effectHash": manifest["effect_hash"],
            "reviewFixtureSha256": camera.hashlib.sha256(
                (camera.ROOT / "fixtures/native-vault/review.json").read_bytes()
            ).hexdigest(),
            "frozenAfterLateFrames": True,
            "discardedToLockedHome": True,
            "reviewOwnerAbsent": True,
            "nativeIdle": True,
        }

    def camera_diagnostic_raw(self):
        png = camera.png_from_pgm(b"P5\n1 1\n255\n\x00")[0]
        diagnostic = {
            "schema": "vault.android-camera-diagnostic.v2",
            "previewAvailable": True,
            "decodedFragmentObserved": False,
            "decodedFixtureIndex": -1,
            "fixtureFragmentCount": 6,
            "cameraClosed": False,
            "cameraAnalyzing": False,
            "runtime": {
                "startRequested": True,
                "admissionActive": True,
                "providerBound": True,
                "previewBound": True,
                "analysisBound": True,
                "cameraState": "OPEN",
                "streamState": "STREAMING",
                "lifecycleState": "RESUMED",
                "viewAttached": True,
                "viewShown": True,
                "viewWidth": 300,
                "viewHeight": 300,
                "viewVisibility": 0,
                "windowVisibility": 0,
                "childType": "SurfaceView",
            },
            "previewWidth": 1,
            "previewHeight": 1,
            "previewPngSha256": camera.hashlib.sha256(png).hexdigest(),
        }
        encoded = camera.base64.b64encode(png).decode()
        return (
            f"INSTRUMENTATION_STATUS: cameraPreviewPngPart=0/1:{encoded}\n"
            f"INSTRUMENTATION_STATUS: cameraDiagnostic={json.dumps(diagnostic, separators=(',', ':'))}\n"
        ), diagnostic, png

    def test_camera_diagnostic_reconstructs_exact_bounded_preview(self):
        raw, expected, png = self.camera_diagnostic_raw()
        diagnostic, reconstructed = camera.parse_camera_diagnostic(raw, required=True)
        self.assertEqual(diagnostic, expected)
        self.assertEqual(reconstructed, png)

    def test_camera_runtime_diagnostic_rejects_unbounded_or_private_values(self):
        _, expected, _ = self.camera_diagnostic_raw()
        for field, invalid in (
            ("cameraState", "private-payload"),
            ("viewWidth", -1),
            ("viewHeight", 16385),
            ("startRequested", 1),
            ("childType", "UnboundedClassName"),
        ):
            value = json.loads(json.dumps(expected))
            value["runtime"][field] = invalid
            raw = "INSTRUMENTATION_STATUS: cameraDiagnostic=" + json.dumps(value) + "\n"
            with self.subTest(field=field), self.assertRaisesRegex(RuntimeError, "runtime diagnostic"):
                camera.parse_camera_diagnostic(raw, required=True)

    def test_failed_driver_output_and_public_preview_are_preserved(self):
        raw, expected, png = self.camera_diagnostic_raw()
        driver = mock.Mock()
        driver.abort.return_value = raw
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            diagnostic = camera.preserve_driver_failure(
                driver,
                root / "instrumentation-failure.txt",
                root / "camera-preview.png",
            )
            self.assertEqual(diagnostic, expected)
            self.assertEqual((root / "instrumentation-failure.txt").read_text(), raw)
            self.assertEqual((root / "camera-preview.png").read_bytes(), png)

    def test_driver_reads_all_buffered_stage_lines_from_one_selector_event(self):
        command = [
            sys.executable,
            "-c",
            (
                "import sys,time; "
                "sys.stdout.write('INSTRUMENTATION_STATUS: cameraStage=first\\n'"
                "+'INSTRUMENTATION_STATUS: cameraStage=second\\n'); "
                "sys.stdout.flush(); time.sleep(0.5)"
            ),
        ]
        driver = camera.InstrumentationDriver(command)
        try:
            driver.wait_stage("second", 0.25)
            self.assertEqual(driver.stages, ["first", "second"])
        finally:
            retained = driver.abort()
        self.assertIn("cameraStage=first", retained)
        self.assertIn("cameraStage=second", retained)

    def test_driver_bounds_output_that_remains_after_process_exit(self):
        driver = camera.InstrumentationDriver(
            [sys.executable, "-c", "import sys; sys.stdout.buffer.write(b'x'*(300*1024)); sys.stdout.flush()"]
        )
        try:
            with self.assertRaisesRegex(RuntimeError, "exceeded its bound"):
                driver.finish(2)
        finally:
            driver.abort()

    def test_review_stage_before_final_fragment_fails_negative_phase(self):
        driver = object.__new__(camera.InstrumentationDriver)
        driver.stages = []
        driver.process = mock.Mock()
        driver.process.poll.return_value = None

        def read(_timeout):
            driver.stages.append("review_ready")

        driver._read = read
        with self.assertRaisesRegex(RuntimeError, "before the final unique request fragment"):
            driver.assert_no_stage("review_ready", 0.1)

    def test_safe_stale_report_is_removed_before_failed_collection(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            protected = root / "selected.apk"
            protected.write_bytes(b"public apk")
            report = root / "report.json"
            pending = root / "report.json.pending"
            report.write_text('{"status":"pass"}', encoding="utf-8")
            pending.write_text("stale pending", encoding="utf-8")

            selected_pending = camera.prepare_fresh_report(report, [protected])
            self.assertFalse(report.exists())
            self.assertFalse(pending.exists())
            with self.assertRaises(TypeError):
                camera.write_report(report, selected_pending, {"invalid": object()})

            self.assertFalse(report.exists())
            self.assertFalse(pending.exists())
            self.assertEqual(protected.read_bytes(), b"public apk")

    def test_cli_preflight_failure_clears_safe_stale_pass(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            root = Path(temporary)
            report = root / "report.json"
            report.write_text('{"status":"pass"}', encoding="utf-8")
            with mock.patch.object(camera, "REPORT", report), mock.patch.object(
                camera, "source_identity", side_effect=RuntimeError("mock source failure")
            ), mock.patch.object(
                sys,
                "argv",
                [
                    str(SCRIPT),
                    "--serial",
                    "emulator-5580",
                    "--avd",
                    "owned-camera",
                    "--camera-mode",
                    "virtualscene",
                ],
            ), self.assertRaisesRegex(RuntimeError, "mock source failure"):
                camera.main()
            self.assertFalse(report.exists())
            self.assertFalse(report.with_name("report.json.pending").exists())

    def test_argparse_failure_clears_safe_stale_pass(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            report = Path(temporary) / "report.json"
            report.write_text('{"status":"pass"}', encoding="utf-8")
            with mock.patch.object(camera, "REPORT", report), mock.patch.object(
                sys, "argv", [str(SCRIPT), "--serial", "emulator-5580"]
            ), self.assertRaises(SystemExit):
                camera.main()
            self.assertFalse(report.exists())
            self.assertFalse(report.with_name("report.json.pending").exists())

    def test_invalid_serial_clears_safe_stale_pass(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            report = Path(temporary) / "report.json"
            report.write_text('{"status":"pass"}', encoding="utf-8")
            arguments = [
                str(SCRIPT),
                "--serial",
                "physical-device",
                "--avd",
                "owned-camera",
                "--camera-mode",
                "virtualscene",
            ]
            with mock.patch.object(camera, "REPORT", report), mock.patch.object(
                sys, "argv", arguments
            ), self.assertRaisesRegex(RuntimeError, "refuses physical"):
                camera.main()
            self.assertFalse(report.exists())
            self.assertFalse(report.with_name("report.json.pending").exists())

    def test_report_alias_is_rejected_before_mutation(self):
        with tempfile.TemporaryDirectory(dir=camera.ROOT / "artifacts") as temporary:
            protected = Path(temporary) / "selected.apk"
            protected.write_bytes(b"preserve")
            with self.assertRaisesRegex(RuntimeError, "overlaps a protected input"):
                camera.prepare_fresh_report(protected, [protected])
            self.assertEqual(protected.read_bytes(), b"preserve")

    def test_exact_bounded_camera_result_is_accepted(self):
        value = self.camera_path_report()
        raw = (
            "INSTRUMENTATION_RESULT: cameraPathReport="
            + json.dumps(value, separators=(",", ":"))
            + "\nINSTRUMENTATION_CODE: -1\n"
        )
        self.assertEqual(camera.parse_camera_result(raw), value)

        # Camera OPEN and Preview STREAMING may be observed in either order;
        # both must precede CameraX CLOSING.
        alternate = copy.deepcopy(value)
        alternate["cameraXRuntime"]["cameraXEvents"][:2] = [
            {"ordinal": 1, "name": "cameraXPreviewStreaming", "detail": "STREAMING"},
            {"ordinal": 2, "name": "cameraXOpen", "detail": "OPEN"},
        ]
        raw = (
            "INSTRUMENTATION_RESULT: cameraPathReport="
            + json.dumps(alternate, separators=(",", ":"))
            + "\nINSTRUMENTATION_CODE: -1\n"
        )
        self.assertEqual(camera.parse_camera_result(raw), alternate)

    def test_injected_capture_or_changed_binding_is_rejected(self):
        base = self.camera_path_report()
        mutations = (
            lambda value: value.update(schema="vault.android-camera-path.v1"),
            lambda value: value.update(syntheticOnly=True),
            lambda value: value.update(injectedRequestCaptures=1),
            lambda value: value.update(requestDigest="00" * 32),
            lambda value: value.update(nativeIdle=False),
            lambda value: value.update(reviewOwnerAbsent=False),
            lambda value: value.update(addressCameraXCoverage=True),
            lambda value: value.update(extra=False),
            lambda value: value["cameraXRuntime"].update(syntheticCameraEvidence=True),
            lambda value: value["cameraXRuntime"].update(selectedHandle="1" * 64),
            lambda value: value["cameraXRuntime"].update(selectedToken=8),
            lambda value: value["cameraXRuntime"].update(consumerEpoch=1),
            lambda value: value["cameraXRuntime"]["cameraXEvents"][2].update(detail="CLOSED"),
            lambda value: value["cameraXRuntime"]["cameraXEvents"][3].update(ordinal=8),
            lambda value: value["cameraXRuntime"]["captureDebts"].update(MAIN=1),
            lambda value: value["cameraXRuntime"].update(selectedMailboxRevision=1),
            lambda value: value["cameraXRuntime"].update(selectedMailboxConsumed=False),
            lambda value: value["cameraXRuntime"].update(providerBound=True),
            lambda value: value["cameraXRuntime"].update(hostChildCount=True),
            lambda value: value["cameraXRuntime"].update(streamState="STREAMING"),
        )
        for mutate in mutations:
            changed = copy.deepcopy(base)
            mutate(changed)
            raw = (
                "INSTRUMENTATION_RESULT: cameraPathReport="
                + json.dumps(changed, separators=(",", ":"))
                + "\nINSTRUMENTATION_CODE: -1\n"
            )
            with self.subTest(changed=changed), self.assertRaises(RuntimeError):
                camera.parse_camera_result(raw)


if __name__ == "__main__":
    unittest.main(verbosity=2)
