#!/usr/bin/env python3
"""Regressions for the independently selected core and mobile crate graphs."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


core = load("check-signer-boundary")
mobile = load("check-mobile-boundary")


def package(name, dependencies):
    return {"name": name, "dependencies": [{"name": dep, "features": []} for dep in dependencies]}


class CrateBoundaryTests(unittest.TestCase):
    def test_core_cannot_declare_custody_dependencies_or_features(self):
        for dependency in core.CORE_FORBIDDEN_DIRECT:
            with self.subTest(dependency=dependency):
                self.assertTrue(core.validate_core_manifest({"dependencies": {dependency: {}}}))
        for feature in core.CORE_REMOVED_FEATURES:
            with self.subTest(feature=feature):
                self.assertTrue(core.validate_core_manifest({"features": {feature: []}}))

    def test_core_keeps_the_existing_upstream_validation_dependencies(self):
        self.assertEqual(core.validate_core_manifest({"dependencies": {"orchard": {}, "sapling": {}, "pczt": {}, "sha2": {}, "zeroize": {}}}), [])

    def inspect_core_metadata(self, dependencies, tree):
        metadata = {"packages": [{"name": "vault-core", "dependencies": dependencies, "features": {}}]}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with mock.patch.object(core, "ROOT", root), \
                    mock.patch.object(core.subprocess, "check_output", side_effect=[tree, json.dumps(metadata)]), \
                    contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                status = core.main()
            report = json.loads((root / "artifacts/signer-boundary.json").read_text())
        return status, report

    def test_metadata_checks_package_identity_and_local_alias(self):
        names = sorted(core.CORE_FORBIDDEN_DIRECT - {"sha2_secret"})
        cases = [(name, "local_alias", name) for name in names]
        cases.append(("sha2", "sha2_secret", "sha2_secret"))
        for name, alias, expected in cases:
            with self.subTest(package=name, alias=alias):
                status, report = self.inspect_core_metadata(
                    [{"name": name, "rename": alias, "features": []}],
                    f"vault-core v0.1.0|\n{name} v0.1.0|\n",
                )
                self.assertEqual(status, 1)
                self.assertIn({"package": expected, "features": [],
                               "reason": "custody-only direct dependency"}, report["violations"])

    def test_upstream_crypto_stays_allowed_without_direct_custody_dependency(self):
        status, report = self.inspect_core_metadata(
            [{"name": "orchard", "rename": "validation", "features": []},
             {"name": "sha2", "rename": "public_digest", "features": []}],
            "vault-core v0.1.0|\norchard v5.4.0|\ngetrandom v0.4.3|\nsubtle v2.6.1|\nsha2 v0.10.9|\n",
        )
        self.assertEqual(status, 0)
        self.assertEqual(report["violations"], [])

    def test_mobile_requires_the_direct_store_edge(self):
        for dependencies in [[], ["vault-core"]]:
            with self.subTest(dependencies=dependencies), self.assertRaises(AssertionError):
                mobile.validate_mobile_privileges({"packages": [package("vault-mobile", dependencies)]}, {"vault-mobile", "vault-core"})

    def test_unreachable_fixture_host_does_not_gain_mobile_authority(self):
        metadata = {"packages": [package("vault-mobile", ["vault-core", "vault-store"]), package("vault-store", ["vault-core"]), package("vault-test-host", ["vault-store"])]}
        self.assertEqual(mobile.validate_mobile_privileges(metadata, {"vault-mobile", "vault-core", "vault-store"}), ["vault-mobile"])

    def test_another_reachable_consumer_is_rejected(self):
        metadata = {"packages": [package("vault-mobile", ["vault-store"]), package("vault-core", ["vault-store"])]}
        with self.assertRaises(AssertionError):
            mobile.validate_mobile_privileges(metadata, {"vault-mobile", "vault-store", "vault-core"})

    def test_store_is_not_a_common_forbidden_mobile_package(self):
        self.assertNotIn("vault-store", core.FORBIDDEN_PACKAGES)
        mobile.validate_bip39_features({"alloc", "unicode-normalization", "zeroize"})
        with self.assertRaises(AssertionError):
            mobile.validate_bip39_features({"alloc", "unicode-normalization"})


if __name__ == "__main__":
    unittest.main()
