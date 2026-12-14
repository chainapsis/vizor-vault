#!/usr/bin/env python3
"""The current source tree must contain no retired Vault domain literal."""

from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DomainNamespaceTests(unittest.TestCase):
    def test_no_retired_domain_literal_remains(self):
        result = subprocess.run(
            ["git", "grep", "-n", "--", "zcash" + "-offline-signer/"],
            cwd=ROOT, text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, 1, result.stdout or result.stderr)


if __name__ == "__main__":
    unittest.main()
