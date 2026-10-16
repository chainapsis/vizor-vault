#!/usr/bin/env python3
"""Test full-source identity and destination guards with disposable Git."""

import hashlib
import json
import os
from pathlib import Path
import runpy
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
API = runpy.run_path(str(ROOT / "scripts/private-companion-source.py"))


def git(root, *arguments, text=True):
    return API["run_git"](list(arguments), cwd=root, text=text)


class SourceFixture:
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="private-source-test-", dir=ROOT / "artifacts")
        self.root = Path(self.temporary.name)
        self.source = self.root / "companion"
        self.source.mkdir()
        git(self.source, "init", "--quiet", "--initial-branch", API["BRANCH"])
        git(self.source, "config", "user.name", "Synthetic source test")
        git(self.source, "config", "user.email", "synthetic@example.invalid")
        (self.source / "tracked.txt").write_text("Synthetic public base history.\n")
        git(self.source, "add", ".")
        git(self.source, "commit", "--quiet", "-m", "test: create synthetic source base")
        self.base = git(self.source, "rev-parse", "HEAD").stdout.strip()
        script = self.source / "scripts/private-companion-pre-push.sh"
        script.parent.mkdir()
        script.write_text("#!/bin/sh\nexit 97\n")
        vector = self.source / "rust/src/wallet/offline/fixtures/account-vectors.json"
        vector.parent.mkdir(parents=True)
        vector.write_bytes((ROOT / "fixtures/companion-account/vectors.json").read_bytes())
        git(self.source, "add", ".")
        git(self.source, "commit", "--quiet", "-m", "test: commit synthetic private companion")
        git(self.source, "remote", "add", "origin", API["PRIVATE_URL"])
        hooks = self.source / ".git/private-companion-hooks"
        hooks.mkdir()
        hook = hooks / "pre-push"
        hook.write_bytes(script.read_bytes())
        hook.chmod(0o700)
        git(self.source, "config", "core.hooksPath", str(hooks))
        canonical = API["load_manifest"](ROOT / "integration/vizor/pairing.toml")
        self.poc_revision = canonical["poc_revision"]
        self.poc_tree = canonical["poc_tree"]
        self.provenance_hash = canonical["validation_snapshot_provenance_sha256"]
        self.fixture_hash = canonical["fixture_manifest_sha256"]
        for name in ("native_inventory_manifest_sha256", "native_inventory_sha256", "native_test_catalog_sha256", "sapling_spend_params_sha256", "sapling_output_params_sha256", "frozen_native_producer_index_sha256"):
            setattr(self, name, canonical[name])
        self.manifest = self.root / "pairing.toml"
        self.write_manifest()

    def write_manifest(self):
        runner = runpy.run_path(str(ROOT / "scripts/verify-vizor-integration.py"))
        self.record = {
            "schema_version": 3, "protocol_version": 1,
            "companion_repository": API["REPOSITORY"], "companion_branch": API["BRANCH"],
            "companion_revision": git(self.source, "rev-parse", "HEAD").stdout.strip(),
            "base_commit": self.base, "poc_revision": self.poc_revision,
            "poc_tree": self.poc_tree,
            "validation_snapshot_provenance_sha256": self.provenance_hash,
            "fixture_manifest_sha256": self.fixture_hash,
            "native_inventory_manifest_sha256": self.native_inventory_manifest_sha256,
            "native_inventory_sha256": self.native_inventory_sha256,
            "native_test_catalog_sha256": self.native_test_catalog_sha256,
            "sapling_spend_params_sha256": self.sapling_spend_params_sha256,
            "sapling_output_params_sha256": self.sapling_output_params_sha256,
            "frozen_native_producer_index_sha256": self.frozen_native_producer_index_sha256,
            "expected_tree": git(self.source, "rev-parse", "HEAD^{tree}").stdout.strip(),
            "poc_test_commands": [" ".join(command) for command in runner["POC_CHECKS"]],
            "vizor_test_commands": [" ".join(command) for command in runner["VIZOR_CHECKS"]],
        }
        self.manifest.write_text("\n".join(key + " = " + json.dumps(value) for key, value in self.record.items()) + "\n")

    def parsed(self):
        return API["validate_manifest"](self.manifest, API["load_manifest"](self.manifest))

    def tearDown(self):
        self.temporary.cleanup()


class SourceTests(unittest.TestCase):
    def setUp(self):
        self.fixture = SourceFixture()
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        self.source = self.fixture.source

    def verify(self):
        return API["validate_companion"](self.source, self.fixture.parsed())

    def test_accepts_exact_full_source_and_retains_base_history(self):
        result = self.verify()
        self.assertEqual(result["head"], self.fixture.record["companion_revision"])
        self.assertEqual(result["origin"], API["PRIVATE_URL"])
        self.assertEqual(result["branch"], API["BRANCH"])
        binding = API["validate_poc_binding"](
            self.fixture.poc_revision,
            self.fixture.poc_tree,
            self.fixture.fixture_hash,
        )
        self.assertEqual(binding["tree"], self.fixture.poc_tree)
        self.assertEqual(
            binding["historical_vector_manifest_sha256"],
            self.fixture.fixture_hash,
        )

    def test_rejects_patch_schema_unknown_fields_and_changed_identity(self):
        for key, value in [("schema_version", 2), ("schema_version", True),
                           ("patches", []), ("companion_repository", "chainapsis/vizor-wallet"),
                           ("companion_branch", "main"), ("companion_revision", "HEAD"),
                           ("poc_tree", "0" * 39),
                           ("validation_snapshot_provenance_sha256", "0" * 63)]:
            record = {**self.fixture.record, key: value}
            with self.subTest(key=key, value=value), self.assertRaises(API["SourceError"]):
                API["validate_manifest"](self.fixture.manifest, record)

    def test_rejects_public_fetch_push_and_extra_remotes(self):
        git(self.source, "remote", "set-url", "origin", "https://github.com/chainapsis/vizor-wallet.git")
        with self.assertRaises(API["SourceError"]):
            self.verify()
        git(self.source, "remote", "set-url", "origin", API["PRIVATE_URL"])
        git(self.source, "remote", "set-url", "--push", "origin", "https://github.com/chainapsis/vizor-wallet.git")
        with self.assertRaises(API["SourceError"]):
            self.verify()
        git(self.source, "config", "--unset-all", "remote.origin.pushurl")
        git(self.source, "remote", "add", "upstream", API["PRIVATE_URL"])
        with self.assertRaises(API["SourceError"]):
            self.verify()

    def test_rejects_dirty_untracked_changed_head_and_wrong_branch(self):
        path = self.source / "tracked.txt"
        original = path.read_bytes()
        path.write_text("Concurrent synthetic change.\n")
        with self.assertRaises(API["SourceError"]):
            self.verify()
        path.write_bytes(original)
        extra = self.source / "untracked.txt"
        extra.write_text("Uncommitted source.\n")
        with self.assertRaises(API["SourceError"]):
            self.verify()
        extra.unlink()
        git(self.source, "checkout", "--quiet", "-b", "synthetic-unsafe")
        with self.assertRaises(API["SourceError"]):
            self.verify()
        git(self.source, "checkout", "--quiet", API["BRANCH"])
        git(self.source, "commit", "--quiet", "--allow-empty", "-m", "test: change synthetic source head")
        with self.assertRaises(API["SourceError"]):
            self.verify()

    def test_rejects_hook_tampering_and_shared_objects(self):
        hook = self.source / ".git/private-companion-hooks/pre-push"
        original = hook.read_bytes()
        hook.write_text("#!/bin/sh\nexit 0\n")
        with self.assertRaises(API["SourceError"]):
            self.verify()
        hook.write_bytes(original)
        alternates = self.source / ".git/objects/info/alternates"
        alternates.write_text("/synthetic/outside/objects\n")
        with self.assertRaises(API["SourceError"]):
            self.verify()

    def test_rejects_symlinked_source_and_canonical_binding_substitution(self):
        alias = self.fixture.root / "source-alias"
        alias.symlink_to(self.source, target_is_directory=True)
        with self.assertRaises(API["SourceError"]):
            API["validate_companion"](alias, self.fixture.parsed())
        with self.assertRaises(API["SourceError"]):
            API["validate_poc_binding"](
                self.fixture.poc_revision,
                "0" * 40,
                self.fixture.fixture_hash,
            )
        with self.assertRaises(API["SourceError"]):
            API["validate_poc_binding"](
                self.fixture.poc_revision,
                self.fixture.poc_tree,
                "0" * 64,
            )

    def test_fallback_parser_rejects_tables_and_duplicate_fields(self):
        parsed = API["parse_fallback_toml"](self.fixture.manifest.read_text())
        self.assertEqual(parsed, self.fixture.record)
        for suffix in ["\n[[patches]]\n", '\nschema_version = 2\n']:
            with self.assertRaises(API["SourceError"]):
                API["parse_fallback_toml"](self.fixture.manifest.read_text() + suffix)

    def test_rejects_hidden_index_flags_and_hashes_actual_working_bytes(self):
        path = self.source / "tracked.txt"
        original = path.read_bytes()
        before = API["working_source_digest"](self.source)
        for flag, clear in [("--assume-unchanged", "--no-assume-unchanged"),
                            ("--skip-worktree", "--no-skip-worktree")]:
            git(self.source, "update-index", flag, "tracked.txt")
            path.write_bytes(original.replace(b"Synthetic", b"Different", 1))
            self.assertEqual(git(self.source, "status", "--porcelain").stdout, "")
            with self.assertRaises(API["SourceError"]):
                self.verify()
            path.write_bytes(original)
            git(self.source, "update-index", clear, "tracked.txt")
        details = path.stat()
        path.write_bytes(original.replace(b"Synthetic", b"Different", 1))
        os.utime(path, ns=(details.st_atime_ns, details.st_mtime_ns))
        self.assertNotEqual(API["working_source_digest"](self.source), before)
        with self.assertRaises(API["SourceError"]):
            API["working_source_digest"](self.source, require_index_match=True)

    def test_rejects_a_shallow_boundary_that_still_contains_the_base(self):
        (self.source / ".git/shallow").write_text(self.fixture.base + "\n")
        self.assertEqual(git(self.source, "merge-base", "--is-ancestor", self.fixture.base, "HEAD").returncode, 0)
        with self.assertRaises(API["SourceError"]):
            self.verify()


if __name__ == "__main__":
    unittest.main()
