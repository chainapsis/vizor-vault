#!/usr/bin/env python3
"""Regressions for the independently selected core and mobile crate graphs."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


core = load("check-signer-boundary")
mobile = load("check-mobile-boundary")
native = load("check-rng-backend")


def package(name, dependencies):
    return {"name": name, "dependencies": [{"name": dep, "features": []} for dep in dependencies]}


class CrateBoundaryTests(unittest.TestCase):
    def test_qr_bench_is_rejected_even_when_not_selected(self):
        product = {"name": "vizor-vault-protocol", "features": {}, "targets": [{"name": "signing_limits"}]}
        mobile.reject_bench_targets({"packages": [product]}, ["app/lib/main.dart"])
        for change in ({"features": {"qr-signing-bench": []}}, {"name": "vault_qr_bench"},
                       {"targets": [{"name": "vaultbench"}]}):
            with self.subTest(change=change), self.assertRaises(AssertionError):
                mobile.reject_bench_targets({"packages": [{**product, **change}]}, [])
        for path in ("bench/pubspec.yaml", "app/lib/main_bench.dart", "app/android/benchLibs/lib.so"):
            with self.subTest(path=path), self.assertRaises(AssertionError):
                mobile.reject_bench_targets({"packages": []}, [path])
        self.assertIn("qr-signing-bench", core.FORBIDDEN_FEATURES)

    def test_product_build_inputs_reject_bench_environment_and_symbols(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            (root / "app").mkdir()
            source = root / "app" / "build.gradle.kts"
            with mock.patch.object(mobile, "ROOT", root):
                source.write_text("vizor_vault_mobile")
                mobile.check_product_sources({"packages": []})
                for marker in ("VIZOR_QR_BENCH_TARGET", "QR_BENCH_DEBUG", "qr_bench_free"):
                    source.write_text(marker)
                    with self.subTest(marker=marker), self.assertRaisesRegex(AssertionError, "QR bench"):
                        mobile.check_product_sources({"packages": []})

    def test_mobile_graph_refuses_unified_bench_and_host_test_features(self):
        for dependency in ("vizor-vault-protocol v1|qr-signing-bench", "vizor-vault-store v1|test-authorization"):
            with self.subTest(dependency=dependency), mock.patch("sys.argv", ["check-mobile-boundary"]), \
                    mock.patch.object(mobile, "check_product_sources"), \
                    mock.patch.object(mobile.subprocess, "check_output", side_effect=["{}", dependency]):
                with self.assertRaisesRegex(AssertionError, dependency.split("|")[1]):
                    mobile.main()

    def test_native_library_rejects_bench_symbols_and_archive_members(self):
        for platform, kind, imported in (("android", "elf", "getrandom"),
                                         ("ios", "mach-o", "_CCRandomGenerateBytes")):
            symbols = [(imported, "U")]
            self.assertTrue(native.evaluate(platform, kind, symbols, b""))
            for symbol in ("qr_bench", "_qr_bench_free"):
                with self.subTest(platform=platform, symbol=symbol):
                    with self.assertRaisesRegex(AssertionError, "QR bench"):
                        native.evaluate(platform, kind, symbols + [(symbol, "T")], b"")
                    with self.assertRaisesRegex(AssertionError, "QR bench"):
                        native.evaluate(platform, kind, symbols, symbol.encode())

    def test_core_cannot_declare_custody_dependencies_or_features(self):
        for dependency in core.CORE_FORBIDDEN_DIRECT:
            with self.subTest(dependency=dependency):
                self.assertTrue(core.validate_core_manifest({"dependencies": {dependency: {}}}))
        for feature in core.CORE_REMOVED_FEATURES:
            with self.subTest(feature=feature):
                self.assertTrue(core.validate_core_manifest({"features": {feature: []}}))

    def test_core_allows_only_the_pinned_hybrid_cipher_configuration(self):
        cipher = {"name": "chacha20poly1305", "req": "=0.11.0", "kind": None, "rename": None,
                  "uses_default_features": False, "features": ["zeroize"]}
        tree = "vizor-vault-core v0.1.0|\nchacha20poly1305 v0.11.0|zeroize\n"
        self.assertEqual(self.inspect_core_metadata([cipher], tree)[0], 0)
        for change in ({"req": "^0.11"}, {"uses_default_features": True}, {"features": []},
                       {"features": ["zeroize", "alloc"]}, {"rename": "cipher"}, {"kind": "build"},
                       {"name": "other", "rename": "chacha20poly1305"}):
            with self.subTest(change=change):
                self.assertEqual(self.inspect_core_metadata([{**cipher, **change}], tree)[0], 1)

    def test_core_dev_dependencies_are_an_explicit_allowlist(self):
        self.assertEqual(core.validate_core_manifest({"dev_dependencies": {name: {} for name in core.CORE_ALLOWED_DEV_DEPENDENCIES}}), [])
        self.assertIn("vizor-vault-test-host", core.CORE_ALLOWED_DEV_DEPENDENCIES)
        for name in ("tokio", "rusqlite", "vizor-vault-store"):
            with self.subTest(dependency=name):
                self.assertEqual(core.validate_core_manifest({"dev_dependencies": {name: {}}}), [
                    {"package": name, "features": [], "reason": "unreviewed dev-dependency in the signer test lane"}])

    def test_current_core_manifest_dev_dependencies_pass_the_allowlist(self):
        metadata = json.loads(subprocess.check_output(
            ["cargo", "metadata", "--locked", "--offline", "--no-deps", "--format-version", "1"],
            cwd=Path(__file__).resolve().parents[1], text=True))
        package = next(item for item in metadata["packages"] if item["name"] == "vizor-vault-core")
        dev = {item["name"] for item in package["dependencies"] if item.get("kind") == "dev"}
        self.assertEqual(dev - core.CORE_ALLOWED_DEV_DEPENDENCIES, set())

    def test_core_keeps_the_existing_upstream_validation_dependencies(self):
        self.assertEqual(core.validate_core_manifest({"dependencies": {"orchard": {}, "sapling": {}, "pczt": {}, "sha2": {}, "zeroize": {}}}), [])

    def inspect_core_metadata(self, dependencies, tree):
        metadata = {"packages": [{"name": "vizor-vault-core", "dependencies": dependencies, "features": {}}]}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with mock.patch.object(core, "ROOT", root), \
                    mock.patch.object(core.subprocess, "check_output", side_effect=[tree, json.dumps(metadata)]), \
                    contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                status = core.main()
            report = json.loads((root / "artifacts/signer-boundary.json").read_text())
        return status, report

    def test_metadata_checks_package_identity_and_local_alias(self):
        names = sorted(core.CORE_FORBIDDEN_DIRECT - {"sha2_secret"})
        cases = [(name, "local_alias", name) for name in names]
        cases.append(("sha2", "sha2_secret", "sha2_secret"))
        for name, alias, expected in cases:
            with self.subTest(package=name, alias=alias):
                status, report = self.inspect_core_metadata(
                    [{"name": name, "rename": alias, "features": []}],
                    f"vizor-vault-core v0.1.0|\n{name} v0.1.0|\n",
                )
                self.assertEqual(status, 1)
                self.assertIn({"package": expected, "features": [],
                               "reason": "custody-only direct dependency"}, report["violations"])

    def test_upstream_crypto_stays_allowed_without_direct_custody_dependency(self):
        status, report = self.inspect_core_metadata(
            [{"name": "orchard", "rename": "validation", "features": []},
             {"name": "sha2", "rename": "public_digest", "features": []}],
            "vizor-vault-core v0.1.0|\norchard v5.4.0|\ngetrandom v0.4.3|\nsubtle v2.6.1|\nsha2 v0.10.9|\n",
        )
        self.assertEqual(status, 0)
        self.assertEqual(report["violations"], [])

    def test_halo2_requires_the_complete_device_only_graph(self):
        tree = (
            "zakura-halo2-proofs v8|unstable-hinoki (*)\n"
            "zakura-halo2-gadgets v8|unstable-hinoki\n"
            "zakura-hinoki v0.6|device-prover\n"
            "zakura-orchard-legacy v8|device-prover,std\n"
            "zakura-orchard v8|backend-halo2,hardware-wallet,key-switch-device,std,wallet,zip32-addresses\n"
        )
        self.assertEqual(core.device_only_packages(tree), {"zakura-halo2-gadgets", "zakura-halo2-proofs"})
        for extra in ("batch", "circuit", "prover", "std"):
            self.assertFalse(core.device_only_packages(tree.replace("unstable-hinoki", f"unstable-hinoki,{extra}")))
        for line in tree.splitlines(keepends=True):
            self.assertFalse(core.device_only_packages(tree.replace(line, "")))
        self.assertFalse(core.device_only_packages(tree + "zakura-halo2-proofs v8|std\n"))

    def test_mobile_requires_the_direct_store_edge(self):
        for dependencies in [[], ["vizor-vault-core"]]:
            with self.subTest(dependencies=dependencies), self.assertRaises(AssertionError):
                mobile.validate_mobile_privileges({"packages": [package("vizor-vault-mobile", dependencies)]}, {"vizor-vault-mobile", "vizor-vault-core"})

    def test_unreachable_fixture_host_does_not_gain_mobile_authority(self):
        metadata = {"packages": [package("vizor-vault-mobile", ["vizor-vault-core", "vizor-vault-store"]), package("vizor-vault-store", ["vizor-vault-core"]), package("vizor-vault-test-host", ["vizor-vault-store"])]}
        self.assertEqual(mobile.validate_mobile_privileges(metadata, {"vizor-vault-mobile", "vizor-vault-core", "vizor-vault-store"}), ["vizor-vault-mobile"])

    def test_another_reachable_consumer_is_rejected(self):
        metadata = {"packages": [package("vizor-vault-mobile", ["vizor-vault-store"]), package("vizor-vault-core", ["vizor-vault-store"])]}
        with self.assertRaises(AssertionError):
            mobile.validate_mobile_privileges(metadata, {"vizor-vault-mobile", "vizor-vault-store", "vizor-vault-core"})

    def test_store_is_not_a_common_forbidden_mobile_package(self):
        self.assertNotIn("vizor-vault-store", core.FORBIDDEN_PACKAGES)
        mobile.validate_bip39_features({"alloc", "unicode-normalization", "zeroize"})
        with self.assertRaises(AssertionError):
            mobile.validate_bip39_features({"alloc", "unicode-normalization"})


if __name__ == "__main__":
    unittest.main()
