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
    def test_char_and_multiline_literals(self):
        self.assertIn("unsafe_code", MOD.rust_code("let c = '\"'; #[allow(unsafe_code)] fn f() {}"))
        for quote in ('"' * 3, "'" * 3):
            code = quote + 'embedded " and ' + "'" + quote + '; HttpClient()'
            self.assertIn('HttpClient', MOD.strip_comments_and_strings_dart(code))

    def test_nested_product_and_interleaved_path(self):
        root = self.make_repo()
        for folder in ("tools/product", "crates/extra/product"):
            crate = root / folder
            (crate / "src").mkdir(parents=True)
            (crate / "Cargo.toml").touch()
            (crate / "src/lib.rs").write_text('#[path = "bad_tests.rs"] #[cfg(not(test))] mod bad;')
            self.assertTrue(any(folder in error for error in MOD.check_rust_invariants(root)))

    def make_repo(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        for rel, content in (
            ("crates/vizor-vault-protocol/src/lib.rs", "#![forbid(unsafe_code)]\npub fn ok() {}\n"),
            ("crates/vizor-vault-core/src/lib.rs", "#![cfg_attr(not(test), deny(unsafe_code))]\npub fn ok() {}\n"),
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
        (root / "crates/vizor-vault-protocol/src/lib.rs").write_text("pub fn ok() {}\n", encoding="utf-8")
        errors = MOD.check(root)
        self.assertTrue(any("forbid(unsafe_code)" in e for e in errors), errors)

    def test_rust_stdio_macro_in_prod_fails_but_tests_allowed(self):
        root = self.make_repo()
        (root / "crates/vizor-vault-core/src/lib.rs").write_text(
            "#![cfg_attr(not(test), deny(unsafe_code))]\npub fn ok() {}\n#[cfg(test)]\nmod tests { fn t() { println!(\"ok\"); } }\n",
            encoding="utf-8",
        )
        self.assertEqual(MOD.check(root), [])
        (root / "crates/vizor-vault-core/src/lib.rs").write_text(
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

    def test_network_clients_across_product_sources(self):
        root = self.make_repo()
        for api in ("WebSocket", "HttpServer", "RawDatagramSocket", "InternetAddress", "NetworkInterface"):
            (root / "app/lib/main.dart").write_text(f"void f() {{ {api}.connect(); }}")
            self.assertTrue(MOD.check_dart_invariants(root), api)
        for uri in ("dart:io", "dart:html", "package:http/http.dart", "package:web_socket_channel/io.dart"):
            (root / "app/lib/main.dart").write_text(f"import '{uri}';")
            self.assertTrue(MOD.check_dart_invariants(root), uri)
        for path, api in (("app/ios/Runner/Client.swift", "URLSession.shared"),
                          ("app/ios/Runner/Client.swift", "NWConnection()"),
                          ("app/android/app/src/main/Client.kt", "OkHttpClient()"),
                          ("crates/vizor-vault-mobile/src/lib.rs", "use std::net::TcpStream;")):
            file = root / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(api)
            self.assertTrue(any(path in e for e in MOD.check(root)), api)
            file.unlink()

    def test_rust_lint_after_test_module_and_in_test_named_source(self):
        root = self.make_repo()
        lib = root / "crates/vizor-vault-core/src/lib.rs"
        header = lib.read_text()
        lib.write_text("// " + header)
        self.assertTrue(MOD.check_rust_invariants(root))
        lib.write_text(header + "#[cfg(test)] mod t {}\nprintln!(\"bad\");")
        self.assertTrue(MOD.check_rust_invariants(root))
        lib.write_text(header + '#[path = "support/evil_tests.rs"] mod evil;')
        self.assertTrue(MOD.check_rust_invariants(root))
        lib.write_text(header)
        path = lib.parent / "support/evil_tests.rs"
        path.parent.mkdir()
        for lint in ("cfg_attr(not(test), allow(unsafe_code))", "allow(unused, unsafe_code)",
                     "expect(unsafe_code)", "warn(unsafe_code)", "allow(/* comment */unsafe_code)"):
            path.write_text("macro_rules! m { () => { #[" + lint + "] fn f() {} } }")
            self.assertTrue(MOD.check_rust_invariants(root), lint)

    def test_tracked_keystore_fails(self):
        root = self.make_repo()
        ks = root / "release.keystore"
        ks.write_text("fake", encoding="utf-8")
        subprocess.run(["git", "add", "release.keystore"], cwd=root, check=True)
        errors = MOD.check(root)
        self.assertTrue(any("release.keystore" in e for e in errors), errors)

    def test_new_crate_root_tests_file_fails(self):
        root = self.make_repo()
        bad = root / "crates/vizor-vault-protocol/src/transient_disclosure_tests.rs"
        bad.write_text("#[test] fn t() {}\n", encoding="utf-8")
        errors = MOD.check(root)
        self.assertTrue(any("transient_disclosure_tests.rs" in e for e in errors), errors)


if __name__ == "__main__":
    unittest.main(verbosity=2)
