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
    return {"name": name, "dependencies": [{"name": "haze-core", "features": features}]}


class MobilePrivilegeTests(unittest.TestCase):
    def test_unreachable_online_fixture_host_is_not_a_mobile_consumer(self):
        metadata = {"packages": [consumer("seal-mobile", ["native-vault"]),
                                 consumer("haze-test-host", ["native-vault", "test-authorization"])]}
        self.assertEqual(POLICY.validate_mobile_privileges(metadata, {"seal-mobile", "haze-core"}),
                         ["seal-mobile"])

    def test_additional_reachable_consumer_remains_visible_to_the_exclusive_check(self):
        metadata = {"packages": [consumer("seal-mobile", ["native-vault"]),
                                 consumer("unexpected", ["native-vault"])]}
        with self.assertRaises(AssertionError):
            POLICY.validate_mobile_privileges(metadata, {"seal-mobile", "unexpected"})

    def test_missing_mobile_privilege_is_not_hidden_by_the_host(self):
        metadata = {"packages": [consumer("seal-mobile", []),
                                 consumer("haze-test-host", ["native-vault"])]}
        with self.assertRaises(AssertionError):
            POLICY.validate_mobile_privileges(metadata, {"seal-mobile", "haze-core"})


if __name__ == "__main__":
    unittest.main()
