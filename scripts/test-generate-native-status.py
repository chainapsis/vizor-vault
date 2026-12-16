#!/usr/bin/env python3
"""Exercise stale files and rejected Rust contract mutations without compiling."""

import importlib.util
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('native_status', HERE / 'generate-native-status.py')
generator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generator)
SOURCE = (HERE.parent / generator.RUST).read_text()


class NativeStatusContract(unittest.TestCase):
    def test_checked_in_artifact_is_current(self):
        self.assertEqual(generator.check(HERE.parent), [])

    def test_absent_and_modified_output_are_stale(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / generator.RUST
            source.parent.mkdir(parents=True)
            source.write_text(SOURCE)
            self.assertTrue(generator.check(root))
            artifact = root / generator.DART
            artifact.parent.mkdir(parents=True)
            artifact.write_text(generator.render(SOURCE))
            self.assertEqual(generator.check(root), [])
            artifact.write_text(artifact.read_text().replace('pqTransparentNotOwned(33,', 'pqTransparentNotOwned(34,'))
            self.assertTrue(generator.check(root))

    def test_status_numbers_are_explicit_and_holes_are_not_filled(self):
        rows = generator.statuses(SOURCE)
        values = {value for _, value, _ in rows}
        self.assertEqual(len(rows), 30)
        self.assertEqual(set(range(34)) - values, {12, 17, 18, 32})
        self.assertIn(('UnsupportedSapling', 19, 'unsupported_address'), rows)

    def test_duplicate_number_is_rejected(self):
        with self.assertRaises(ValueError):
            generator.render(SOURCE.replace('PqTransparentNotOwned = 33,', 'PqTransparentNotOwned = 31,'))

    def test_implicit_discriminant_is_rejected(self):
        with self.assertRaises(ValueError):
            generator.render(SOURCE.replace('PqTransparentNotOwned = 33,', 'PqTransparentNotOwned,'))

    def test_expression_discriminant_is_rejected(self):
        with self.assertRaises(ValueError):
            generator.render(SOURCE.replace('PqTransparentNotOwned = 33,', 'PqTransparentNotOwned = 32 + 1,'))

    def test_missing_refusal_arm_is_rejected(self):
        with self.assertRaises(ValueError):
            generator.render(SOURCE.replace('            Self::PqTransparentNotOwned => "pq_transparent_not_owned",\n', ''))

    def test_new_variant_requires_an_explicit_refusal_policy(self):
        with self.assertRaises(ValueError):
            generator.render(SOURCE.replace('    Ok = 0,', '    NewStatus = 34,\n    Ok = 0,'))

    def test_name_drift_is_stale(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / generator.RUST
            source.parent.mkdir(parents=True)
            source.write_text(SOURCE.replace('=> "mixed_purpose"', '=> "mixed_purposes"'))
            artifact = root / generator.DART
            artifact.parent.mkdir(parents=True)
            artifact.write_text(generator.render(SOURCE))
            self.assertTrue(generator.check(root))


if __name__ == '__main__':
    unittest.main()
