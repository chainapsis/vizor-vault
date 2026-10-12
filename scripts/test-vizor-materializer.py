#!/usr/bin/env python3
"""Synthetic-repository tests for the private Vizor materializer."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "materialize-vizor-integration.py"
FIXTURE_PATH = "fixtures/ordinary-send/manifest.json"
UPSTREAM = "chainapsis/vizor-wallet"
HOOK_MARKER = "vizor-offline materializer: pushes are disabled"


def run(arguments: list[str], *, cwd: Path, check: bool = True, env=None, text=True):
    return subprocess.run(
        arguments,
        cwd=cwd,
        check=check,
        capture_output=True,
        text=text,
        env=env,
    )


def git(cwd: Path, *arguments: str, check: bool = True, env=None, text=True):
    return run(["git", *arguments], cwd=cwd, check=check, env=env, text=text)


class MaterializerTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vizor-materializer-test-")
        self.root = Path(self.temporary.name)
        self.source = self.root / "source"
        self.source.mkdir()
        git(self.source, "init", "--quiet")
        git(self.source, "config", "user.name", "Synthetic Vizor")
        git(self.source, "config", "user.email", "synthetic@example.invalid")
        git(self.source, "remote", "add", "origin", "https://github.com/chainapsis/vizor-wallet.git")

        (self.source / "tracked.txt").write_text("public base\n", encoding="utf-8")
        (self.source / "asset.bin").write_bytes(bytes(range(64)))
        git(self.source, "add", "tracked.txt", "asset.bin")
        git(self.source, "commit", "--quiet", "-m", "base")
        self.base = git(self.source, "rev-parse", "HEAD").stdout.strip()
        self.base_tree = git(self.source, "rev-parse", "HEAD^{tree}").stdout.strip()

        (self.source / "tracked.txt").write_text("private integration one\n", encoding="utf-8")
        (self.source / "asset.bin").write_bytes(bytes(reversed(range(64))))
        git(self.source, "add", "tracked.txt", "asset.bin")
        git(self.source, "commit", "--quiet", "-m", "private integration one")
        self.commit_one = git(self.source, "rev-parse", "HEAD").stdout.strip()
        self.tree_one = git(self.source, "rev-parse", "HEAD^{tree}").stdout.strip()
        self.patch_one_bytes = git(
            self.source,
            "format-patch", "--stdout", "--full-index", "--binary", "-1", self.commit_one,
            text=False,
        ).stdout

        (self.source / "tracked.txt").write_text("private integration two\n", encoding="utf-8")
        (self.source / "second.txt").write_text("second private change\n", encoding="utf-8")
        git(self.source, "add", "tracked.txt", "second.txt")
        git(self.source, "commit", "--quiet", "-m", "private integration two")
        self.commit_two = git(self.source, "rev-parse", "HEAD").stdout.strip()
        self.tree_two = git(self.source, "rev-parse", "HEAD^{tree}").stdout.strip()
        self.patch_two_bytes = git(
            self.source,
            "format-patch", "--stdout", "--full-index", "--binary", "-1", self.commit_two,
            text=False,
        ).stdout
        git(self.source, "reset", "--quiet", "--hard", self.base)

        self.bundle = self.root / "bundle"
        self.patches = self.bundle / "patches"
        self.patches.mkdir(parents=True)
        self.patch_one = self.patches / "0001-private.patch"
        self.patch_one.write_bytes(self.patch_one_bytes)
        self.manifest = self.bundle / "pairing.toml"
        self.destination = self.root / "destination"

        self.poc_revision = git(ROOT, "rev-parse", "HEAD").stdout.strip()
        fixture = git(ROOT, "show", f"{self.poc_revision}:{FIXTURE_PATH}", text=False).stdout
        self.fixture_hash = hashlib.sha256(fixture).hexdigest()
        self.write_manifest()

    def tearDown(self):
        self.temporary.cleanup()

    def write_manifest(
        self,
        *,
        base=None,
        tree=None,
        fixture_hash=None,
        upstream=UPSTREAM,
        patches=None,
        patch_hashes=None,
    ):
        patch_paths = patches or [self.patch_one]
        hashes = patch_hashes or [hashlib.sha256(path.read_bytes()).hexdigest() for path in patch_paths]
        lines = [
            "schema_version = 1",
            "protocol_version = 1",
            f"upstream = {json.dumps(upstream)}",
            f"base_commit = {json.dumps(base or self.base)}",
            f"poc_revision = {json.dumps(self.poc_revision)}",
            f"fixture_manifest_sha256 = {json.dumps(fixture_hash or self.fixture_hash)}",
            f"expected_tree = {json.dumps(tree or self.tree_one)}",
            'poc_test_commands = ["cargo test --locked -p seal-protocol"]',
            'vizor_test_commands = ["fvm flutter test --dart-define=VIZOR_FORM_FACTOR=mobile"]',
        ]
        for path, digest in zip(patch_paths, hashes):
            try:
                relative = path.relative_to(self.bundle).as_posix()
            except ValueError:
                relative = str(path)
            lines.extend([
                "",
                "[[patches]]",
                f"path = {json.dumps(relative)}",
                f"sha256 = {json.dumps(digest)}",
            ])
        self.manifest.write_text("\n".join(lines) + "\n", encoding="utf-8")

    def materialize(self, *, destination=None, source=None, manifest=None, env=None):
        environment = dict(os.environ)
        if env:
            environment.update(env)
        return run(
            [
                sys.executable,
                str(SCRIPT),
                "--manifest", str(manifest or self.manifest),
                "--source", str(source or self.source),
                "--destination", str(destination or self.destination),
            ],
            cwd=ROOT,
            check=False,
            env=environment,
        )

    def assert_failed_without_destination(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.destination.exists())

    def test_happy_path_applies_full_index_binary_patch_without_touching_source(self):
        source_head = git(self.source, "rev-parse", "HEAD").stdout
        source_status = git(self.source, "status", "--porcelain=v1", "--untracked-files=all").stdout
        source_remote = git(self.source, "config", "--local", "--get", "remote.origin.url").stdout

        result = self.materialize()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Integration checks were not executed", result.stdout)
        self.assertEqual(git(self.destination, "rev-parse", "HEAD^{tree}").stdout.strip(), self.tree_one)
        self.assertEqual((self.destination / "asset.bin").read_bytes(), bytes(reversed(range(64))))
        self.assertEqual(git(self.destination, "remote").stdout, "")
        self.assertFalse((self.destination / ".git" / "objects" / "info" / "alternates").exists())
        self.assertEqual(git(self.destination, "status", "--porcelain").stdout, "")
        self.assertEqual(git(self.source, "rev-parse", "HEAD").stdout, source_head)
        self.assertEqual(git(self.source, "status", "--porcelain=v1", "--untracked-files=all").stdout, source_status)
        self.assertEqual(git(self.source, "config", "--local", "--get", "remote.origin.url").stdout, source_remote)

    def test_bad_base_patch_hash_fixture_hash_and_patch_path_fail_preflight(self):
        cases = []
        self.write_manifest(base="0" * 40)
        cases.append(self.manifest.read_text())
        self.write_manifest(patch_hashes=["0" * 64])
        cases.append(self.manifest.read_text())
        self.write_manifest(fixture_hash="0" * 64)
        cases.append(self.manifest.read_text())
        self.write_manifest()
        cases.append(self.manifest.read_text().replace('path = "patches/0001-private.patch"', 'path = "../0001-private.patch"'))

        for index, manifest_text in enumerate(cases):
            with self.subTest(index=index):
                destination = self.root / f"rejected-{index}"
                self.manifest.write_text(manifest_text, encoding="utf-8")
                result = self.materialize(destination=destination)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(destination.exists())

    def test_unknown_version_and_boolean_version_are_rejected(self):
        valid = self.manifest.read_text(encoding="utf-8")
        cases = [
            valid.replace("protocol_version = 1", "protocol_version = 2"),
            valid.replace("protocol_version = 1", "protocol_version = true"),
            valid.replace("schema_version = 1", "schema_version = true"),
            valid + "unknown_binding = 1\n",
        ]

        for index, manifest_text in enumerate(cases):
            with self.subTest(index=index):
                destination = self.root / f"version-rejected-{index}"
                self.manifest.write_text(manifest_text, encoding="utf-8")
                result = self.materialize(destination=destination)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(destination.exists())

    def test_source_replace_ref_does_not_change_pinned_base_object(self):
        git(self.source, "replace", self.base, self.commit_one)

        result = self.materialize(env={"GIT_REPLACE_REF_BASE": "refs/hostile-replace/"})

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(git(self.destination, "rev-parse", "HEAD^{tree}").stdout.strip(), self.tree_one)
        self.assertEqual(git(self.destination, "remote").stdout, "")

    def test_wrong_result_tree_leaves_only_guarded_no_remote_destination(self):
        self.write_manifest(tree="f" * 40)
        result = self.materialize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(git(self.destination, "remote").stdout, "")
        hook = self.destination / ".git" / "materializer-hooks" / "pre-push"
        self.assertTrue(hook.is_file())
        self.assertIn(HOOK_MARKER, hook.read_text())
        self.assertEqual(git(self.destination, "rev-parse", "HEAD^{tree}").stdout.strip(), self.tree_one)

    def test_nonempty_destination_is_rejected_without_changes(self):
        self.destination.mkdir()
        marker = self.destination / "user-data.txt"
        marker.write_text("preserve me\n", encoding="utf-8")
        result = self.materialize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(marker.read_text(), "preserve me\n")
        self.assertEqual(list(self.destination.iterdir()), [marker])

    def test_existing_empty_destination_is_accepted(self):
        self.destination.mkdir()

        result = self.materialize()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(git(self.destination, "rev-parse", "HEAD^{tree}").stdout.strip(), self.tree_one)

    @unittest.skipUnless(hasattr(os, "symlink"), "symlinks unavailable")
    def test_manifest_patch_source_and_destination_symlinks_are_rejected(self):
        outside_patch = self.root / "outside.patch"
        outside_patch.write_bytes(self.patch_one_bytes)
        self.patch_one.unlink()
        self.patch_one.symlink_to(outside_patch)
        result = self.materialize()
        self.assert_failed_without_destination(result)

        self.patch_one.unlink()
        self.patch_one.write_bytes(self.patch_one_bytes)
        self.write_manifest()
        source_link = self.root / "source-link"
        source_link.symlink_to(self.source, target_is_directory=True)
        result = self.materialize(source=source_link)
        self.assert_failed_without_destination(result)

        destination_target = self.root / "destination-target"
        destination_target.mkdir()
        self.destination.symlink_to(destination_target, target_is_directory=True)
        result = self.materialize()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(list(destination_target.iterdir()), [])

    def test_canonical_upstream_identity_is_required(self):
        git(self.source, "remote", "set-url", "origin", "https://github.com/example/vizor-wallet.git")
        result = self.materialize()
        self.assert_failed_without_destination(result)

    def test_inherited_git_config_is_ignored_and_local_push_guard_wins(self):
        hostile_hooks = self.root / "hostile-hooks"
        hostile_hooks.mkdir()
        (hostile_hooks / "applypatch-msg").write_text("#!/bin/sh\nexit 88\n", encoding="utf-8")
        (hostile_hooks / "applypatch-msg").chmod(0o700)
        global_config = self.root / "global.gitconfig"
        global_config.write_text(f"[core]\n\thooksPath = {hostile_hooks}\n", encoding="utf-8")
        result = self.materialize(env={
            "GIT_CONFIG_GLOBAL": str(global_config),
            "GIT_CONFIG_COUNT": "1",
            "GIT_CONFIG_KEY_0": "core.hooksPath",
            "GIT_CONFIG_VALUE_0": str(hostile_hooks),
        })
        self.assertEqual(result.returncode, 0, result.stderr)

        sink = self.root / "sink.git"
        git(self.root, "init", "--quiet", "--bare", str(sink))
        git(self.destination, "remote", "add", "sink", str(sink))
        push_environment = dict(os.environ)
        push_environment["GIT_CONFIG_GLOBAL"] = str(global_config)
        pushed = git(
            self.destination,
            "push", "sink", "HEAD:refs/heads/private",
            check=False,
            env=push_environment,
        )
        self.assertNotEqual(pushed.returncode, 0)
        self.assertIn(HOOK_MARKER, pushed.stderr)
        self.assertEqual(git(sink, "show-ref", check=False).stdout, "")

    def test_partial_apply_aborts_to_base_inside_guarded_destination(self):
        patch_two = self.patches / "0002-private.patch"
        corrupted = self.patch_two_bytes.replace(
            b"-private integration one", b"-content that is not in the base",
            1,
        )
        self.assertNotEqual(corrupted, self.patch_two_bytes)
        patch_two.write_bytes(corrupted)
        self.write_manifest(patches=[self.patch_one, patch_two], tree=self.tree_two)

        result = self.materialize()

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(git(self.destination, "remote").stdout, "")
        self.assertEqual(git(self.destination, "rev-parse", "HEAD").stdout.strip(), self.base)
        self.assertEqual(git(self.destination, "status", "--porcelain").stdout, "")
        self.assertFalse((self.destination / ".git" / "rebase-apply").exists())
        hook = self.destination / ".git" / "materializer-hooks" / "pre-push"
        self.assertIn(HOOK_MARKER, hook.read_text())

    def test_patch_cannot_introduce_symlink(self):
        git(self.source, "checkout", "--quiet", "--detach", self.base)
        (self.source / "linked-secret").symlink_to("tracked.txt")
        git(self.source, "add", "linked-secret")
        git(self.source, "commit", "--quiet", "-m", "add symlink")
        commit = git(self.source, "rev-parse", "HEAD").stdout.strip()
        symlink_patch = self.patches / "0001-symlink.patch"
        symlink_patch.write_bytes(git(
            self.source,
            "format-patch", "--stdout", "--full-index", "--binary", "-1", commit,
            text=False,
        ).stdout)
        self.write_manifest(patches=[symlink_patch], tree=git(self.source, "rev-parse", "HEAD^{tree}").stdout.strip())
        result = self.materialize()
        self.assert_failed_without_destination(result)


if __name__ == "__main__":
    unittest.main(verbosity=2)
