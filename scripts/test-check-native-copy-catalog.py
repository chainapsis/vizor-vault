#!/usr/bin/env python3
"""Reject copy drift while preserving the original and R5 source oracles."""

from __future__ import annotations

import contextlib
import functools
import importlib.util
import io
import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "native_copy_catalog", ROOT / "scripts/check-native-copy-catalog.py"
)
assert SPEC and SPEC.loader
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)
ORIGINAL_OUTPUT = subprocess.check_output


class NativeCopyOracleTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-copy-oracle-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        manifest = json.loads(CHECK.MANIFEST.read_text())
        paths = set(manifest["currentSourceSha256"]) | {
            "scripts/fixtures/native-copy-catalog-v1.json",
            "scripts/fixtures/native-copy-catalog-r5.json",
        }
        for name in paths:
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, target)
        for name in ["ROOT", "MANIFEST", "R5_MANIFEST", "ANDROID_CATALOG", "IOS_CATALOG", "IOS_BINDINGS"]:
            original = getattr(CHECK, name)
            target = self.root if name == "ROOT" else self.root / original.relative_to(ROOT)
            patch = mock.patch.object(CHECK, name, target)
            patch.start()
            self.addCleanup(patch.stop)

        @functools.lru_cache(maxsize=None)
        def git_source(commit, path):
            return ORIGINAL_OUTPUT(["git", "show", f"{commit}:{path}"], cwd=ROOT, text=True)

        patch = mock.patch.object(CHECK, "git_show", git_source)
        patch.start()
        self.addCleanup(patch.stop)

        def git_output(*args, **kwargs):
            # Only immutable Git-object queries use the actual repository.
            return ORIGINAL_OUTPUT(*args, **{**kwargs, "cwd": ROOT})

        patch = mock.patch.object(CHECK.subprocess, "check_output", git_output)
        patch.start()
        self.addCleanup(patch.stop)

    def read_r5(self):
        return json.loads(CHECK.R5_MANIFEST.read_text())

    def write_r5(self, value):
        CHECK.R5_MANIFEST.write_text(json.dumps(value))

    def verify(self):
        with contextlib.redirect_stdout(io.StringIO()):
            return CHECK.main()

    def test_exact_integrated_oracles_pass(self):
        self.assertEqual(self.verify(), 0)

    def test_original_oracle_cannot_be_rewritten(self):
        CHECK.MANIFEST.write_text(CHECK.MANIFEST.read_text() + " ")
        with self.assertRaisesRegex(CHECK.VerificationError, "original native-copy manifest changed"):
            self.verify()

    def test_unreviewed_extra_key_is_rejected(self):
        text = CHECK.ANDROID_CATALOG.read_text().replace(
            "</resources>", '<string name="unreviewed_copy">Extra</string></resources>'
        )
        CHECK.ANDROID_CATALOG.write_text(text)
        with self.assertRaisesRegex(CHECK.VerificationError, "exact frozen shared key set"):
            self.verify()

    def test_r5_punctuation_drift_is_rejected(self):
        document = json.loads(CHECK.IOS_CATALOG.read_text())
        document["strings"]["native_passphrase_unlock_unavailable"]["localizations"]["en"]["stringUnit"]["value"] += "!"
        CHECK.IOS_CATALOG.write_text(json.dumps(document))
        with self.assertRaisesRegex(CHECK.VerificationError, "platform values differ"):
            self.verify()

    def test_current_source_fingerprint_cannot_be_dropped(self):
        value = self.read_r5()
        value["currentSourceSha256"].pop(next(iter(value["currentSourceSha256"])))
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "retain every frozen path"):
            self.verify()

    def test_reviewed_current_source_fingerprint_cannot_be_rewritten(self):
        value = self.read_r5()
        value["currentSourceSha256"]["app/ios/Runner/NativeCopy.swift"] = "0" * 64
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "migrated source changed"):
            self.verify()

    def test_added_key_requires_source_evidence(self):
        value = self.read_r5()
        key = "native_passphrase_unlock_unavailable"
        section = value["platforms"]["ios"]
        section["usedKeys"].remove(key)
        del section["entries"][key]
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "every R5 shared key requires"):
            self.verify()

    def test_r5_evidence_cannot_claim_an_absent_literal(self):
        value = self.read_r5()
        entry = value["platforms"]["ios"]["entries"]["native_passphrase_unlock_unavailable"]
        entry["baseEvidence"]["literals"][0]["value"] = "Different unavailable sentence."
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "base literal is absent"):
            self.verify()

    def test_retired_binding_must_be_an_original_entry(self):
        value = self.read_r5()
        value["retiredBindings"]["ios"] = ["not_a_catalog_key"]
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "not an original entry"):
            self.verify()

    def test_supplemental_only_binding_cannot_be_retired(self):
        value = self.read_r5()
        value["retiredBindings"]["ios"] = ["native_passphrase_unlock_unavailable"]
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "supplemental-only binding"):
            self.verify()

    def test_binding_cannot_be_superseded_and_retired(self):
        value = self.read_r5()
        value["retiredBindings"]["ios"] = ["native_passphrase_too_long"]
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "both superseded and retired"):
            self.verify()

    def test_retired_bindings_reject_duplicates_and_unsorted_lists(self):
        for retired in [
            ["native_phrase_expiry", "native_phrase_expiry"],
            ["native_recovery_time_remaining", "native_phrase_expiry"],
        ]:
            with self.subTest(retired=retired):
                value = self.read_r5()
                value["retiredBindings"]["ios"] = retired
                self.write_r5(value)
                with self.assertRaisesRegex(
                    CHECK.VerificationError, "sorted duplicate-free list"
                ):
                    self.verify()
                shutil.copyfile(
                    ROOT / "scripts/fixtures/native-copy-catalog-r5.json",
                    CHECK.R5_MANIFEST,
                )

    def test_retired_binding_must_be_absent_from_mapped_source(self):
        value = self.read_r5()
        manifest = json.loads(CHECK.MANIFEST.read_text())
        entry = manifest["platforms"]["ios"]["entries"]["native_phrase_expiry"]
        name = entry["sourceFiles"][0]
        path = self.root / name
        path.write_text(path.read_text() + f"\n// {entry['binding']}\n")
        value["currentSourceSha256"][name] = CHECK.sha256(path.read_bytes())
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "retired binding is still present"):
            self.verify()

    def test_retired_bindings_must_match_checker_approved_exact_sets(self):
        for platform in ("android", "ios"):
            with self.subTest(platform=platform, mutation="missing-approved-retirement"):
                value = self.read_r5()
                value["retiredBindings"][platform].remove("native_phrase_expiry")
                self.write_r5(value)
                with self.assertRaisesRegex(CHECK.VerificationError, "unapproved retirement set"):
                    self.verify()
                shutil.copyfile(
                    ROOT / "scripts/fixtures/native-copy-catalog-r5.json",
                    CHECK.R5_MANIFEST,
                )

        value = self.read_r5()
        manifest = json.loads(CHECK.MANIFEST.read_text())
        key = "native_phrase_warning"
        entry = manifest["platforms"]["ios"]["entries"][key]
        for name in entry["sourceFiles"]:
            path = self.root / name
            source = path.read_text()
            self.assertIn(entry["binding"], source)
            path.write_text(source.replace(entry["binding"], entry["binding"] + "Wrong"))
            value["currentSourceSha256"][name] = CHECK.sha256(path.read_bytes())
        value["retiredBindings"]["ios"] = sorted(
            [*value["retiredBindings"]["ios"], key]
        )
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "unapproved retirement set"):
            self.verify()

    def test_longer_property_name_does_not_satisfy_current_binding(self):
        value = self.read_r5()
        manifest = json.loads(CHECK.MANIFEST.read_text())
        entry = manifest["platforms"]["ios"]["entries"]["native_passphrase_unreadable"]
        for name in entry["sourceFiles"]:
            path = self.root / name
            path.write_text(path.read_text().replace(entry["binding"], entry["binding"] + "Wrong"))
            value["currentSourceSha256"][name] = CHECK.sha256(path.read_bytes())
        self.write_r5(value)
        with self.assertRaisesRegex(CHECK.VerificationError, "original active binding is absent"):
            self.verify()


if __name__ == "__main__":
    unittest.main()
