#!/usr/bin/env python3

import importlib.util
import json
import shutil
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

    def cloned_catalog(self, root):
        catalog = root / "native-producer-roundtrip"
        shutil.copytree(MODULE.CATALOG, catalog)
        return catalog

    def write_json(self, path, value):
        path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")

    def repin_case(self, catalog, fixture, mutate):
        index_path = catalog / "INDEX.json"
        index = json.loads(index_path.read_text())
        index_entry = next(item for item in index["fixtures"] if item["fixture"] == fixture)
        manifest_path = catalog / fixture / "manifest.json"
        manifest = json.loads(manifest_path.read_text())
        mutate(manifest)
        self.write_json(manifest_path, manifest)
        data = manifest_path.read_bytes()
        index_entry["manifest"] = {
            "path": "manifest.json", "bytes": len(data), "sha256": MODULE.digest_bytes(data),
        }
        self.write_json(index_path, index)
        return MODULE.digest_bytes(index_path.read_bytes())

    def test_index_mutation_is_rejected_by_the_shared_pin(self):
        with tempfile.TemporaryDirectory() as temporary:
            catalog = self.cloned_catalog(Path(temporary))
            index = json.loads((catalog / "INDEX.json").read_text())
            index["invented"] = True
            self.write_json(catalog / "INDEX.json", index)
            with mock.patch.object(MODULE, "CATALOG", catalog), \
                    self.assertRaisesRegex(ValueError, "index changed"):
                MODULE.load_catalog()

    def test_legacy_pairing_and_kind_fields_are_rejected_after_valid_repin(self):
        for key, value in (("pairing_derivation", {}), ("request_kind", 2)):
            with self.subTest(key=key), tempfile.TemporaryDirectory() as temporary:
                catalog = self.cloned_catalog(Path(temporary))
                pinned = self.repin_case(
                    catalog, "testnet-ordinary", lambda manifest: manifest.update({key: value}))
                with mock.patch.object(MODULE, "CATALOG", catalog), \
                        mock.patch.object(MODULE, "INDEX_SHA256", pinned), \
                        self.assertRaisesRegex(ValueError, "protocol-v1 identity"):
                    MODULE.load_catalog()

    def test_account_export_and_typed_ur_authority_are_required(self):
        mutations = (
            lambda manifest: manifest.update(account_ur_type="ur:bytes"),
            lambda manifest: manifest.update(request_ur_type="not-a-sign-request"),
            lambda manifest: manifest["files"]["account"].update(path="account-pairing.cbor"),
        )
        for mutate in mutations:
            with self.subTest(mutate=mutate), tempfile.TemporaryDirectory() as temporary:
                catalog = self.cloned_catalog(Path(temporary))
                pinned = self.repin_case(catalog, "mainnet-ordinary", mutate)
                with mock.patch.object(MODULE, "CATALOG", catalog), \
                        mock.patch.object(MODULE, "INDEX_SHA256", pinned), \
                        self.assertRaises(ValueError):
                    MODULE.load_catalog()

    def test_original_or_response_mutation_is_rejected_without_retagging(self):
        for name in ("original", "response"):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                catalog = self.cloned_catalog(Path(temporary))
                manifest = json.loads(
                    (catalog / "testnet-self-payment/manifest.json").read_text())
                path = catalog / "testnet-self-payment" / manifest["files"][name]["path"]
                path.write_bytes(path.read_bytes() + b"changed")
                with mock.patch.object(MODULE, "CATALOG", catalog), \
                        self.assertRaisesRegex(ValueError, "commitment mismatch"):
                    MODULE.load_catalog()

    def test_unknown_or_duplicate_fixture_is_rejected_even_with_index_repin(self):
        for mutation in ("unknown", "duplicate"):
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory() as temporary:
                catalog = self.cloned_catalog(Path(temporary))
                index_path = catalog / "INDEX.json"
                index = json.loads(index_path.read_text())
                if mutation == "unknown":
                    index["fixtures"][0]["fixture"] = "testnet-invented"
                else:
                    index["fixtures"][1] = dict(index["fixtures"][0])
                self.write_json(index_path, index)
                pinned = MODULE.digest_bytes(index_path.read_bytes())
                with mock.patch.object(MODULE, "CATALOG", catalog), \
                        mock.patch.object(MODULE, "INDEX_SHA256", pinned), \
                        self.assertRaises(ValueError):
                    MODULE.load_catalog()


if __name__ == "__main__":
    unittest.main()
