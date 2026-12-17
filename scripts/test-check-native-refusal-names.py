#!/usr/bin/env python3
"""Mutated copies must expose a Dart refusal set that no longer derives from the generated table."""

import importlib.util
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
spec = importlib.util.spec_from_file_location('refusal_names', HERE / 'check-native-refusal-names.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)
FILES = (checker.DART, *checker.CONSUMERS)
ADMISSION = Path('app/lib/core/native/credential_admission_failure.dart')
SCAN = Path('app/lib/features/scanning/state/unified_scan_controller.dart')
SIGNING = Path('app/lib/features/signing/native/signing_round_client.dart')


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


class RefusalSets(unittest.TestCase):
    def test_current_contract(self):
        self.assertEqual(mutated(), [])

    def test_duplicated_bare_name(self):
        self.assertTrue(mutated(SIGNING, 'final _stableErrorCodes = {',
            "final _stableErrorCodes = {\n  'mixed_purpose',"))

    def test_duplicated_prefixed_name(self):
        self.assertTrue(mutated(ADMISSION, "  'vault_native_status',\n",
            "  'vault_native_status',\n  'vault_mixed_purpose',\n"))

    def test_hand_written_set_instead_of_generated(self):
        self.assertTrue(mutated(SCAN, '    ...vaultUnifiedScanRefusalNames,\n', "    'orchard_inflow',\n"))
        self.assertTrue(mutated(ADMISSION, '  ...vaultCredentialAdmissionRefusalCodes,\n', ''))

    def test_generated_set_removed(self):
        self.assertTrue(mutated(checker.DART, 'const vaultUnifiedScanRefusalNames = <String>{',
            'const vaultScanNames = <String>{'))


if __name__ == '__main__':
    unittest.main()
