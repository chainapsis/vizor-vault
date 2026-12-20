#!/usr/bin/env python3
"""Mechanically enforce repository invariants formerly stated only in prose."""
if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]

PROD_RUST_CRATES = ("vault-protocol", "vault-core", "vault-store", "vault-mobile")
RUST_STDIO_RE = re.compile(r"\b(?:println|eprintln|print|eprint|dbg)!")
RUST_FORBIDDEN_ALLOW_RE = re.compile(r"#!?\s*\[\s*allow\s*\(\s*(?:unsafe_code|clippy::all)\b")
DART_FORBIDDEN_PATTERNS = {
    "Clipboard": re.compile(r"\bClipboard\b"),
    "HttpClient": re.compile(r"\bHttpClient\b"),
    "Socket": re.compile(r"\b(?:Raw|Secure)?Socket\b"),
    "WebView": re.compile(r"\bWebView\b"),
    "print(": re.compile(r"(?<![A-Za-z0-9_])print\s*\("),
}
FORBIDDEN_TRACKED_EXTS = (".p12", ".keystore", ".jks", ".mobileprovision", ".pem", ".key", ".p8")


def strip_rust_tests(source):
    return source.split("#[cfg(test)]", 1)[0]


def strip_comments_and_strings_dart(source):
    return re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', " ", source, flags=re.S)


def is_rust_test_file(path):
    return (
        path.name == "tests.rs"
        or path.name.endswith("_tests.rs")
        or any(part == "tests" or part.endswith("_tests") for part in path.parts)
    )


ALLOWED_UNSAFE_ALLOW_PATHS = {"crates/vault-core/src/inline_key_slot.rs"}
ALLOWED_CRATE_ROOT_TEST_FILES = {
    "crates/vault-core/src/address_check_tests.rs",
    "crates/vault-core/src/round_validation_tests.rs",
    "crates/vault-protocol/src/owned_buffer_cleanup_tests.rs",
    "crates/vault-protocol/src/signing_capacity_tests.rs",
    "crates/vault-protocol/src/signing_request_cleanup_tests.rs",
    "crates/vault-store/src/one_time_tests.rs",
}


def check_rust_invariants(root):
    errors = []
    for crate, expected in (
        ("vault-protocol", "#![forbid(unsafe_code)]"),
        ("vault-core", "#![cfg_attr(not(test), deny(unsafe_code))]"),
    ):
        lib = root / "crates" / crate / "src" / "lib.rs"
        if not lib.is_file():
            errors.append(f"missing crate root: {lib.relative_to(root)}")
            continue
        if expected not in lib.read_text(encoding="utf-8"):
            errors.append(f"{lib.relative_to(root)}: missing {expected}")

    for crate in PROD_RUST_CRATES:
        src_dir = root / "crates" / crate / "src"
        if not src_dir.is_dir():
            continue
        for rs in sorted(src_dir.rglob("*.rs")):
            rel = rs.relative_to(root)
            if rs.parent == src_dir and rs.name.endswith("_tests.rs"):
                if rel.as_posix() not in ALLOWED_CRATE_ROOT_TEST_FILES:
                    errors.append(
                        f"{rel}: keep private unit tests inside their owning module (#[cfg(test)]) instead of a new crate-root *_tests.rs file"
                    )
            if is_rust_test_file(rel):
                continue
            prod = strip_rust_tests(rs.read_text(encoding="utf-8"))
            for match in RUST_STDIO_RE.finditer(prod):
                errors.append(f"{rel}: forbidden stdio/debug macro {match.group(0)} in production code")
            for match in RUST_FORBIDDEN_ALLOW_RE.finditer(prod):
                if rel.as_posix() in ALLOWED_UNSAFE_ALLOW_PATHS and "unsafe_code" in match.group(0):
                    continue
                errors.append(f"{rel}: forbidden lint suppression {match.group(0)}")
    return errors


def check_dart_invariants(root):
    errors = []
    lib_dir = root / "app" / "lib"
    if not lib_dir.is_dir():
        return errors
    for dart in sorted(lib_dir.rglob("*.dart")):
        rel = dart.relative_to(root)
        cleaned = strip_comments_and_strings_dart(dart.read_text(encoding="utf-8"))
        for label, pattern in DART_FORBIDDEN_PATTERNS.items():
            if pattern.search(cleaned):
                errors.append(f"{rel}: forbidden off-QR or stdout symbol {label}")
    return errors


def check_tracked_secrets(root):
    result = subprocess.run(
        ["git", "ls-files"],
        cwd=root,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(f"git ls-files failed: {result.stderr.strip()}")
    errors = []
    for path in result.stdout.splitlines():
        if path.lower().endswith(FORBIDDEN_TRACKED_EXTS):
            errors.append(f"{path}: tracked signing/provisioning/key asset is forbidden")
    return errors


def check(root):
    errors = []
    errors.extend(check_rust_invariants(root))
    errors.extend(check_dart_invariants(root))
    errors.extend(check_tracked_secrets(root))
    return errors


if __name__ == "__main__":
    found = check(ROOT)
    if found:
        sys.exit("\n".join(found))
    print("Verified Rust unsafe/stdio/lint boundaries, Dart QR-only channel boundary, and tracked key assets.")
