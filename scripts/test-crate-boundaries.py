#!/usr/bin/env python3
"""Regressions for the independently selected core and mobile crate graphs."""

import importlib.util
from pathlib import Path
import unittest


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
