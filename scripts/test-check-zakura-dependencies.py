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
        common = "d13e42e5da085e49c42656e322e450e571b7eaca"
        wallet = "00184698c5ec0afdeaef6d122cc3110169f07c63"
        common_source = f"git+https://github.com/zakura-core/common.git?rev={common}#{common}"
        wallet_source = f"git+https://github.com/zakura-core/wallet-libraries.git?rev={wallet}#{wallet}"
        self.graph = {"packages": [
            {"name": name, "version": version, "source": source}
            for name, version, source in (
                ("zakura-protocol", "8.0.0-alpha.10", common_source),
                ("zakura-primitives", "8.0.0-alpha.10", common_source),
                ("zakura-keys", "8.0.0-alpha.10", common_source),
                ("zakura-zcash-script", "0.0.5", common_source),
                ("zpq-blake2-144", "0.1.0-alpha.1", CHECK.CRATES_IO),
                ("zpq-blake2-160", "0.5.0-alpha.2", CHECK.CRATES_IO),
                ("zpq-blake2-core", "0.1.0-alpha.1", CHECK.CRATES_IO),
                ("zakura-client-backend", "0.3.0-alpha.1", wallet_source),
                ("zakura-client-sqlite", "0.3.0-alpha.1", wallet_source),
                ("zakura-one-time-ivk", "0.3.0-alpha.1", wallet_source),
                ("zakura-pir-protocol", "0.3.0-alpha.1", wallet_source),
                ("zakura-pq-keys", "0.3.0-alpha.1", wallet_source),
                ("zakura-filters", "0.0.1-rc2", wallet_source),
                ("zakura-transaction-wire", "0.1.0", wallet_source),
                ("zakura-pczt", "0.3.0-alpha.1", wallet_source),
            )
        ]}

    def test_coordinated_graph_is_accepted(self):
        self.assertEqual(CHECK.violations(self.graph, False), [])

    def test_mixed_sources_and_rev_drift_are_refused(self):
        for index, package in enumerate(self.graph["packages"]):
            source = package["source"]
            alternatives = {None, CHECK.COMMON, CHECK.WALLET, CHECK.CRATES_IO} - {source}
            if source.startswith("git+"):
                alternatives.update([source.split("?")[0], source.replace("?rev=", "?branch="),
                                     source[:-1] + "0", source.replace("?rev=", "?rev=0")])
            for other in alternatives:
                with self.subTest(name=package["name"], source=other):
                    graph = copy.deepcopy(self.graph)
                    graph["packages"][index]["source"] = other
                    self.assertTrue(CHECK.violations(graph, False))

    def test_duplicate_family_is_refused(self):
        for package in self.graph["packages"]:
            graph = copy.deepcopy(self.graph)
            graph["packages"].append(package)
            self.assertTrue(CHECK.violations(graph, False))

    def test_unknown_members_cannot_inherit_a_coordinated_version(self):
        for name in ("zpq-other", "zakura-other"):
            graph = copy.deepcopy(self.graph)
            graph["packages"].append(dict(graph["packages"][0], name=name))
            self.assertEqual(CHECK.violations(graph, False), [f"unknown family member: {name}"])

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
