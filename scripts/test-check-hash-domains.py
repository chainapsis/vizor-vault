#!/usr/bin/env python3
"""The current source tree must contain no retired Vault domain literal."""

from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DomainNamespaceTests(unittest.TestCase):
    def test_account_key_and_shielded_review_domains(self):
        source = (ROOT / "crates/vizor-vault-protocol/src/hash_domains.rs").read_text()
        for name in ("ACCOUNT_PQ_KEYS", "ACCOUNT_SHIELDED_PQ_KEYS", "KEY_SWITCH_REVIEW", "PQ_SHIELDED_REVIEW"):
            purpose = name.lower().replace("_", "-")
            self.assertIn(fr'pub const {name}: &[u8] = b"vizor-vault/{purpose}/v1\0";', source)

    def test_no_retired_domain_literal_remains(self):
        result = subprocess.run(
            ["git", "grep", "-n", "-e", "zcash" + "-offline-signer/", "-e", "VizorVault/" + "PQKeys/v1"],
            cwd=ROOT, text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, 1, result.stdout or result.stderr)


if __name__ == "__main__":
    unittest.main()
