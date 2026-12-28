#!/usr/bin/env python3
"""Exercise real Cargo metadata and pub files without editing the checkout."""
from copy import deepcopy
from pathlib import Path
import runpy
import unittest

pins = runpy.run_path(str(Path(__file__).with_name("check-dependency-pins.py")))
check = pins["check"]


class DependencyPins(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.packages, cls.manifest, cls.lock = pins["inputs"]()

    def test_lock_source_checksum_and_local_config(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            lock = (pins["ROOT"] / "Cargo.lock").read_text()
            for needle in (pins["LOCKED"]["secp256k1"][1], "crates.io-index"):
                (root / "Cargo.lock").write_text(lock.replace(needle, "other"))
                with self.assertRaises(ValueError):
                    pins["check_resolution"](root)
            (root / "Cargo.lock").write_text(lock)
            (root / ".cargo").mkdir()
            for name in ("config", "config.toml"):
                config = root / ".cargo" / name
                config.write_text('[source.crates-io]\nreplace-with = "other"')
                with self.assertRaises(ValueError):
                    pins["check_resolution"](root)
                config.unlink()

    def test_current_pins(self):
        check(self.packages, self.manifest, self.lock)

    def change_cargo(self, crate, name, req):
        packages = deepcopy(self.packages)
        package = next(p for p in packages if p["name"] == crate)
        dep = next(d for d in package["dependencies"] if d["name"] == name)
        dep["req"] = req
        with self.assertRaisesRegex(ValueError, name):
            check(packages, self.manifest, self.lock)

    def test_exact_secp_versions(self):
        for crate in ("vizor-vault-core", "vizor-vault-store", "vizor-vault-test-host"):
            for req in ("=99.0.0", "^0.33.1"):
                with self.subTest(crate=crate, req=req):
                    self.change_cargo(crate, "secp256k1", req)

    def test_grapheme_pair(self):
        self.change_cargo("vizor-vault-store", "unicode-segmentation", "=1.13.0")
        with self.assertRaisesRegex(ValueError, "characters"):
            check(self.packages, self.manifest.replace("characters: 1.4.1", "characters: 1.4.2"), self.lock)

    def test_build_lock_drift(self):
        for name in ("characters", "flutter_scene", "hooks"):
            with self.subTest(name=name):
                before, after = self.lock.split(f"\n  {name}:\n")
                drift = after.replace('    version: "', '    version: "9', 1)
                with self.assertRaisesRegex(ValueError, name):
                    check(self.packages, self.manifest, before + f"\n  {name}:\n" + drift)

    def test_source_overrides(self):
        for key, value in (("path", "/local"), ("source", "git+local"), ("registry", "mirror")):
            packages = deepcopy(self.packages)
            dep = next(d for p in packages if p["name"] == "vizor-vault-core"
                       for d in p["dependencies"] if d["name"] == "secp256k1")
            dep[key] = value
            with self.assertRaises(ValueError):
                check(packages, self.manifest, self.lock)
        for table in ('[patch.crates-io]', '[replace]', '["patch"."crates-io"]', 'patch.crates-io.foo = {}'):
            with self.assertRaises(ValueError):
                pins["check_cargo_source"](table)
        with self.assertRaises(ValueError):
            check(self.packages, self.manifest + "\ndependency_overrides:\n  hooks: any", self.lock)
        for old in ("source: hosted", "name: characters", "https://pub.dev"):
            with self.assertRaises(ValueError):
                check(self.packages, self.manifest, self.lock.replace(old, "mirror"))

    def test_missing_duplicate_and_range(self):
        for replacement in ("  missing: ", "  hooks: 2.2.0\n  hooks: ", "  hooks: ^"):
            with self.subTest(replacement=replacement), self.assertRaisesRegex(ValueError, "hooks"):
                check(self.packages, self.manifest.replace("  hooks: ", replacement), self.lock)


if __name__ == "__main__":
    unittest.main()
