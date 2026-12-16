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


def copy_sources(root):
    for path in (generator.RUST, generator.KOTLIN, generator.SWIFT):
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_bytes((HERE.parent / path).read_bytes())


class NativeStatusContract(unittest.TestCase):
    def test_checked_in_artifact_is_current(self):
        self.assertEqual(generator.check(HERE.parent), [])

    def test_absent_and_modified_output_are_stale(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            copy_sources(root)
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

    def test_membership_is_pinned_independently_of_the_generator(self):
        actual = sorted(value for _, value, name in generator.statuses(SOURCE) if name is not None)
        self.assertEqual(actual, [1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33])

    def test_changed_number_regenerates_only_the_marked_native_regions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            copy_sources(root)
            generator.generate(root)
            (root / generator.RUST).write_text(SOURCE.replace('PqTransparentNotOwned = 33,',
                                                              'PqTransparentNotOwned = 34,'))
            self.assertEqual(len(generator.check(root)), 3)
            generator.generate(root)
            for path in (generator.KOTLIN, generator.SWIFT):
                original = (HERE.parent / path).read_bytes()
                self.assertEqual(original.count(b'31, 33'), 1)
                self.assertEqual((root / path).read_bytes(), original.replace(b'31, 33', b'31, 34'))
            self.assertEqual(generator.check(root), [])
            generator.generate(root)
            self.assertEqual(generator.check(root), [])

    def test_bad_markers_never_overwrite_any_file(self):
        for path in (generator.KOTLIN, generator.SWIFT):
            for marker in (generator.BEGIN, generator.END):
                for replacement in ('', marker + '\n' + marker, marker + ' misplaced'):
                    with self.subTest(path=path, marker=marker, replacement=replacement), tempfile.TemporaryDirectory() as directory:
                        root = Path(directory)
                        copy_sources(root)
                        file = root / path
                        file.write_text(file.read_text().replace(marker, replacement))
                        (root / generator.RUST).write_text(SOURCE.replace('PqTransparentNotOwned = 33,',
                                                                          'PqTransparentNotOwned = 34,'))
                        before = [(root / p).read_bytes() for p in (generator.KOTLIN, generator.SWIFT)]
                        with self.assertRaises(ValueError):
                            generator.generate(root)
                        self.assertFalse((root / generator.DART).exists())
                        self.assertEqual(before, [(root / p).read_bytes() for p in (generator.KOTLIN, generator.SWIFT)])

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
            copy_sources(root)
            source = root / generator.RUST
            source.write_text(SOURCE.replace('=> "mixed_purpose"', '=> "mixed_purposes"'))
            artifact = root / generator.DART
            artifact.parent.mkdir(parents=True)
            artifact.write_text(generator.render(SOURCE))
            self.assertTrue(generator.check(root))


if __name__ == '__main__':
    unittest.main()
