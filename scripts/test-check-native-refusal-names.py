#!/usr/bin/env python3
"""Mutated copies must expose stale names and changed native action groups."""

import importlib.util
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
spec = importlib.util.spec_from_file_location('refusal_names', HERE / 'check-native-refusal-names.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)
FILES = (checker.RUST, checker.DART, checker.KOTLIN, checker.SWIFT, *checker.CONSUMERS)


def mutated(path=None, old=None, new=''):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for name in FILES:
            text = (ROOT / name).read_text()
            if path == name:
                assert text.count(old) == 1, (name, old)
                text = text.replace(old, new)
            output = root / name
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_text(text)
        try:
            return checker.check(root)
        except ValueError as error:
            return [str(error)]


class RefusalContract(unittest.TestCase):
    def test_current_contract(self):
        self.assertEqual(mutated(), [])

    def test_missing_kotlin_action_case(self):
        self.assertTrue(mutated(checker.KOTLIN,
            'val vaultRequestRefusalStatuses = setOf(1,', 'val vaultRequestRefusalStatuses = setOf('))

    def test_swift_translation_instead_of_raw_status(self):
        self.assertTrue(mutated(checker.SWIFT, 'return .rustStatus(status)', 'return .mixedPurpose'))

    def test_swift_missing_action_case(self):
        self.assertTrue(mutated(checker.SWIFT,
            'case 1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33:',
            'case 1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31:'))

    def test_duplicate_or_unregistered_native_status(self):
        for path in (checker.KOTLIN, checker.SWIFT):
            for extra in ('33', '32'):
                self.assertTrue(mutated(path, '31, 33', f'31, 33, {extra}'))

    def test_swift_early_return_cannot_bypass_membership(self):
        signature = 'static func requestRefusal(_ status: UInt32) -> Self? {'
        bypass = signature + '\n    if status == 32 { return .rustStatus(status) }'
        self.assertTrue(mutated(checker.SWIFT, signature, bypass))

    def test_duplicated_dart_name(self):
        path = next(iter(checker.CONSUMERS))
        self.assertTrue(mutated(path, 'final _stableErrorCodes = {',
            "final _stableErrorCodes = {\n  'mixed_purpose',"))

    def test_rust_name_drift(self):
        self.assertTrue(mutated(checker.RUST,
            'Self::MixedPurpose => "mixed_purpose"', 'Self::MixedPurpose => "mixed_purposes"'))

    def test_generated_wire_number_drift(self):
        self.assertTrue(mutated(checker.DART, 'pqTransparentNotOwned(33,', 'pqTransparentNotOwned(34,'))


if __name__ == '__main__':
    unittest.main()
