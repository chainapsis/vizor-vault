#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).with_name("cargo_native_cache.py")
SPEC = importlib.util.spec_from_file_location("cargo_native_cache", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
cache = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = cache
SPEC.loader.exec_module(cache)


class NativeCacheTests(unittest.TestCase):
    def checkout(self, parent: Path, name: str, source: bytes = b"fn fixture() {}\n") -> Path:
        root = parent / name
        (root / "rust/src").mkdir(parents=True)
        (root / "rust/Cargo.toml").write_text('[package]\nname="zcash_wallet"\nversion="0.1.0"\n')
        (root / "rust/Cargo.lock").write_text("version = 4\n")
        (root / "rust/src/lib.rs").write_bytes(source)
        return root

    def tool(self, parent: Path, name: str, value: bytes) -> Path:
        parent.mkdir(parents=True, exist_ok=True)
        path = parent / name
        path.write_bytes(value)
        return path

    def identity(
        self,
        root: Path,
        tools: Path,
        source_files=None,
        environment=None,
        rustc_bytes=b"rustc-binary",
    ):
        return cache.make_identity(
            root,
            source_files or ["rust/Cargo.toml", "rust/Cargo.lock", "rust/src/lib.rs"],
            rustc_path=self.tool(tools, "rustc", rustc_bytes),
            rustc_version="rustc 1.95.0 host-test",
            cargo_path=self.tool(tools, "cargo", b"cargo-binary"),
            cargo_version="cargo 1.95.0 host-test",
            environment=environment or {"RUSTUP_TOOLCHAIN": "1.95.0"},
        )

    def test_two_checkouts_share_target_only_after_identity_switch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = self.identity(self.checkout(root, "one"), root / "tools-one")
            second = self.identity(self.checkout(root, "two"), root / "tools-two")
            self.assertNotEqual(first.identity_sha256, second.identity_sha256)
            target = root / "shared-target"
            with cache.CacheLease(target, first) as lease:
                lease.commit()
            with cache.CacheLease(target, second) as lease:
                self.assertFalse(lease.reusable())
                commands = lease.prepare_commands(root / "two/rust/Cargo.toml", [
                    "rust_lib_zcash_wallet", "vault-core", "vault-protocol",
                ])
                self.assertEqual(commands[0].count("-p"), 3)
                self.assertEqual(commands[0][0], second.cargo_path)
                self.assertFalse(lease.marker.exists())

    def test_working_source_change_forces_only_local_package_clean(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            tools = root / "tools"
            original = self.identity(checkout, tools)
            target = root / "shared-target"
            with cache.CacheLease(target, original) as lease:
                self.assertFalse(lease.reusable())
                lease.commit()
                self.assertTrue(lease.reusable())
            (checkout / "rust/src/lib.rs").write_bytes(b"fn fixture_changed() {}\n")
            changed = self.identity(checkout, tools)
            self.assertNotEqual(original.identity_sha256, changed.identity_sha256)
            with cache.CacheLease(target, changed) as lease:
                self.assertEqual(lease.target, target)
                self.assertFalse(lease.reusable())
                command = lease.prepare_commands(
                    checkout / "rust/Cargo.toml",
                    ["rust_lib_zcash_wallet", "vault-core", "vault-protocol"],
                )
                self.assertFalse(lease.marker.exists())
                self.assertEqual(command[0][-6:], [
                    "-p", "rust_lib_zcash_wallet", "-p", "vault-core", "-p", "vault-protocol",
                ])
                self.assertNotIn("--release", command[0])

    def test_exact_verified_inputs_reuse_the_same_marker(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            tools = root / "tools"
            identity = self.identity(checkout, tools)
            with cache.CacheLease(root / "shared-target", identity) as lease:
                lease.commit()
                marker = json.loads(lease.marker.read_text())
                self.assertEqual(marker, cache.marker_value(identity))
            repeated = self.identity(checkout, tools)
            with cache.CacheLease(root / "shared-target", repeated) as lease:
                self.assertTrue(lease.reusable())
                self.assertEqual(lease.prepare_commands(
                    checkout / "rust/Cargo.toml", ["rust_lib_zcash_wallet"]
                ), [])

    def test_lock_toolchain_and_compiler_environment_are_identity_inputs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            tools = root / "tools"
            baseline = self.identity(checkout, tools)
            (checkout / "rust/Cargo.lock").write_text("version = 4\n# changed\n")
            lock_changed = self.identity(checkout, tools)
            flags_changed = self.identity(checkout, tools, environment={
                "RUSTFLAGS": "-Ctarget-cpu=native",
                "CARGO_PROFILE_TEST_DEBUG": "0",
                "CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER": "/usr/bin/clang",
            })
            tool_changed = self.identity(checkout, tools, rustc_bytes=b"different-rustc")
            (checkout / ".cargo").mkdir()
            (checkout / ".cargo/config.toml").write_text('[build]\nrustflags=["--cfg", "changed"]\n')
            config_changed = self.identity(checkout, tools)
            self.assertEqual(len({
                baseline.identity_sha256,
                lock_changed.identity_sha256,
                flags_changed.identity_sha256,
                tool_changed.identity_sha256,
                config_changed.identity_sha256,
            }), 5)

    def test_inventory_rejects_escape_symlink_and_missing_lock(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            (checkout / "rust/src/link.rs").symlink_to(checkout / "rust/src/lib.rs")
            outside = root / "outside"
            outside.mkdir()
            (outside / "escaped.rs").write_text("fn escaped() {}\n")
            (checkout / "rust/escaped-parent").symlink_to(outside, target_is_directory=True)
            for files in [
                ["../outside", "rust/Cargo.toml", "rust/Cargo.lock"],
                ["rust/Cargo.toml", "rust/src/lib.rs"],
                ["rust/Cargo.toml", "rust/Cargo.lock", "rust/src/link.rs"],
                ["rust/Cargo.toml", "rust/Cargo.lock", "rust/escaped-parent/escaped.rs"],
            ]:
                with self.subTest(files=files), self.assertRaises(cache.CacheError):
                    cache.source_digest(checkout, files)

    def test_filesystem_inventory_is_bounded_and_does_not_follow_symlinked_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = root / "canonical-poc"
            (checkout / "crates/host/src").mkdir(parents=True)
            (checkout / "Cargo.toml").write_text('[workspace]\nmembers=["crates/host"]\n')
            (checkout / "Cargo.lock").write_text("version = 4\n")
            (checkout / "crates/host/Cargo.toml").write_text(
                '[package]\nname="host"\nversion="0.1.0"\n'
            )
            (checkout / "crates/host/src/lib.rs").write_text("pub fn fixture() {}\n")
            outside = root / "outside"
            outside.mkdir()
            (outside / "not-source.rs").write_text("pub fn escaped() {}\n")
            (checkout / "crates/escaped").symlink_to(outside, target_is_directory=True)

            inventory = cache.filesystem_source_inventory(checkout, cache.POC_SOURCE)
            self.assertIn("Cargo.toml", inventory)
            self.assertIn("Cargo.lock", inventory)
            self.assertIn("crates/host/src/lib.rs", inventory)
            self.assertIn("crates/escaped", inventory)
            self.assertNotIn("crates/escaped/not-source.rs", inventory)
            with self.assertRaises(cache.CacheError):
                cache.source_digest(checkout, inventory, cache.POC_SOURCE)

    def test_cache_target_rejects_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            identity = self.identity(checkout, root / "tools")
            actual = root / "actual-target"
            actual.mkdir()
            linked = root / "linked-target"
            linked.symlink_to(actual, target_is_directory=True)
            with self.assertRaises(cache.CacheError):
                cache.CacheLease(linked, identity)

    def test_lease_lock_rejects_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            identity = self.identity(checkout, root / "tools")
            target = root / "shared-target"
            target.mkdir()
            outside = root / "outside-lock"
            outside.write_bytes(b"")
            target.with_name(".shared-target.vizor-native-cache.lock").symlink_to(outside)
            with self.assertRaises(cache.CacheError):
                cache.CacheLease(target, identity)

    def test_compiler_override_tools_are_resolved_or_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            tools = Path(directory)
            compiler = self.tool(tools, "compiler", b"compiler")
            linker = self.tool(tools, "linker", b"linker")
            compiler.chmod(0o700)
            linker.chmod(0o700)
            resolved = cache.compiler_override_executables({
                "PATH": str(tools),
                "CC": f"{compiler} -arch arm64",
                "CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER": str(linker),
            })
            self.assertEqual(resolved, sorted([compiler.resolve(), linker.resolve()]))
            with self.assertRaises(cache.CacheError):
                cache.compiler_override_executables({
                    "PATH": str(tools),
                    "RUSTC_WRAPPER": "missing-wrapper",
                })

    def test_companion_preparation_pins_environment_cleans_builds_and_marks_only_when_ready(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            identity = self.identity(checkout, root / "tools")
            target = root / "shared-target"
            pinned = {
                "RUSTUP_TOOLCHAIN": "1.95.0",
                "RUSTC": identity.rustc_path,
                "CARGO_TARGET_DIR": str(target),
                "CARGO_INCREMENTAL": "0",
            }
            events = []

            def collect(checkout_arg, environment, source_spec, files):
                events.append("identity")
                self.assertEqual(environment, pinned)
                return identity

            def pin(*_args):
                events.append("pin")
                return pinned

            def run(name, command, cwd, environment):
                events.append(name)
                self.assertEqual(cwd, checkout)
                self.assertEqual(environment, pinned)
                self.assertEqual(command[0], identity.cargo_path)

            metadata = {
                "workspace_members": ["root"],
                "packages": [{
                    "id": "root", "name": "rust_lib_zcash_wallet", "source": None,
                    "manifest_path": str(checkout / "rust/Cargo.toml"),
                }],
            }
            with patch.object(cache, "pin_cache_environment", side_effect=pin), \
                    patch.object(cache, "git_source_inventory", return_value=[
                        "rust/Cargo.toml", "rust/Cargo.lock", "rust/src/lib.rs",
                    ]), patch.object(cache, "collect_identity", side_effect=collect), \
                    patch.object(cache, "workspace_metadata", return_value=metadata), \
                    patch.object(cache, "require_identity_unchanged") as unchanged:
                prepared = cache.prepare_companion_cache(
                    checkout, target, {"RUSTUP_TOOLCHAIN": "1.95.0"},
                    "fixture::test", run,
                )
                try:
                    self.assertEqual(events, ["pin", "identity", "fixture-cache-clean", "fixture-host-build"])
                    self.assertFalse(prepared.lease.marker.exists())
                    clean = prepared.lease.prepare_commands(
                        checkout / "rust/Cargo.toml", prepared.packages,
                    )[0]
                    self.assertIn("--locked", clean)
                    self.assertIn("--offline", clean)
                    prepared.mark_ready()
                    self.assertEqual(unchanged.call_count, 3)
                    self.assertTrue(prepared.lease.marker.is_file())
                finally:
                    prepared.close()

    def test_helper_sha256_rehashes_the_loaded_file(self):
        with tempfile.TemporaryDirectory() as directory:
            copied = Path(directory) / "cargo_native_cache.py"
            copied.write_bytes(SCRIPT.read_bytes())
            name = "cargo_native_cache_rehash_test"
            spec = importlib.util.spec_from_file_location(name, copied)
            self.assertIsNotNone(spec)
            self.assertIsNotNone(spec.loader)
            loaded = importlib.util.module_from_spec(spec)
            sys.modules[name] = loaded
            try:
                spec.loader.exec_module(loaded)
                accepted = loaded.helper_sha256()
                copied.write_bytes(copied.read_bytes() + b"\n# post-import drift\n")
                self.assertNotEqual(loaded.helper_sha256(), accepted)
            finally:
                sys.modules.pop(name, None)

    def test_post_ready_verification_rejects_source_tool_and_helper_drift(self):
        for drift in ("source", "tool", "helper"):
            with self.subTest(drift=drift), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                checkout = self.checkout(root, "source")
                tools = root / "tools"
                rustc = self.tool(tools, "rustc", b"rustc-binary")
                cargo = self.tool(tools, "cargo", b"cargo-binary")
                target = root / "shared-target"
                files = ["rust/Cargo.toml", "rust/Cargo.lock", "rust/src/lib.rs"]
                environment = {
                    "RUSTUP_TOOLCHAIN": "1.95.0",
                    "RUSTC": str(rustc),
                    "CARGO_TARGET_DIR": str(target),
                }

                def snapshot(*_args, **_kwargs):
                    return cache.make_identity(
                        checkout,
                        files,
                        rustc_path=rustc,
                        rustc_version="rustc 1.95.0 host-test",
                        cargo_path=cargo,
                        cargo_version="cargo 1.95.0 host-test",
                        environment=environment,
                    )

                identity = snapshot()
                prepared = cache.PreparedCompanionCache(
                    checkout,
                    environment,
                    identity,
                    cache.CacheLease(target, identity),
                    ["rust_lib_zcash_wallet"],
                    cache.helper_sha256(),
                )
                try:
                    with patch.object(cache, "git_source_inventory", return_value=files), \
                            patch.object(cache, "collect_identity", side_effect=snapshot):
                        prepared.mark_ready()
                        self.assertTrue(prepared.lease.marker.is_file())
                        if drift == "source":
                            (checkout / "rust/src/lib.rs").write_text("fn drifted() {}\n")
                            context = patch.object(
                                cache, "helper_sha256", wraps=cache.helper_sha256,
                            )
                        elif drift == "tool":
                            rustc.write_bytes(b"drifted-rustc-binary")
                            context = patch.object(
                                cache, "helper_sha256", wraps=cache.helper_sha256,
                            )
                        else:
                            context = patch.object(
                                cache, "helper_sha256", return_value="0" * 64,
                            )
                        with context, self.assertRaises(cache.CacheError):
                            prepared.verify_unchanged()
                finally:
                    prepared.close()

    def test_metadata_selects_every_local_workspace_package_only(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = self.checkout(root, "source")
            manifests = {
                "root": checkout / "rust/Cargo.toml",
                "core": checkout / "rust/vendor/seal/crates/vault-core/Cargo.toml",
                "protocol": checkout / "rust/vendor/seal/crates/vault-protocol/Cargo.toml",
            }
            for key, path in manifests.items():
                if key != "root":
                    path.parent.mkdir(parents=True)
                    path.write_text(f'[package]\nname="vault-{key}"\nversion="0.1.0"\n')
            metadata = {
                "workspace_members": ["root", "core", "protocol"],
                "packages": [
                    {"id": "root", "name": "rust_lib_zcash_wallet", "source": None,
                     "manifest_path": str(manifests["root"])},
                    {"id": "core", "name": "vault-core", "source": None,
                     "manifest_path": str(manifests["core"])},
                    {"id": "protocol", "name": "vault-protocol", "source": None,
                     "manifest_path": str(manifests["protocol"])},
                    {"id": "registry", "name": "serde", "source": "registry+https://example.invalid",
                     "manifest_path": "/registry/serde/Cargo.toml"},
                ],
            }
            self.assertEqual(cache.local_workspace_packages(metadata, checkout), [
                "rust_lib_zcash_wallet", "vault-core", "vault-protocol",
            ])

    def test_canonical_poc_reuses_one_target_but_not_a_different_source(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = root / "canonical-poc"
            (checkout / "crates/vault-test-host/src").mkdir(parents=True)
            (checkout / "Cargo.toml").write_text('[workspace]\nmembers=["crates/vault-test-host"]\n')
            (checkout / "Cargo.lock").write_text("version = 4\n")
            source = checkout / "crates/vault-test-host/src/lib.rs"
            source.write_text("pub fn fixture() {}\n")
            tools = root / "tools"

            def identity():
                return cache.make_identity(
                    checkout,
                    ["Cargo.toml", "Cargo.lock", "crates/vault-test-host/src/lib.rs"],
                    rustc_path=self.tool(tools, "rustc", b"rustc-binary"),
                    rustc_version="rustc 1.95.0 host-test",
                    cargo_path=self.tool(tools, "cargo", b"cargo-binary"),
                    cargo_version="cargo 1.95.0 host-test",
                    environment={"RUSTUP_TOOLCHAIN": "1.95.0"},
                    source_spec=cache.POC_SOURCE,
                )

            target = root / "canonical-poc-integration-target"
            original = identity()
            with cache.CacheLease(target, original) as lease:
                lease.commit()
            source.write_text("pub fn changed_fixture() {}\n")
            changed = identity()
            with cache.CacheLease(target, changed) as lease:
                self.assertEqual(lease.target, target)
                self.assertFalse(lease.reusable())
                command = lease.prepare_commands(
                    checkout / "Cargo.toml", ["vault-core", "vault-protocol", "vault-test-host"]
                )
                self.assertEqual(command[0].count("-p"), 3)


if __name__ == "__main__":
    unittest.main()
