#!/usr/bin/env python3
"""Self-tests for scripts/check-prose-invariants.py."""
if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("check-prose-invariants.py")
SPEC = importlib.util.spec_from_file_location("prose_invariants", SCRIPT)
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


class ProseInvariantsTests(unittest.TestCase):
    def make_repo(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        for rel, content in (
            ("crates/vault-protocol/src/lib.rs", "#![forbid(unsafe_code)]\npub fn ok() {}\n"),
            ("crates/vault-core/src/lib.rs", "#![cfg_attr(not(test), deny(unsafe_code))]\npub fn ok() {}\n"),
            ("app/lib/main.dart", "void main() {}\n"),
        ):
            p = root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content, encoding="utf-8")
        subprocess.run(["git", "add", "."], cwd=root, check=True)
        return root

    def test_clean_repo_passes(self):
        root = self.make_repo()
        self.assertEqual(MOD.check(root), [])

    def test_current_repo_passes(self):
        self.assertEqual(MOD.check(MOD.ROOT), [])

    def test_missing_forbid_unsafe_fails(self):
        root = self.make_repo()
        (root / "crates/vault-protocol/src/lib.rs").write_text("pub fn ok() {}\n", encoding="utf-8")
        errors = MOD.check(root)
        self.assertTrue(any("forbid(unsafe_code)" in e for e in errors), errors)

    def test_rust_stdio_macro_in_prod_fails_but_tests_allowed(self):
        root = self.make_repo()
        (root / "crates/vault-core/src/lib.rs").write_text(
            "#![cfg_attr(not(test), deny(unsafe_code))]\npub fn ok() {}\n#[cfg(test)]\nmod tests { fn t() { println!(\"ok\"); } }\n",
            encoding="utf-8",
        )
        self.assertEqual(MOD.check(root), [])
        (root / "crates/vault-core/src/lib.rs").write_text(
            "#![cfg_attr(not(test), deny(unsafe_code))]\npub fn ok() { println!(\"leak\"); }\n",
            encoding="utf-8",
        )
        errors = MOD.check(root)
        self.assertTrue(any("println!" in e for e in errors), errors)

    def test_dart_clipboard_and_network_fail(self):
        root = self.make_repo()
        (root / "app/lib/main.dart").write_text("void f() { Clipboard.setData(); }\n", encoding="utf-8")
        errors = MOD.check(root)
        self.assertTrue(any("Clipboard" in e for e in errors), errors)

    def test_tracked_keystore_fails(self):
        root = self.make_repo()
        ks = root / "release.keystore"
        ks.write_text("fake", encoding="utf-8")
        subprocess.run(["git", "add", "release.keystore"], cwd=root, check=True)
        errors = MOD.check(root)
        self.assertTrue(any("release.keystore" in e for e in errors), errors)

    def test_new_crate_root_tests_file_fails(self):
        root = self.make_repo()
        bad = root / "crates/vault-protocol/src/transient_disclosure_tests.rs"
        bad.write_text("#[test] fn t() {}\n", encoding="utf-8")
        errors = MOD.check(root)
        self.assertTrue(any("transient_disclosure_tests.rs" in e for e in errors), errors)


if __name__ == "__main__":
    unittest.main(verbosity=2)
