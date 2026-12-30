"""Exercise release gates without GitHub credentials or a registry upload."""

import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("release", Path(__file__).with_name("crate_release.py"))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.enter = patch.dict(os.environ, {
            "GITHUB_REPOSITORY": release.REPO, "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_REF": "refs/heads/main", "GITHUB_REF_PROTECTED": "true",
            "GITHUB_ACTOR": "alice", "GITHUB_TRIGGERING_ACTOR": "bob",
            "CRATE_PUBLISHERS": "alice bob", "GITHUB_SHA": "abc", "GITHUB_RUN_ID": "42",
        })
        self.enter.start()
        self.addCleanup(self.enter.stop)
        self.environment = {
            "can_admins_bypass": False,
            "protection_rules": [{"type": "required_reviewers", "prevent_self_review": True,
                                  "reviewers": [{"type": "User"}]}],
            "deployment_branch_policy": {"custom_branch_policies": True, "protected_branches": False},
        }
        self.rules = {"total_count": 1, "branch_policies": [{"type": "branch", "name": "main"}]}
        self.receipt = {"version": "1.0.0", "sha": "abc", "checksums": dict.fromkeys(release.PACKAGES, "hash")}
        self.record = {"checksum": "hash", "yanked": False, "trustpub_data": {
            "provider": "github", "repository": release.REPO, "run_id": 42, "sha": "abc"}}

    def access(self):
        responses = {
            "git/ref/heads/main": {"object": {"sha": "abc"}},
            "environments/crates-io": self.environment,
            "environments/crates-io/deployment-branch-policies": self.rules,
        }
        with patch.object(release, "github", side_effect=responses.__getitem__):
            release.access()

    def test_access(self):
        self.access()
        for key in ("GITHUB_ACTOR", "GITHUB_TRIGGERING_ACTOR", "CRATE_PUBLISHERS", "GITHUB_SHA",
                    "GITHUB_REPOSITORY", "GITHUB_REF", "GITHUB_REF_PROTECTED", "GITHUB_EVENT_NAME"):
            with self.subTest(key=key), patch.dict(os.environ, {key: "other"}), self.assertRaises(ValueError):
                self.access()

    def test_release_requires_main_for_dispatch_and_environment(self):
        for ref in ("refs/heads/develop", "refs/tags/main"):
            with self.subTest(ref=ref), patch.dict(os.environ, GITHUB_REF=ref), self.assertRaises(ValueError):
                self.access()
        with patch.dict(self.rules["branch_policies"][0], name="develop"), self.assertRaises(ValueError):
            self.access()

    def test_approval_may_not_be_bypassed(self):
        for obj, key, value in [(self.environment, "can_admins_bypass", True),
                                (self.environment, "protection_rules", []),
                                (self.environment["protection_rules"][0], "prevent_self_review", False),
                                (self.rules, "total_count", 2),
                                (self.rules["branch_policies"][0], "type", "tag")]:
            with self.subTest(key=key), patch.dict(obj, {key: value}), self.assertRaises(ValueError):
                self.access()

    def test_real_workspace(self):
        packages = json.loads(subprocess.check_output([
            "cargo", "metadata", "--format-version", "1", "--locked", "--no-deps"]))["packages"]
        release.release_version(packages)
        with self.assertRaises(ValueError):
            release.release_version(packages + [{"name": "other", "publish": None}])
        core = next(p for p in packages if p["name"] == release.CORE)
        next(d for d in core["dependencies"] if d["name"] == release.PROTOCOL)["req"] = "*"
        with self.assertRaises(ValueError):
            release.release_version(packages)

    def test_archive_rejects_dirty_wrong_commit_and_unexpected_files(self):
        for sha, dirty, path in [("abc", False, "src/lib.rs"), ("abc", True, "src/lib.rs"),
                                 ("other", False, "src/lib.rs"), ("abc", False, "fixtures/seed")]:
            with self.subTest(sha=sha, dirty=dirty, path=path), tempfile.TemporaryDirectory() as tmp:
                archive = Path(tmp) / "package.crate"
                git = json.dumps({"git": {"sha1": sha, "dirty": dirty}}).encode()
                with tarfile.open(archive, "w:gz") as tar:
                    for name, content in [(path, b""), (".cargo_vcs_info.json", git)]:
                        item = tarfile.TarInfo(f"{release.CORE}-1/{name}")
                        item.size = len(content)
                        tar.addfile(item, io.BytesIO(content))
                args = (archive, release.CORE, "1", "abc")
                if sha == "abc" and not dirty and path.startswith("src/"):
                    self.assertEqual(len(release.archive_hash(*args)), 64)
                else:
                    self.assertRaises(ValueError, release.archive_hash, *args)

    def plan(self, first, second):
        with patch.object(release, "registry", side_effect=[first, second]), patch.object(release.time, "sleep"):
            return release.pending(self.receipt)

    def test_retry_only_missing_packages_in_the_same_run(self):
        self.assertEqual(self.plan(None, None), "both")
        self.assertEqual(self.plan(self.record, None), "core")
        self.assertEqual(self.plan(self.record, self.record), "none")
        self.assertRaises(ValueError, self.plan, None, self.record)

    def test_refuse_unrelated_or_modified_publications(self):
        for field, value in [("checksum", "other"), ("yanked", True), ("trustpub_data", None)]:
            with patch.dict(self.record, {field: value}), self.assertRaises(ValueError):
                self.plan(self.record, None)
        for field in ("repository", "provider", "run_id", "sha"):
            with patch.dict(self.record["trustpub_data"], {field: "other"}), self.assertRaises(ValueError):
                self.plan(self.record, None)


if __name__ == "__main__":
    unittest.main(buffer=True)
