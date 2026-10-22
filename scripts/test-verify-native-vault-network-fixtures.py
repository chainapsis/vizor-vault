#!/usr/bin/env python3

import importlib.util
import json
import shutil
import hashlib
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
            root = Path(temporary).resolve()
            historical = root / "native-vault"
            catalog = root / "native-vault-v2" / "testnet"
            historical.mkdir(parents=True)
            catalog.mkdir(parents=True)
            for name in MODULE.TESTNET_HASHES:
                (historical / name).write_bytes(b"altered")
            with mock.patch.object(MODULE, "HISTORICAL", historical), mock.patch.object(MODULE, "CATALOG", root / "native-vault-v2"):
                with self.assertRaisesRegex(ValueError, "historical Testnet fixture changed"):
                    MODULE.verify_testnet()

    def cloned_catalog(self, root):
        fixtures = root / "fixtures"
        shutil.copytree(MODULE.CATALOG, fixtures / "native-vault-v2")
        return fixtures / "native-vault-v2"

    def test_historical_catalog_survives_later_generator_and_lock_evolution(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            catalog = self.cloned_catalog(root)
            for name in ("fixture.rs", "receive_fixture.rs", "signed_fixture.rs", "vault_fixture.rs"):
                path = root / "crates" / "vault-test-host" / "src" / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("unrelated later source")
            (root / "Cargo.lock").write_text("unrelated later lock")
            with mock.patch.object(MODULE, "ROOT", root), mock.patch.object(MODULE, "CATALOG", catalog):
                MODULE.verify_mainnet()

    def test_manifest_and_historical_source_metadata_cannot_be_retagged(self):
        for mutation in ("manifest", "source"):
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                catalog = self.cloned_catalog(root)
                path = catalog / "mainnet" / "mainnet-manifest.json"
                manifest = json.loads(path.read_bytes())
                if mutation == "source":
                    manifest["generator_sources"]["fixture.rs"]["sha256"] = "0" * 64
                else:
                    manifest["invented_metadata"] = True
                path.write_text(json.dumps(manifest))
                with mock.patch.object(MODULE, "ROOT", root), mock.patch.object(MODULE, "CATALOG", catalog):
                    with self.assertRaisesRegex(ValueError, "immutable Mainnet manifest changed"):
                        MODULE.verify_mainnet()

    def test_output_mutation_is_rejected_even_with_attempted_manifest_retag(self):
        for retag in (False, True):
            with self.subTest(retag=retag), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                catalog = self.cloned_catalog(root)
                path = catalog / "mainnet" / "mainnet-manifest.json"
                manifest = json.loads(path.read_bytes())
                entry = manifest["files"]["mainnet-account-export.cbor"]
                output = path.parent / entry["path"]
                changed = output.read_bytes() + b"changed"
                output.write_bytes(changed)
                if retag:
                    entry["bytes"] = len(changed)
                    entry["sha256"] = hashlib.sha256(changed).hexdigest()
                    path.write_text(json.dumps(manifest))
                with mock.patch.object(MODULE, "ROOT", root), mock.patch.object(MODULE, "CATALOG", catalog):
                    with self.assertRaisesRegex(ValueError, "immutable Mainnet manifest changed" if retag else "fixture commitment mismatch"):
                        MODULE.verify_mainnet()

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
