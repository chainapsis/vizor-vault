#!/usr/bin/env python3
"""Regress selected-graph privilege inspection without invoking a toolchain."""

import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location(
    "mobile_boundary", Path(__file__).with_name("check-mobile-boundary.py"))
POLICY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(POLICY)


def consumer(name, features):
    return {"name": name, "dependencies": [{"name": "vault-core", "features": features}]}


class MobilePrivilegeTests(unittest.TestCase):
    def test_unreachable_online_fixture_host_is_not_a_mobile_consumer(self):
        metadata = {"packages": [consumer("vault-mobile", ["native-vault"]),
                                 consumer("vault-test-host", ["native-vault", "test-authorization"])]}
        self.assertEqual(POLICY.validate_mobile_privileges(metadata, {"vault-mobile", "vault-core"}),
                         ["vault-mobile"])

    def test_additional_reachable_consumer_remains_visible_to_the_exclusive_check(self):
        metadata = {"packages": [consumer("vault-mobile", ["native-vault"]),
                                 consumer("unexpected", ["native-vault"])]}
        with self.assertRaises(AssertionError):
            POLICY.validate_mobile_privileges(metadata, {"vault-mobile", "unexpected"})

    def test_missing_mobile_privilege_is_not_hidden_by_the_host(self):
        metadata = {"packages": [consumer("vault-mobile", []),
                                 consumer("vault-test-host", ["native-vault"])]}
        with self.assertRaises(AssertionError):
            POLICY.validate_mobile_privileges(metadata, {"vault-mobile", "vault-core"})


class Bip39FeatureTests(unittest.TestCase):
    def test_native_passphrase_normalization_requires_the_exact_pinned_features(self):
        POLICY.validate_bip39_features({"alloc", "unicode-normalization", "zeroize"})

    def test_missing_zeroization_or_normalization_is_rejected(self):
        for removed in ("alloc", "unicode-normalization", "zeroize"):
            with self.subTest(removed=removed), self.assertRaises(AssertionError):
                POLICY.validate_bip39_features(
                    {"alloc", "unicode-normalization", "zeroize"} - {removed})

    def test_unrequested_std_random_or_language_features_are_rejected(self):
        for extra in ("std", "rand", "rand_core", "all-languages"):
            with self.subTest(extra=extra), self.assertRaises(AssertionError):
                POLICY.validate_bip39_features(
                    {"alloc", "unicode-normalization", "zeroize", extra})


if __name__ == "__main__":
    unittest.main()
