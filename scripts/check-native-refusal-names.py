#!/usr/bin/env python3
"""Check generated refusal names and native numeric action classifications."""

import argparse
import importlib.util
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('native_status', Path(__file__).with_name('generate-native-status.py'))
generator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generator)
RUST = generator.RUST
DART = generator.DART
KOTLIN = Path('app/android/app/src/main/kotlin/com/keplr/vizor/vault/SigningRoundAdapter.kt')
SWIFT = Path('app/ios/Runner/VaultFailure.swift')
CONSUMERS = {
    Path('app/lib/features/signing/native/signing_round_client.dart'): '_stableErrorCodes',
    Path('app/lib/features/scanning/native/unified_scan_client.dart'): '_stableUnifiedFailureCodes',
    Path('app/lib/features/signing/state/shared_request_controller.dart'): '_responseFailureCodes',
}


def check(root: Path) -> list[str]:
    errors = generator.check(root)
    rows = generator.statuses((root / RUST).read_text())
    refusals = {value for _, value, name in rows if name is not None}
    names = {name for _, _, name in rows if name is not None}
    kotlin = (root / KOTLIN).read_text()
    match = re.search(r'val vaultRequestRefusalStatuses\s*=\s*setOf\(([\d,\s]+)\)', kotlin)
    values = [] if match is None else [int(value.strip()) for value in match[1].split(',') if value.strip()]
    if set(values) != refusals or len(values) != len(refusals):
        errors.append(f'{KOTLIN}: numeric refusal action group differs from Rust')
    if 'vaultRequestRefusals:' in kotlin:
        errors.append(f'{KOTLIN}: native status-to-display-name table remains')
    swift = generator.body((root / SWIFT).read_text(), 'static func requestRefusal')
    match = re.fullmatch(r'\s*switch status\s*\{\s*case ([\d,\s]+):\s*return \.rustStatus\(status\)\s*default:\s*return nil\s*\}\s*', swift)
    values = [] if match is None else [int(value.strip()) for value in match[1].split(',') if value.strip()]
    if set(values) != refusals or len(values) != len(refusals):
        errors.append(f'{SWIFT}: numeric refusal action group differs from Rust or translates names')
    for path, label in CONSUMERS.items():
        block = generator.body((root / path).read_text(), f'final {label} =')
        if 'VaultNativeStatus.values' not in block:
            errors.append(f'{path}: refusal names are not derived from the generated enum')
        literals = set(re.findall(r"'([a-z_]+)'", block))
        if names & literals:
            errors.append(f'{path}: duplicates generated refusal names: {sorted(names & literals)}')
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    try:
        errors = check(parser.parse_args().root.resolve())
    except (ValueError, OSError) as error:
        errors = [str(error)]
    if errors:
        print('\n'.join('FAIL: ' + error for error in errors), file=sys.stderr)
        return 1
    print('PASS: Rust refusal names have one generated owner; native action groups retain their numbers')
    return 0


if __name__ == '__main__':
    sys.exit(main())
