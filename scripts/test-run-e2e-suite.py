#!/usr/bin/env python3
from pathlib import Path
import runpy
import unittest

suite = runpy.run_path(str(Path(__file__).with_name("run-e2e-suite.py")))


class TierTests(unittest.TestCase):
    def test_pr_and_nightly(self):
        pr = suite["suites"]("pr")
        self.assertEqual(pr, ["settings-ui", "verify-credential-e2e"])
        self.assertEqual(suite["suites"]("nightly"), pr + ["verify-core-flows-e2e", "verify-lifecycle-e2e"])

    def test_signing_manifest_is_complete_and_uses_one_products_directory(self):
        rows = suite["signing_config"](Path("/out"), {"one": [], "two": []}, [])["cases"]
        self.assertEqual(len(set(row["id"] for row in rows)), 8)
        ios = [row["arguments"] for row in rows if "--destination" in row["arguments"]]
        self.assertEqual(len(set(row[1] for row in ios)), 2)
        self.assertEqual(len(set(row[-1] for row in ios)), 1)


if __name__ == "__main__":
    unittest.main()
