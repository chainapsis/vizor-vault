#!/usr/bin/env python3

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).with_name("verify-native-vault-network-fixtures.py")
SPEC = importlib.util.spec_from_file_location("fixture_verifier", SCRIPT)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class FixtureVerifierTests(unittest.TestCase):
    def test_checked_in_catalog_passes(self):
        MODULE.verify_testnet()
        MODULE.verify_mainnet()

    def test_hash_mutation_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            historical = root / "native-vault"
            catalog = root / "native-vault-v2" / "testnet"
            historical.mkdir(parents=True)
            catalog.mkdir(parents=True)
            for name in MODULE.TESTNET_HASHES:
                (historical / name).write_bytes(b"altered")
            with mock.patch.object(MODULE, "HISTORICAL", historical), mock.patch.object(MODULE, "CATALOG", root / "native-vault-v2"):
                with self.assertRaisesRegex(ValueError, "historical Testnet fixture changed"):
                    MODULE.verify_testnet()

    def test_unknown_mainnet_file_is_rejected(self):
        manifest_path = MODULE.CATALOG / "mainnet" / "mainnet-manifest.json"
        manifest = json.loads(manifest_path.read_text())
        manifest["files"]["invented.cbor"] = next(iter(manifest["files"].values()))
        with tempfile.TemporaryDirectory() as temporary:
            catalog = Path(temporary)
            target = catalog / "mainnet"
            target.mkdir(parents=True)
            (target / "mainnet-manifest.json").write_text(json.dumps(manifest))
            with mock.patch.object(MODULE, "CATALOG", catalog):
                with self.assertRaisesRegex(ValueError, "file set differs"):
                    MODULE.verify_mainnet()


if __name__ == "__main__":
    unittest.main()
