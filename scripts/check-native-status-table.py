#!/usr/bin/env python3
"""Check that each native status number means the same refusal in every language.

Rust's VaultNativeStatus owns the numbers, and no two statuses share one. The C
header must repeat every one of them exactly, so a new or renumbered status cannot
reach native code undeclared. Generated tables list every Rust status as an
explicit row (crates/vault-mobile/src/native_api/status_table.rs enforces that).
The remaining hand-written Kotlin `when` tables (`N -> VaultFailureCode.X`)
and Swift `switch status` tables (`case N: return .x`) may fold a status into a
broader failure, as 14 and 15 fold into Unavailable. But a table must not list a
number twice, and it must not map a status that has a failure of its own to the
failure named after another status: that is how two branches that gave one
number to different refusals would read after a merge. Dart receives failure
names, never numbers, so it has no table to compare.
"""

import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
RUST = Path("crates/vault-mobile/src/native_api.rs")
HEADER = Path("crates/vault-mobile/include/vault_mobile.h")
KOTLIN = Path("app/android/app/src/main/kotlin")
SWIFT = Path("app/ios/Runner")

KOTLIN_ROW = re.compile(r"^\s*((?:\d+\s*,\s*)*\d+)\s*->\s*VaultFailureCode\.([A-Z0-9_]+)\b")
SWIFT_ROW = re.compile(r"^\s*case\s+((?:\d+\s*,\s*)*\d+)\s*:\s*return\s+\.([A-Za-z0-9]+)\b")
KOTLIN_TABLE = re.compile(r"\bwhen\s*\(")
SWIFT_TABLE = re.compile(r"\bswitch\b[^{]*\bstatus\b")


def norm(name: str) -> str:
    return name.replace("_", "").lower()


def rust_statuses(text: str) -> dict[int, str]:
    body = re.search(r"pub enum VaultNativeStatus\s*\{(.*?)\n\}", text, re.S)
    if body is None:
        raise ValueError("VaultNativeStatus enum not found")
    numbers: dict[int, str] = {}
    for name, value in re.findall(r"^\s*([A-Z][A-Za-z0-9]*)\s*=\s*(\d+)\s*,", body.group(1), re.M):
        number = int(value)
        if number in numbers:
            raise ValueError(f"Rust status {number} is both {numbers[number]} and {name}")
        if name in numbers.values():
            raise ValueError(f"Rust status {name} has two numbers")
        numbers[number] = name
    if not numbers:
        raise ValueError("VaultNativeStatus has no variants")
    return numbers


def header_statuses(text: str) -> list[tuple[str, int]]:
    return [(name, int(value)) for name, value in re.findall(r"\bVAULT_STATUS_([A-Z0-9_]+)\s*=\s*(\d+)", text)]


def tables(path: Path, row: re.Pattern, table: re.Pattern) -> list[tuple[str, int, list[tuple[int, int, str]]]]:
    """Rows grouped by the nearest preceding table start; rows before any start are ignored."""
    found: dict[int, list[tuple[int, int, str]]] = {}
    start = 0
    for line_number, line in enumerate(path.read_text().splitlines(), 1):
        if table.search(line):
            start = line_number
        elif row is SWIFT_ROW and re.search(r"\bswitch\b", line):
            start = 0
        match = row.match(line)
        if match and start:
            for value in match.group(1).split(","):
                found.setdefault(start, []).append((int(value), line_number, match.group(2)))
    return [(str(path), start, rows) for start, rows in found.items()]


def check(root: Path) -> list[str]:
    errors: list[str] = []
    rust = rust_statuses((root / RUST).read_text())
    by_name = {norm(name): number for number, name in rust.items()}

    seen_header: dict[int, str] = {}
    for name, number in header_statuses((root / HEADER).read_text()):
        if by_name.get(norm(name)) != number:
            errors.append(f"{HEADER}: VAULT_STATUS_{name} = {number}, Rust says "
                          f"{by_name.get(norm(name), 'no such status')}")
        if number in seen_header:
            errors.append(f"{HEADER}: {number} is both {seen_header[number]} and {name}")
        seen_header[number] = name
    declared = {norm(name) for name, _ in header_statuses((root / HEADER).read_text())}
    for number, name in sorted(rust.items()):
        if norm(name) not in declared:
            constant = re.sub(r"(?<!^)(?=[A-Z])", "_", name).upper()
            errors.append(f"{HEADER}: header has no VAULT_STATUS_{constant} (Rust status {number})")

    every: list[tuple[str, int, list[tuple[int, int, str]]]] = []
    for path in sorted((root / KOTLIN).rglob("*.kt")):
        every += tables(path, KOTLIN_ROW, KOTLIN_TABLE)
    for path in sorted((root / SWIFT).glob("*.swift")):
        every += tables(path, SWIFT_ROW, SWIFT_TABLE)
    if not every:
        errors.append("no Kotlin or Swift status table found")

    # A status has a failure of its own when some table names a failure after it.
    failures = {norm(failure) for _, _, rows in every for _, _, failure in rows}
    for path, start, rows in every:
        listed: dict[int, int] = {}
        for number, line, failure in rows:
            where = f"{Path(path).relative_to(root)}:{line}"
            if number in listed:
                errors.append(f"{where}: status {number} is listed twice in the table at line {start} "
                              f"(first at line {listed[number]})")
            listed[number] = line
            named = by_name.get(norm(failure))
            own = rust.get(number)
            if named is not None and named != number and own is not None and norm(own) in failures:
                errors.append(f"{where}: status {number} ({own}) maps to {failure}, which is Rust status {named}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    errors = check(parser.parse_args().root.resolve())
    for error in errors:
        print("FAIL:", error, file=sys.stderr)
    if errors:
        return 1
    print("PASS: native status numbers agree across Rust, the C header, Kotlin and Swift")
    return 0


if __name__ == "__main__":
    sys.exit(main())
