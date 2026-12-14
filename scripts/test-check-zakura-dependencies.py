#!/usr/bin/env python3
"""Reject source drift, duplicate families and a restored vendored patch tree."""

import copy
import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location(
    "zakura_dependencies", Path(__file__).with_name("check-zakura-dependencies.py"),
)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


class DependencyFamilyTests(unittest.TestCase):
    def setUp(self):
        common_source = next(source for source in CHECK.SOURCES if "/common.git" in source)
        library_source = next(source for source in CHECK.SOURCES if "/wallet-libraries.git" in source)
        self.graph = {"packages": [
            {"name": name, "version": "0.2.0-alpha.1" if name == "zakura-pczt" else "7.0.0-alpha.8",
             "source": library_source if name == "zakura-pczt" else common_source}
            for name in ("zakura-protocol", "zakura-primitives", "zakura-pczt", "zakura-keys")
        ]}

    def test_coordinated_graph_is_accepted(self):
        self.assertEqual(CHECK.violations(self.graph, False), [])

    def test_source_revision_drift_is_refused(self):
        self.graph["packages"][0]["source"] += "-different"
        self.assertTrue(CHECK.violations(self.graph, False))

    def test_duplicate_family_is_refused_even_at_allowed_sources(self):
        package = copy.deepcopy(self.graph["packages"][0])
        package["source"] = sorted(CHECK.SOURCES)[1]
        self.graph["packages"].append(package)
        self.assertTrue(CHECK.violations(self.graph, False))

    def test_old_versions_and_vendored_tree_are_refused(self):
        for version in ("5.4.0", "0.1.0-rc9.1"):
            with self.subTest(version=version):
                self.graph["packages"][0]["version"] = version
                self.assertTrue(CHECK.violations(self.graph, False))
        self.assertTrue(CHECK.violations(self.graph, True))

    def test_missing_required_family_member_is_refused(self):
        self.graph["packages"].pop()
        self.assertTrue(CHECK.violations(self.graph, False))


if __name__ == "__main__":
    unittest.main()
