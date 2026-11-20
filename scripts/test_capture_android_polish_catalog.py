#!/usr/bin/env python3
"""Host-only collector planning/source admission checks; never imports adb tooling."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("catalog", ROOT / "scripts/capture-android-polish-catalog.py")
CATALOG = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CATALOG)


class CapturePreparationTests(unittest.TestCase):
    def test_existing_default_lanes_remain_eight(self):
        runs = CATALOG.capture_schedule()
        self.assertEqual(len(runs), 8)
        self.assertEqual({row[2] for row in runs}, {"polish-catalog", "polish-credential"})
        self.assertTrue(all(row[1] is None for row in runs))

    def test_theme_matrix_covers_opposite_os_and_dense_without_credential_lane(self):
        runs = CATALOG.capture_schedule(appearances=CATALOG.APPEARANCES, catalog_only=True)
        self.assertEqual(len(runs), 12)
        self.assertEqual(len(set(runs)), 12)
        self.assertEqual({row[2] for row in runs}, {"polish-catalog"})
        for theme in CATALOG.APPEARANCES:
            self.assertEqual({row[0] for row in runs if row[1] == theme}, set(CATALOG.PROFILES))

    def test_invalid_or_credential_theme_combinations_are_rejected(self):
        for kwargs in ({"appearances": ["light"]}, {"appearances": ["auto"], "catalog_only": True},
                       {"profiles": ["new-lane"]}, {"profiles": ["light", "light"]},
                       {"appearances": ["light", "light"], "catalog_only": True}):
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                CATALOG.capture_schedule(**kwargs)

    def source_packet(self, root):
        (root / "fixture.txt").write_text("public fixture\n")
        packet = {"head": "a" * 40, "tree": "b" * 40,
                  "files": {"fixture.txt": hashlib.sha256((root / "fixture.txt").read_bytes()).hexdigest()}}
        path = root / "packet.json"
        path.write_text(json.dumps(packet))
        return path

    def check_packet(self, root, path, dirty=b"", head=None, tracked=b"fixture.txt\0"):
        responses = [head or "a" * 40 + "\n", "b" * 40 + "\n", dirty, tracked]
        with patch.object(CATALOG.subprocess, "check_output", side_effect=responses):
            return CATALOG.verify_source_packet(root, path)

    def test_exact_clean_source_packet_is_admitted(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            result = self.check_packet(root, self.source_packet(root))
            self.assertEqual(result["count"], 1)
            self.assertEqual(result["head"], "a" * 40)

    def test_changed_head_dirty_source_hash_or_tracked_set_is_rejected(self):
        for change in ("head", "dirty", "hash", "tracked"):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as name:
                root = Path(name)
                path = self.source_packet(root)
                if change == "hash":
                    (root / "fixture.txt").write_text("changed\n")
                with self.assertRaises(AssertionError):
                    self.check_packet(root, path, dirty=b" M fixture.txt\n" if change == "dirty" else b"",
                                      head="c" * 40 if change == "head" else None,
                                      tracked=b"other.txt\0" if change == "tracked" else b"fixture.txt\0")

    def test_native_capture_has_security_omission_before_bitmap_allocation(self):
        source = (ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt").read_text()
        body = source.split("private fun runPolishCatalog", 1)[1].split("private fun runPolishCredentialCatalog", 1)[0]
        self.assertIn('id == "recovery-words" || words.any', body)
        refusal = body.index('"not captured for security: recovery words are visible"')
        self.assertLess(refusal, body.index("Bitmap.createBitmap"))
        self.assertIn("return@mainNow", body[refusal:body.index("Bitmap.createBitmap")])
        self.assertIn('record("remove-native-confirmation")', body)
        self.assertNotIn('record("remove-passcode")', body)


if __name__ == "__main__":
    unittest.main()
