#!/usr/bin/env python3
"""Check that every platform names Rust's request refusals as Rust does.

Rust's VaultNativeStatus::refusal_name owns the name of each status a signing
request or round can end with for a reason of its own. A round reports that name
to Flutter, so each table that carries it must agree with Rust:

- Swift: IOSVaultFailure.requestRefusal maps every refusal status, and the round
  coordinator's errorCode spells the failure with Rust's name;
- Kotlin: SigningRoundAdapter.statusCode maps every refusal status to the failure
  whose lowercase name is Rust's, and roundRefusals lists exactly those failures;
- Dart: the signing round client accepts every name.

A refusal added in Rust and missed in one table makes that platform show generic
copy instead; that is how the unowned-key refusal first reached iOS.
"""

import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
RUST = Path("crates/vault-mobile/src/native_api.rs")
SWIFT_STORE = Path("app/ios/Runner/VaultStore.swift")
SWIFT_ROUND = Path("app/ios/Runner/SharedSpendCoordinator.swift")
KOTLIN_ROUND = Path("app/android/app/src/main/kotlin/com/keplr/vizor/vault/SigningRoundAdapter.kt")
DART_ROUND = Path("app/lib/features/signing/native/signing_round_client.dart")


def block(text: str, start: str, path: Path) -> str:
    """The brace-balanced body that follows the first line containing `start`."""
    at = text.find(start)
    if at < 0:
        raise ValueError(f"{path}: {start!r} not found")
    open_at = text.index("{", at)
    depth = 0
    for index in range(open_at, len(text)):
        depth += {"{": 1, "}": -1}.get(text[index], 0)
        if depth == 0:
            return text[open_at + 1:index]
    raise ValueError(f"{path}: {start!r} is not closed")


def paren_block(text: str, start: str, path: Path) -> str:
    """The parenthesised body that `start` opens."""
    at = text.find(start)
    if at < 0:
        raise ValueError(f"{path}: {start!r} not found")
    close = text.find(")\n", at + len(start))
    if close < 0:
        raise ValueError(f"{path}: {start!r} is not closed")
    return text[at + len(start):close]


def rust_refusals(text: str) -> dict[int, str]:
    numbers = dict(
        (name, int(value))
        for name, value in re.findall(r"^\s*([A-Z][A-Za-z0-9]*)\s*=\s*(\d+)\s*,",
                                      block(text, "pub enum VaultNativeStatus", RUST), re.M)
    )
    names = re.findall(r'Self::([A-Z][A-Za-z0-9]*)\s*=>\s*"([a-z_]+)"',
                       block(text, "pub const fn refusal_name", RUST))
    if not names:
        raise ValueError(f"{RUST}: refusal_name lists no names")
    refusals: dict[int, str] = {}
    for variant, name in names:
        if variant not in numbers:
            raise ValueError(f"{RUST}: refusal_name names unknown status {variant}")
        refusals[numbers[variant]] = name
    return refusals


def check(root: Path) -> list[str]:
    errors: list[str] = []
    refusals = rust_refusals((root / RUST).read_text())
    names = set(refusals.values())

    # Swift: status -> failure, then failure -> the name the round reports.
    store = (root / SWIFT_STORE).read_text()
    swift_failure: dict[int, str] = {}
    for numbers, failure in re.findall(r"case\s+((?:\d+\s*,\s*)*\d+)\s*:\s*return\s+\.([A-Za-z0-9]+)",
                                       block(store, "static func requestRefusal", SWIFT_STORE)):
        for number in numbers.split(","):
            swift_failure[int(number)] = failure
    round_text = (root / SWIFT_ROUND).read_text()
    swift_name = dict(re.findall(r'case\s+\.([A-Za-z0-9]+)\s*:\s*return\s+"([a-z_]+)"',
                                 block(round_text, "private func errorCode", SWIFT_ROUND)))
    for status, name in sorted(refusals.items()):
        failure = swift_failure.get(status)
        if failure is None:
            errors.append(f"{SWIFT_STORE}: requestRefusal has no case for {status} ({name})")
        elif swift_name.get(failure) != name:
            errors.append(f"{SWIFT_ROUND}: errorCode spells .{failure} (status {status}) as "
                          f"{swift_name.get(failure, 'native')!r}, Rust says {name!r}")
    for status, failure in sorted(swift_failure.items()):
        if status not in refusals:
            errors.append(f"{SWIFT_STORE}: requestRefusal maps {status}, which Rust does not name a refusal")

    # Kotlin: status -> failure whose lowercase name is Rust's, and the refusal set.
    kotlin = (root / KOTLIN_ROUND).read_text()
    kotlin_failure: dict[int, str] = {}
    for numbers, failure in re.findall(r"^\s*((?:\d+\s*,\s*)*\d+)\s*->\s*(?:\{[^}]*?)?VaultFailureCode\.([A-Z0-9_]+)",
                                       block(kotlin, "private fun statusCode", KOTLIN_ROUND), re.M):
        for number in numbers.split(","):
            kotlin_failure[int(number)] = failure.lower()
    for status, name in sorted(refusals.items()):
        if kotlin_failure.get(status) != name:
            errors.append(f"{KOTLIN_ROUND}: statusCode maps {status} to "
                          f"{kotlin_failure.get(status, 'native')!r}, Rust says {name!r}")
    listed = {failure.lower() for failure in re.findall(
        r"VaultFailureCode\.([A-Z0-9_]+)", paren_block(kotlin, "private val roundRefusals = setOf(", KOTLIN_ROUND))}
    for name in sorted(names - listed):
        errors.append(f"{KOTLIN_ROUND}: roundRefusals leaves out {name}")
    for name in sorted(listed - names):
        errors.append(f"{KOTLIN_ROUND}: roundRefusals lists {name}, which Rust does not name a refusal")

    # Dart: the signing round client accepts every name.
    dart = (root / DART_ROUND).read_text()
    accepted = set(re.findall(r"'([a-z0-9_]+)'", block(dart, "const _stableErrorCodes = {", DART_ROUND)))
    for name in sorted(names - accepted):
        errors.append(f"{DART_ROUND}: _stableErrorCodes leaves out {name}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    try:
        errors = check(parser.parse_args().root.resolve())
    except ValueError as error:
        errors = [str(error)]
    for error in errors:
        print("FAIL:", error, file=sys.stderr)
    if errors:
        return 1
    print("PASS: Rust request refusal names agree with Swift, Kotlin and Dart")
    return 0


if __name__ == "__main__":
    sys.exit(main())
