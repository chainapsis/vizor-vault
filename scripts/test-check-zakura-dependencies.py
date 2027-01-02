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
        rev = "402b11dd864b03ee5e500e0eb9309d25e6218914"
        wallet = f"git+https://github.com/zakura-core/wallet-libraries?rev={rev}"
        self.host = {
            "id": "host", "name": "vizor-vault-test-host",
            "dependencies": [
                {"name": "zakura-keys", "source": CHECK.CRATES_IO, "req": "=8.0.0-alpha.14"},
                {"name": "zakura-pczt", "source": wallet, "req": "*"},
                {"name": "zakura-transaction-wire", "source": wallet, "req": "*"},
            ],
        }
        self.graph = {"workspace_members": ["host"], "packages": [self.host] + [
            {"id": name, "name": name, "version": version, "source": source}
            for name, version, source in (
                ("zakura-protocol", "8.0.0-alpha.14", CHECK.CRATES_IO),
                ("zakura-primitives", "8.0.0-alpha.14", CHECK.CRATES_IO),
                ("zakura-keys", "8.0.0-alpha.14", CHECK.CRATES_IO),
                ("zakura-hinoki", "0.8.0", CHECK.CRATES_IO),
                ("zakura-zcash-script", "0.0.5", CHECK.CRATES_IO),
                ("zpq-blake2-144", "0.1.0-alpha.1", CHECK.CRATES_IO),
                ("zpq-blake2-160", "0.5.0-alpha.2", CHECK.CRATES_IO),
                ("zpq-blake2-core", "0.1.0-alpha.1", CHECK.CRATES_IO),
                ("zakura-client-backend", "0.3.0-alpha.2", f"{wallet}#{rev}"),
                ("zakura-client-sqlite", "0.3.0-alpha.2", f"{wallet}#{rev}"),
                ("zakura-one-time-ivk", "0.3.0-alpha.2", f"{wallet}#{rev}"),
                ("zakura-pir-protocol", "0.3.0-alpha.2", f"{wallet}#{rev}"),
                ("zakura-pq-keys", "0.3.0-alpha.2", f"{wallet}#{rev}"),
                ("zakura-filters", "0.0.1-rc2", f"{wallet}#{rev}"),
                ("zakura-transaction-wire", "0.1.0", f"{wallet}#{rev}"),
                ("zakura-pczt", "0.3.0-alpha.2", f"{wallet}#{rev}"),
            )
        ]}

    def test_coordinated_graph_is_accepted(self):
        self.assertEqual(CHECK.violations(self.graph, False), [])

    def test_loose_manifest_requirements_are_refused_even_with_matching_lock(self):
        dep = self.host["dependencies"][0]
        dep["req"] = dep["req"][1:]
        self.assertTrue(CHECK.violations(self.graph, False))

    def test_requested_wallet_revision_is_checked_independently_of_resolution(self):
        for dep in self.host["dependencies"][1:]:
            original = dep["source"]
            for source in (original.split("?")[0], original[:-1] + "0", CHECK.CRATES_IO):
                with self.subTest(name=dep["name"], source=source):
                    dep["source"] = source
                    self.assertTrue(CHECK.violations(self.graph, False))
            dep["source"] = original

    def test_wire_is_exclusive_to_test_host(self):
        self.host["name"] = "vizor-demo-wasm"
        self.assertIn("unexpected transaction wire dependency: vizor-demo-wasm",
                      CHECK.violations(self.graph, False))
        self.host["dependencies"].pop()
        self.assertTrue(CHECK.violations(self.graph, False))
        self.graph["packages"] = [p for p in self.graph["packages"] if p["name"] != CHECK.WIRE]
        self.assertEqual(CHECK.violations(self.graph, False), [])

    def test_mixed_sources_and_rev_drift_are_refused(self):
        for index, package in enumerate(self.graph["packages"][1:], start=1):
            source = package["source"]
            alternatives = {None, CHECK.WALLET_SOURCE, CHECK.CRATES_IO} - {source}
            if source.startswith("git+"):
                alternatives.update([source.split("?")[0], source.replace("?rev=", "?branch="),
                                     source[:-1] + "0", source.replace("?rev=", "?rev=0")])
            for other in alternatives:
                with self.subTest(name=package["name"], source=other):
                    graph = copy.deepcopy(self.graph)
                    graph["packages"][index]["source"] = other
                    self.assertTrue(CHECK.violations(graph, False))

    def test_duplicate_family_is_refused(self):
        for package in self.graph["packages"][1:]:
            graph = copy.deepcopy(self.graph)
            graph["packages"].append(package)
            self.assertTrue(CHECK.violations(graph, False))

    def test_unknown_members_cannot_inherit_a_coordinated_version(self):
        for name in ("zpq-other", "zakura-other"):
            graph = copy.deepcopy(self.graph)
            graph["packages"].append(dict(graph["packages"][1], name=name))
            self.assertEqual(CHECK.violations(graph, False), [f"unknown family member: {name}"])

    def test_version_drift_is_refused(self):
        for index, package in enumerate(self.graph["packages"][1:], start=1):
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
