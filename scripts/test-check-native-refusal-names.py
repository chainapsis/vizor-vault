#!/usr/bin/env python3
"""Mutated copies of the real tables that check-native-refusal-names.py must refuse."""

import importlib.util
from pathlib import Path
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
spec = importlib.util.spec_from_file_location("refusal_names", HERE / "check-native-refusal-names.py")
refusal_names = importlib.util.module_from_spec(spec)
spec.loader.exec_module(refusal_names)

FILES = (refusal_names.RUST, refusal_names.SWIFT_STORE, refusal_names.SWIFT_ROUND,
         refusal_names.KOTLIN_ROUND, refusal_names.KOTLIN_STORE, refusal_names.DART_ROUND)


def run(path=None, old=None, new=""):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for source in FILES:
            text = (ROOT / source).read_text()
            if source == path:
                assert text.count(old) == 1, f"{source}: {old!r}"
                text = text.replace(old, new)
            (root / source).parent.mkdir(parents=True, exist_ok=True)
            (root / source).write_text(text)
        try:
            return refusal_names.check(root)
        except ValueError as error:
            return [str(error)]


def expect(label, errors, fragment):
    if fragment is None:
        assert errors == [], f"{label}: {errors}"
    else:
        assert any(fragment in error for error in errors), f"{label}: {errors}"
    print("ok:", label)


expect("the current tables pass", run(), None)
expect("iOS round reports a refusal as native",
       run(refusal_names.SWIFT_ROUND, '    case .pqTransparentNotOwned: return "pq_transparent_not_owned"\n'),
       "errorCode spells .pqTransparentNotOwned (status 33) as 'native'")
expect("iOS maps no failure for a refusal",
       run(refusal_names.SWIFT_STORE, "    case 30: return .mixedPurpose\n"),
       "requestRefusal has no case for 30 (mixed_purpose)")
expect("Android maps a refusal to native",
       run(refusal_names.KOTLIN_ROUND, "33 to VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED",
           "33 to VaultFailureCode.NATIVE"),
       "vaultRequestRefusals maps 33 to 'native'")
expect("Android leaves a refusal out of its table",
       run(refusal_names.KOTLIN_ROUND, ", 33 to VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED"),
       "vaultRequestRefusals has no entry for 33 (pq_transparent_not_owned)")
expect("Android's review status map skips the table",
       run(refusal_names.KOTLIN_ROUND, "VaultFailureCode = vaultRequestRefusals[status] ?: when",
           "VaultFailureCode = when"),
       "statusCode does not read vaultRequestRefusals first")
expect("Android's finish event skips the table",
       run(refusal_names.KOTLIN_ROUND, "if (code in vaultRequestRefusals.values)",
           "if (code == VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED)"),
       "the finish event does not read vaultRequestRefusals")
expect("Android's round finish maps refusals to native",
       run(refusal_names.KOTLIN_STORE,
           "                status?.let(vaultRequestRefusals::get)?.let {\n"
           "                    throw VaultFailure(it, invalidatesViewing = status == 3)\n"
           "                }\n"),
       "prepareRoundSigning does not read vaultRequestRefusals")
expect("Flutter refuses a refusal's name",
       run(refusal_names.DART_ROUND, "  'mixed_purpose',\n"),
       "_stableErrorCodes leaves out mixed_purpose")
expect("Rust renames a refusal",
       run(refusal_names.RUST, 'Self::MixedPurpose => "mixed_purpose"', 'Self::MixedPurpose => "mixed_purposes"'),
       "Rust says 'mixed_purposes'")
sys.exit(0)
