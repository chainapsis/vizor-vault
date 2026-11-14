#!/usr/bin/env python3
import importlib.util
import datetime as dt
import os
from pathlib import Path
import time
import unittest
spec = importlib.util.spec_from_file_location("wallet_start_table", Path(__file__).with_name("generate-wallet-start-table.py"))
table = importlib.util.module_from_spec(spec)
spec.loader.exec_module(table)

class WalletStartTableTests(unittest.TestCase):
    def test_october_and_november_2018_cutoffs_use_the_sapling_floor(self):
        source = Path(__file__).resolve().parents[1] / "crates/vault-core/tests/fixtures/wallet-start/mainnet-header-times.csv"
        rows = table.read_source(source.read_bytes())
        heights = dict(table.entries(rows))
        for month in (10, 11):
            with self.subTest(month=month):
                cutoff = int((dt.datetime(2018, month, 1, tzinfo=dt.timezone.utc) - dt.timedelta(days=7)).timestamp())
                self.assertLess(cutoff, rows[0][1])
                self.assertIsNone(table.strict_predecessor(rows, cutoff))
                self.assertEqual(heights[201800 + month], 419200)
    def test_committed_table_exactly_replays_the_pinned_public_source(self):
        root = Path(__file__).resolve().parents[1]
        source = root / "crates/vault-core/tests/fixtures/wallet-start/mainnet-header-times.csv"
        generated = root / "crates/vault-core/src/wallet_start/table.rs"
        self.assertEqual(table.render(table.read_source(source.read_bytes())), generated.read_text())
    def test_december_and_january_boundaries_have_fixed_expected_heights(self):
        root = Path(__file__).resolve().parents[1]
        source = root / "crates/vault-core/tests/fixtures/wallet-start/mainnet-header-times.csv"
        heights = dict(table.entries(table.read_source(source.read_bytes())))
        self.assertEqual(heights[201812], 433200)
        self.assertEqual(heights[201901], 451200)
        self.assertEqual(heights[202001], 668200)
    def test_equal_timestamp_uses_strictly_previous_height(self):
        rows = [(419200, 10), (420200, 20), (421200, 30)]
        self.assertIsNone(table.strict_predecessor(rows, 10))
        self.assertEqual(table.strict_predecessor(rows, 20), 419200)
        self.assertEqual(table.strict_predecessor(rows, 21), 420200)
    def test_source_checksum_cannot_be_bypassed(self):
        with self.assertRaisesRegex(ValueError, "checksum"):
            table.read_source(b"height,timestamp_unix_seconds\n419200,1\n")
    def test_timestamp_is_utc_and_before_seven_day_boundary(self):
        # Synthetic header sequence, independent of the production CSV/table.
        # Supply enough timestamps to cover the approved last month too.
        rows = [(419200, 1540779337), (500000, 1545695999),
                (501000, 1545696000), (3493200, 1790207999)]
        values = dict(table.entries(rows))
        self.assertEqual(values[201810], 419200)
        self.assertEqual(values[201811], 419200)
        self.assertEqual(values[201901], 500000)  # Dec 25 00:00 minus one second.
    def test_generation_is_independent_of_the_host_timezone(self):
        root = Path(__file__).resolve().parents[1]
        source = root / "crates/vault-core/tests/fixtures/wallet-start/mainnet-header-times.csv"
        rows = table.read_source(source.read_bytes())
        original = os.environ.get("TZ")
        results = []
        try:
            for timezone in ("UTC0", "GMT+12", "GMT-14"):
                os.environ["TZ"] = timezone
                time.tzset()
                results.append(table.entries(rows))
        finally:
            if original is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = original
            time.tzset()
        self.assertEqual(results[0], results[1])
        self.assertEqual(results[0], results[2])
    def test_unexpected_source_gap_is_not_silently_floored(self):
        with self.assertRaisesRegex(ValueError, "uncovered month"):
            table.entries([(419200, 1800000000)])

if __name__ == "__main__":
    unittest.main()
