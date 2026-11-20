#!/usr/bin/env python3
"""Host-only binding tests for the Android APK artifact inspector."""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).with_name("inspect-android-artifact.py")
SPEC = importlib.util.spec_from_file_location("inspect_android_artifact", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
inspector = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inspector)


class NativeLibraryPolicyTests(unittest.TestCase):
    def test_exact_permissions_exclude_removed_os_authentication(self):
        signature = "com.keplr.vizor.vault.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
        self.assertEqual(inspector.expected_permissions(signature), {
            "android.permission.CAMERA",
            "android.permission.HIDE_OVERLAY_WINDOWS",
            signature,
        })

    def test_exact_arm64_allowlist_includes_only_the_pinned_decoder(self):
        self.assertEqual(inspector.EXPECTED_LIBRARIES, {
            "lib/arm64-v8a/libapp.so",
            "lib/arm64-v8a/libflutter.so",
            "lib/arm64-v8a/libvault_mobile.so",
            "lib/arm64-v8a/libimage_processing_util_jni.so",
            "lib/arm64-v8a/libsurface_util_jni.so",
            "lib/arm64-v8a/libzxingcpp_android.so",
        })

    def test_collector_rejects_missing_extra_or_other_abi_libraries(self):
        exact = inspector.EXPECTED_LIBRARIES
        for libraries, accepted in (
            (exact, True),
            (exact - {"lib/arm64-v8a/libzxingcpp_android.so"}, False),
            (exact | {"lib/arm64-v8a/libunexpected.so"}, False),
            (exact | {"lib/x86_64/libzxingcpp_android.so"}, False),
        ):
            with self.subTest(libraries=sorted(libraries)), \
                    mock.patch.object(inspector, "run", side_effect=[
                        "package: name='com.keplr.vizor.vault.inspection'\n"
                        "minSdkVersion:'30'\ntargetSdkVersion:'36'\n"
                        "application-label:'Vizor Vault'\n",
                        "", "allowBackup=false", "", "E: full-backup-content",
                        "E: data-extraction-rules\nE: cloud-backup\nE: device-transfer",
                    ]), \
                    mock.patch.object(inspector, "resource_file", side_effect=[
                        ("0x01", "backup.xml"), ("0x02", "extraction.xml"),
                    ]), \
                    mock.patch.object(inspector, "excluded_domains", return_value=(
                        inspector.BACKUP_DOMAINS, len(inspector.BACKUP_DOMAINS),
                    )), \
                    mock.patch.object(inspector, "assess_signing", return_value={"valid": True}), \
                    mock.patch.object(inspector.subprocess, "run"), \
                    mock.patch.object(inspector.zipfile, "ZipFile") as archive:
                archive.return_value.__enter__.return_value.namelist.return_value = sorted(libraries)
                report = inspector.collect_apk_report(
                    Path("synthetic.apk"), "inspection", None,
                    Path("build-tools"), Path("aapt2"), Path("apksigner"),
                )
                self.assertEqual(report["checks"]["native_libraries_are_exact_arm64_set"], accepted)


class StableApkSnapshotTests(unittest.TestCase):
    def test_all_evidence_and_report_identity_bind_to_one_snapshot(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / "selected.apk"
            payload = b"public synthetic apk bytes"
            source.write_bytes(payload)
            observed = {}

            def collect(snapshot):
                observed["path"] = snapshot
                observed["bytes"] = snapshot.read_bytes()
                observed["sha256"] = inspector.sha256(snapshot)
                return {
                    "artifact": {"bytes": 1, "sha256": "stale"},
                    "signing": {"inspectedSha256": observed["sha256"]},
                    "limitations": [],
                }

            report = inspector.inspect_stable_apk(source, collect)

            expected_hash = hashlib.sha256(payload).hexdigest()
            self.assertNotEqual(observed["path"], source)
            self.assertEqual(observed["bytes"], payload)
            self.assertEqual(report["signing"]["inspectedSha256"], expected_hash)
            self.assertEqual(report["artifact"]["sha256"], expected_hash)
            self.assertEqual(report["artifact"]["bytes"], len(payload))
            self.assertEqual(report["artifact"]["path"], str(source))
            binding = report["artifact"]["inspectionSnapshot"]
            self.assertEqual(binding["sourceSha256BeforeCopy"], expected_hash)
            self.assertEqual(binding["snapshotSha256AfterInspection"], expected_hash)
            self.assertIn("not an atomic filesystem snapshot", binding["bindingLimit"])
            self.assertIn("do not establish official provenance", binding["bindingLimit"])

    def test_source_replacement_during_copy_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            source.write_bytes(b"before")

            def copy_then_replace(selected, snapshot):
                inspector.copy_regular_apk(selected, snapshot)
                replacement = root / "replacement.apk"
                replacement.write_bytes(b"before")
                replacement.replace(selected)

            with self.assertRaisesRegex(RuntimeError, "changed while the inspection snapshot"):
                inspector.inspect_stable_apk(
                    source,
                    lambda snapshot: {"artifact": {}},
                    copy_file=copy_then_replace,
                )

    def test_source_replacement_during_inspection_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            source.write_bytes(b"before")

            def replace_source(snapshot):
                replacement = root / "replacement.apk"
                replacement.write_bytes(b"before")
                replacement.replace(source)
                return {"artifact": {}}

            with self.assertRaisesRegex(RuntimeError, "Source APK changed during inspection"):
                inspector.inspect_stable_apk(source, replace_source)

    def test_snapshot_mutation_during_inspection_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / "selected.apk"
            source.write_bytes(b"before")

            def mutate_snapshot(snapshot):
                snapshot.write_bytes(b"after")
                return {"artifact": {}}

            with self.assertRaisesRegex(RuntimeError, "snapshot changed during inspection"):
                inspector.inspect_stable_apk(source, mutate_snapshot)

    def test_special_file_replacement_before_copy_is_rejected_without_blocking(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / "selected.apk"
            source.write_bytes(b"before")

            def replace_with_fifo(selected, snapshot):
                selected.unlink()
                os.mkfifo(selected)
                inspector.copy_regular_apk(selected, snapshot)

            with self.assertRaisesRegex(RuntimeError, "must remain a regular file"):
                inspector.inspect_stable_apk(
                    source,
                    lambda snapshot: {"artifact": {}},
                    copy_file=replace_with_fifo,
                )

    def test_symlink_fifo_and_directory_inputs_are_rejected_without_reading(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            regular = root / "regular.apk"
            regular.write_bytes(b"public")
            alias = root / "alias.apk"
            alias.symlink_to(regular)
            fifo = root / "fifo.apk"
            os.mkfifo(fifo)
            directory = root / "directory.apk"
            directory.mkdir()
            for candidate in (alias, fifo, directory):
                with self.subTest(candidate=candidate), self.assertRaisesRegex(
                    RuntimeError,
                    "regular non-symlink file",
                ):
                    inspector.regular_file_identity(candidate)


class ReportBoundaryTests(unittest.TestCase):
    def test_normal_outside_report_replaces_stale_output_atomically(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            source.write_bytes(b"public")
            destination = root / "reports" / "artifact.json"
            destination.parent.mkdir()
            destination.write_text("stale", encoding="utf-8")
            expected = {"schema": "test", "status": "pass"}

            report = inspector.write_fresh_report(destination, source, lambda: dict(expected))

            self.assertEqual(report, expected)
            self.assertEqual(json.loads(destination.read_text(encoding="utf-8")), expected)
            self.assertFalse((destination.parent / "artifact.json.pending").exists())

    def test_dual_leaf_aliases_to_external_files_are_preserved(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            source.write_bytes(b"public")
            outside_report = root / "outside-report"
            outside_pending = root / "outside-pending"
            outside_report.write_text("preserve report", encoding="utf-8")
            outside_pending.write_text("preserve pending", encoding="utf-8")
            destination = root / "selected.apk.report"
            pending = root / "selected.apk.report.pending"
            destination.symlink_to(outside_report)
            pending.symlink_to(outside_pending)
            called = []

            with self.assertRaisesRegex(RuntimeError, "symbolic link"):
                inspector.write_fresh_report(
                    destination,
                    source,
                    lambda: called.append(True),
                )

            self.assertEqual(called, [])
            self.assertTrue(destination.is_symlink())
            self.assertTrue(pending.is_symlink())
            self.assertEqual(outside_report.read_text(encoding="utf-8"), "preserve report")
            self.assertEqual(outside_pending.read_text(encoding="utf-8"), "preserve pending")

    def test_failed_collection_removes_stale_reports_without_touching_source(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            source.write_bytes(b"public")
            destination = root / "report.json"
            pending = root / "report.json.pending"
            destination.write_text("stale pass", encoding="utf-8")
            pending.write_text("stale pending", encoding="utf-8")

            def fail():
                raise RuntimeError("inspection rejected")

            with self.assertRaisesRegex(RuntimeError, "inspection rejected"):
                inspector.write_fresh_report(destination, source, fail)

            self.assertFalse(destination.exists())
            self.assertFalse(pending.exists())
            self.assertEqual(source.read_bytes(), b"public")

    def test_report_and_pending_hardlinks_to_source_fail_before_collection(self):
        for selected in ("report", "pending"):
            with self.subTest(selected=selected), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                source = root / "selected.apk"
                source.write_bytes(b"public")
                destination = root / "outside.json"
                pending = root / "outside.json.pending"
                if selected == "report":
                    os.link(source, destination)
                else:
                    destination.write_text("preserve output", encoding="utf-8")
                    os.link(source, pending)
                called = []

                with self.assertRaisesRegex(RuntimeError, "hard link to the source APK"):
                    inspector.write_fresh_report(
                        destination,
                        source,
                        lambda: called.append(True),
                    )

                self.assertEqual(called, [])
                self.assertEqual(source.read_bytes(), b"public")
                if selected == "report":
                    self.assertTrue(destination.exists())
                else:
                    self.assertEqual(destination.read_text(encoding="utf-8"), "preserve output")
                    self.assertTrue(pending.exists())

    def test_unsafe_equal_ancestor_descendant_and_leaf_alias_paths_do_not_collect(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source_dir = root / "source"
            source_dir.mkdir()
            source = source_dir / "selected.apk"
            source.write_bytes(b"public")
            external = root / "external"
            external.write_text("preserve", encoding="utf-8")
            alias = root / "alias.json"
            alias.symlink_to(external)
            called = []

            for destination in (source, source_dir, alias):
                expected = "symbolic link" if destination == alias else "overlaps the source APK"
                with self.subTest(destination=destination), self.assertRaisesRegex(RuntimeError, expected):
                    inspector.write_fresh_report(
                        destination,
                        source,
                        lambda: called.append(True),
                    )

            self.assertEqual(called, [])
            self.assertEqual(source.read_bytes(), b"public")
            self.assertTrue(alias.is_symlink())
            self.assertEqual(external.read_text(encoding="utf-8"), "preserve")

    def test_cli_rejects_source_output_alias_before_sdk_lookup(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / "selected.apk"
            source.write_bytes(b"public")
            result = subprocess.run(
                ["python3", str(SCRIPT), "--apk", str(source), "--output", str(source)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 2)
            self.assertIn("overlaps the source APK", result.stderr)
            self.assertEqual(source.read_bytes(), b"public")

    def test_cli_sdk_failure_removes_stale_safe_report(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            source.write_bytes(b"public")
            destination = root / "report.json"
            pending = root / "report.json.pending"
            destination.write_text("stale pass", encoding="utf-8")
            pending.write_text("stale pending", encoding="utf-8")

            with mock.patch.object(
                sys,
                "argv",
                [str(SCRIPT), "--apk", str(source), "--output", str(destination)],
            ), mock.patch.object(
                inspector,
                "find_build_tools",
                side_effect=RuntimeError("mock build-tools unavailable"),
            ), self.assertRaisesRegex(RuntimeError, "mock build-tools unavailable"):
                inspector.main()

            self.assertFalse(destination.exists())
            self.assertFalse(pending.exists())
            self.assertEqual(source.read_bytes(), b"public")

    def test_cli_nonregular_source_removes_stale_safe_report_without_sdk_lookup(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "selected.apk"
            os.mkfifo(source)
            destination = root / "report.json"
            pending = root / "report.json.pending"
            destination.write_text("stale pass", encoding="utf-8")
            pending.write_text("stale pending", encoding="utf-8")

            with mock.patch.object(
                sys,
                "argv",
                [str(SCRIPT), "--apk", str(source), "--output", str(destination)],
            ), mock.patch.object(inspector, "find_build_tools") as find_build_tools, self.assertRaisesRegex(
                RuntimeError,
                "regular non-symlink file",
            ):
                inspector.main()

            find_build_tools.assert_not_called()
            self.assertFalse(destination.exists())
            self.assertFalse(pending.exists())
            self.assertTrue(source.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
