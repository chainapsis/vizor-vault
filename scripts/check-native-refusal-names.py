#!/usr/bin/env python3
"""Check that Dart refusal-name sets derive from the generated native status table.

crates/vault-mobile/src/native_api/status_table.rs generates the table for every
platform and fails when a Rust status lacks a row or a generated file is stale.
This check covers the hand-written Dart sets that consume it: each must take its
refusal names from the generated table and must not spell one itself, with or
without the general-purpose channel's `vault_` prefix.
"""

import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
DART = Path('app/lib/core/native/generated/vault_native_status.dart')
CONSUMERS = {
    Path('app/lib/features/signing/native/signing_round_client.dart'):
        ('final _stableErrorCodes =', 'VaultNativeStatus.values'),
    Path('app/lib/features/scanning/native/unified_scan_client.dart'):
        ('final _stableUnifiedFailureCodes =', 'vaultUnifiedScanRefusalNames'),
    Path('app/lib/features/signing/state/shared_request_controller.dart'):
        ('final _responseFailureCodes =', 'VaultNativeStatus.values'),
    Path('app/lib/features/scanning/state/unified_scan_controller.dart'):
        ('static const _admittedSupportCodes =', 'vaultUnifiedScanRefusalNames'),
    Path('app/lib/core/native/credential_admission_failure.dart'):
        ('const credentialAdmissionCodes =', 'vaultCredentialAdmissionRefusalCodes'),
}


def body(text: str, marker: str) -> str:
    if text.count(marker) != 1:
        raise ValueError(f'expected one {marker!r}')
    at = text.index('{', text.index(marker))
    depth, end = 1, at + 1
    while depth and end < len(text):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        end += 1
    if depth:
        raise ValueError(f'unclosed block: {marker}')
    return text[at + 1:end - 1]


def refusal_names(text: str) -> set[str]:
    enum = body(text, 'enum VaultNativeStatus {')
    names = set(re.findall(r"'([a-z_]+)',?\s*\)[,;]", enum))
    if not names:
        raise ValueError(f'{DART}: no refusal names')
    for generated in ('vaultUnifiedScanRefusalNames', 'vaultCredentialAdmissionRefusalCodes'):
        if f'const {generated} = <String>{{' not in text:
            raise ValueError(f'{DART}: missing {generated}')
    return names


def check(root: Path) -> list[str]:
    errors = []
    names = refusal_names((root / DART).read_text())
    spellings = names | {f'vault_{name}' for name in names}
    for path, (marker, source) in CONSUMERS.items():
        block = body((root / path).read_text(), marker)
        if source not in block:
            errors.append(f'{path}: {marker} does not take refusal names from {source}')
        duplicated = spellings & set(re.findall(r"'([a-z_]+)'", block))
        if duplicated:
            errors.append(f'{path}: {marker} spells generated refusal names: {sorted(duplicated)}')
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
    print('PASS: Dart refusal-name sets derive from the generated native status table')
    return 0


if __name__ == '__main__':
    sys.exit(main())
