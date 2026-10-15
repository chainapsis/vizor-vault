#!/usr/bin/env python3
"""Pure-Python tests: unavailable or mismatched observations never mean zero."""

import copy
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock


SPEC = importlib.util.spec_from_file_location("uid_network", Path(__file__).with_name("capture-android-uid-network.py"))
network = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(network)


class CounterMapTests(unittest.TestCase):
    def dump(self, rows):
        return "BPF map status:\n mAppUidStatsMap: OK\nBPF map content:\n mAppUidStatsMap:\n  " + network.MAP_HEADER + "\n" + rows + "\n mStatsMapA:\n unrelated map data\n"

    def test_selected_uid_counts_do_not_include_other_apps(self):
        text = self.dump(" 10010 90 9 60 6\n 10123 20 2 30 3")
        self.assertEqual(network.parse_uid_map(text, 10123), {"rxBytes": 20, "rxPackets": 2, "txBytes": 30, "txPackets": 3})

    def test_absent_uid_is_unavailable_not_zero(self):
        self.assertIsNone(network.parse_uid_map(self.dump(" 10010 90 9 60 6"), 10123))

    def test_null_or_missing_map_and_unknown_header_are_rejected(self):
        valid = self.dump(" 10123 20 2 30 3")
        for changed in (
            valid.replace("mAppUidStatsMap: OK", "mAppUidStatsMap: NULL(map is not pinned)"),
            valid.replace("mAppUidStatsMap: OK", ""),
            valid.replace(network.MAP_HEADER, "uid bytes packets"),
        ):
            with self.subTest(changed=changed), self.assertRaises(RuntimeError):
                network.parse_uid_map(changed, 10123)

    def test_errors_duplicate_target_and_integer_bounds_are_rejected(self):
        for rows in (
            " 10123 1 1 2 2\n 10123 1 1 2 2",
            " 10123 1 1 2 2\n Map dump end with error: operation failed",
            " Entry is deleted while dumping, iterating from first entry",
            " 10123 -1 1 2 2",
            f" 10123 {2**64} 1 2 2",
            f" {2**32} 1 1 2 2",
            " 10123 " + "9" * 5000 + " 1 2 2",
        ):
            with self.subTest(rows=rows[:90]), self.assertRaises(RuntimeError):
                network.parse_uid_map(self.dump(rows), 10123)

    def test_truncation_and_ambiguous_map_are_rejected(self):
        valid = self.dump(" 10123 1 1 2 2")
        for changed in (valid.split(" mStatsMapA:")[0], valid + "mAppUidStatsMap:\n"):
            with self.assertRaises(RuntimeError):
                network.parse_uid_map(changed, 10123)

    def test_uid_requires_exact_package_and_cannot_be_shared(self):
        package = network.PACKAGES[0]
        text = f"package:{package} uid:10123\npackage:{package}.test uid:10124\npackage:android uid:1000\n"
        self.assertEqual(network.package_uid(text, package), 10123)
        for changed in (text.replace("10124", "10123"), text.replace("10123", "1000"), text + text):
            with self.assertRaises(RuntimeError):
                network.package_uid(changed, package)

    def test_local_reader_bounds_output_without_adb_or_sdk(self):
        with self.assertRaisesRegex(RuntimeError, "exceeds its bound"):
            network.adb_output([sys.executable, "-c", "import sys; sys.stdout.write('x' * (4 * 1024 * 1024 + 1))"])

    def test_physical_or_unrelated_package_is_rejected_before_sdk_access(self):
        with mock.patch.object(network.runpy, "run_path") as sdk:
            for serial, package in (("physical-device-id", network.PACKAGES[0]), ("emulator-5580", "unrelated.application")):
                with self.subTest(serial=serial), self.assertRaises(RuntimeError):
                    network.collect(serial, "test_owned", package)
        sdk.assert_not_called()

    def test_cli_missing_uid_writes_unavailable_and_returns_nonzero(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            args = ["capture", "--serial", "emulator-5580", "--avd", "test_owned", "--package", network.PACKAGES[0]]
            observation = {"target": {"uid": 10123}, "counters": None, "dumpSha256": "f" * 64, "dumpBytes": 100}
            with mock.patch.object(network, "ROOT", root), mock.patch.object(sys, "argv", args), mock.patch.object(
                network, "collect", return_value=observation
            ), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(network.main(), 2)
            report = json.loads(next((root / "artifacts/android-uid-network").glob("*/snapshot.json")).read_text())
            self.assertEqual(report["status"], "unavailable")
            self.assertIsNone(report["counters"])
            self.assertFalse(report["networkIsolationEstablished"])

    def test_cli_physical_target_records_failure_without_sdk_access(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            args = ["capture", "--serial", "physical-device-id", "--avd", "test_owned", "--package", network.PACKAGES[0]]
            with mock.patch.object(network, "ROOT", root), mock.patch.object(sys, "argv", args), mock.patch.object(
                network.runpy, "run_path"
            ) as sdk, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(network.main(), 1)
            sdk.assert_not_called()
            report = json.loads(next((root / "artifacts/android-uid-network").glob("*/snapshot.json")).read_text())
            self.assertEqual(report["status"], "failed")
            self.assertNotIn("counters", report)


class DeltaTests(unittest.TestCase):
    def snapshots(self):
        base = {"schema": network.SCHEMA, "status": "captured", "collectorSha256": "a" * 64,
                "startedAtUnixNs": 1, "completedAtUnixNs": 2,
                "target": {"serial": "emulator-5580", "avd": "test_owned", "uid": 10123,
                           "package": network.PACKAGES[0], "bootId": "11111111-1111-1111-1111-111111111111",
                           "apkSha256": "b" * 64, "apkPathSha256": "c" * 64},
                "counters": {"rxBytes": 10, "rxPackets": 1, "txBytes": 20, "txPackets": 2}}
        after = copy.deepcopy(base)
        after.update(startedAtUnixNs=3, completedAtUnixNs=4)
        after["counters"].update(txBytes=25, txPackets=3)
        return base, after

    def test_nonzero_delta_is_observed_without_an_isolation_claim(self):
        before, after = self.snapshots()
        result = network.compare_snapshots(before, after)
        self.assertEqual(result["delta"]["txBytes"], 5)
        self.assertEqual(result["delta"]["txPackets"], 1)
        self.assertFalse(result["networkIsolationEstablished"])

    def test_changed_boot_uid_apk_or_collector_cannot_form_a_window(self):
        for key, value in (("bootId", "22222222-1111-1111-1111-111111111111"), ("uid", 10125), ("apkSha256", "d" * 64), ("apkPathSha256", "e" * 64)):
            before, after = self.snapshots()
            after["target"][key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                network.compare_snapshots(before, after)
        before, after = self.snapshots()
        after["collectorSha256"] = "f" * 64
        with self.assertRaises(RuntimeError):
            network.compare_snapshots(before, after)

    def test_missing_metadata_unavailable_reset_and_overlapping_windows_fail(self):
        for change in ("no_target", "no_collector", "unavailable", "reset", "overlap", "boolean"):
            before, after = self.snapshots()
            if change == "no_target":
                before["target"] = after["target"] = {"uid": 10123}
            elif change == "no_collector":
                del before["collectorSha256"]
                del after["collectorSha256"]
            elif change == "unavailable":
                before.update(status="unavailable", counters=None)
            elif change == "reset":
                after["counters"]["rxBytes"] = 0
            elif change == "overlap":
                after["startedAtUnixNs"] = 1
            else:
                after["counters"]["rxBytes"] = False
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                network.compare_snapshots(before, after)


if __name__ == "__main__":
    unittest.main(verbosity=2)
