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
        self.graph = {"packages": [
            {"name": name, "version": version, "source": CHECK.CRATES_IO}
            for name, version in (
                ("zakura-protocol", "7.0.0"),
                ("zakura-primitives", "7.0.0"),
                ("zakura-keys", "7.0.0"),
                ("zakura-zcash-script", "0.0.4"),
                ("zpq-blake2-160", "0.4.0"),
                ("zakura-pczt", "0.2.0-rc.3"),
            )
        ]}

    def test_path_dependency_cannot_replace_the_registry_source(self):
        package = self.graph["packages"][0]
        package["source"] = None
        self.assertEqual(CHECK.violations(self.graph, False),
                         ["uncoordinated source: zakura-protocol 7.0.0"])

    def test_coordinated_graph_is_accepted(self):
        self.assertEqual(CHECK.violations(self.graph, False), [])

    def test_git_source_is_refused(self):
        self.graph["packages"][0]["source"] = "git+https://github.com/zakura-core/common.git"
        self.assertTrue(CHECK.violations(self.graph, False))

    def test_duplicate_family_is_refused_on_crates_io(self):
        package = copy.deepcopy(self.graph["packages"][0])
        self.graph["packages"].append(package)
        self.assertTrue(CHECK.violations(self.graph, False))

    def test_version_drift_is_refused(self):
        for index, package in enumerate(self.graph["packages"]):
            with self.subTest(name=package["name"]):
                graph = copy.deepcopy(self.graph)
                graph["packages"][index]["version"] = "0.0.0"
                self.assertTrue(CHECK.violations(graph, False))

    def test_vendored_tree_is_refused(self):
        self.assertTrue(CHECK.violations(self.graph, True))

    def test_missing_required_family_member_is_refused(self):
        self.graph["packages"].pop()
        self.assertTrue(CHECK.violations(self.graph, False))


if __name__ == "__main__":
    unittest.main()
