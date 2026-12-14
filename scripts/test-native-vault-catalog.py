#!/usr/bin/env python3
"""Check the testnet catalog against the tracked fixture bytes it names."""
import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "fixtures/native-vault-v2/testnet/testnet-manifest.json"


class TestnetCatalogTests(unittest.TestCase):
    def test_tracked_testnet_catalog_commits_every_fixture_input(self):
        catalog = json.loads(CATALOG.read_text())
        self.assertEqual(catalog["schema"], "seal.native-vault-network-fixture.v2")
        self.assertEqual(catalog["network"], "testnet")
        self.assertIs(catalog["synthetic_only"], True)
        self.assertIs(catalog["historical_fixture"], True)
        names = (
            "account-export.cbor",
            "receive-addresses.json",
            "request-frames.json",
            "request.cbor",
        )
        self.assertEqual(set(catalog["files"]), set(names))
        entries = [(name, catalog["files"][name]) for name in names]
        entries.append(("manifest.json", catalog["historical_manifest"]))
        for name, entry in entries:
            with self.subTest(name=name):
                self.assertEqual(entry["path"], f"../../native-vault/{name}")
                payload = (CATALOG.parent / entry["path"]).read_bytes()
                self.assertEqual(entry["bytes"], len(payload), "fixture byte count drifted")
                self.assertEqual(
                    entry["sha256"], hashlib.sha256(payload).hexdigest(),
                    "fixture digest drifted",
                )


if __name__ == "__main__":
    unittest.main()
