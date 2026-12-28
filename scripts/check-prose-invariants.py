#!/usr/bin/env python3
"""Mechanically enforce repository invariants formerly stated only in prose."""
if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]

PROD_RUST_CRATES = ("vizor-vault-protocol", "vizor-vault-core", "vizor-vault-store", "vizor-vault-mobile")
RUST_STDIO_RE = re.compile(r"\b(?:println|eprintln|print|eprint|dbg)!")
RUST_FORBIDDEN_ALLOW_RE = re.compile(
    r"\b(?:allow|expect|warn)\s*\([^)]*?\b(?:unsafe_code|clippy\s*::\s*all)\b", re.S)
NETWORK_CLIENT = re.compile(
    r"\b(?:URLSession\w*|NSURLSession\w*|URLRequest|NSURLConnection|NWConnection\w*|NWListener|"
    r"WebSocket\w*|OkHttp\w*|HttpClient\w*|HttpURLConnection|HttpsURLConnection|openConnection|"
    r"Socket|ServerSocket|DatagramSocket|TcpStream|TcpListener|UdpSocket|reqwest|ureq|hyper|"
    r"tungstenite|FirebaseAnalytics|SentrySDK|socket\s*\(|connect\s*\()")
DART_NETWORK_IMPORT = re.compile(
    r"""\b(?:import|export)\s+[^;]*?['"](?:dart:(?:io|html)|package:(?:http|web_socket_channel)(?:/[^'"]*)?)['"]""")
DART_FORBIDDEN_PATTERNS = {
    "Clipboard": re.compile(r"\bClipboard\b"),
    "network": re.compile(r"\b(?:WebSocket\w*|HttpServer|RawDatagramSocket|InternetAddress|NetworkInterface|ServerSocket|RawSecureSocket)\b"),
    "HttpClient": re.compile(r"\bHttpClient\b"),
    "Socket": re.compile(r"\b(?:Raw|Secure)?Socket\b"),
    "WebView": re.compile(r"\bWebView\b"),
    "print(": re.compile(r"(?<![A-Za-z0-9_])print\s*\("),
}
FORBIDDEN_TRACKED_EXTS = (".p12", ".keystore", ".jks", ".mobileprovision", ".pem", ".key", ".p8")


def rust_code(source):
    # Preserve delimiters in real expressions, not comments, strings or examples.
    return re.sub(r"""'(?:\\.|[^'\\\n])'|//[^\n]*|/\*.*?\*/|r(\#*)".*?"\1|"(?:\\.|[^"\\])*\"""", " ", source, flags=re.S)


def strip_rust_tests(source):
    # A cfg(test) item does not make following siblings test-only.
    start = re.compile(r"#\s*\[\s*cfg\s*\(\s*test\s*\)\s*\]\s*mod\s+\w+\s*\{")
    offset = 0
    while match := start.search(source, offset):
        depth = 1
        for brace in re.finditer(r"[{}]", source[match.end():]):
            depth += 1 if brace[0] == "{" else -1
            if depth == 0:
                source = source[:match.start()] + source[match.end()+brace.end():]
                offset = match.start()
                break
        else:
            raise ValueError("unbalanced test module")
    return source


def strip_comments_and_strings_dart(source):
    source = re.sub(r'(?s)("{3}|\x27{3}).*?\1', ' ', source)
    return re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', " ", source, flags=re.S)


def is_rust_test_file(path):
    return (
        path.name == "tests.rs"
        or path.name.endswith("_tests.rs")
        or any(part == "tests" or part.endswith("_tests") for part in path.parts)
    )


ALLOWED_UNSAFE_ALLOW_PATHS = {"crates/vizor-vault-core/src/inline_key_slot.rs"}
ALLOWED_CRATE_ROOT_TEST_FILES = {
    "crates/vizor-vault-core/src/address_check_tests.rs",
    "crates/vizor-vault-core/src/round_validation_tests.rs",
    "crates/vizor-vault-protocol/src/owned_buffer_cleanup_tests.rs",
    "crates/vizor-vault-protocol/src/signing_capacity_tests.rs",
    "crates/vizor-vault-protocol/src/signing_request_cleanup_tests.rs",
    "crates/vizor-vault-store/src/one_time_tests.rs",
}


def check_rust_invariants(root):
    errors = []
    for crate, expected in (
        ("vizor-vault-protocol", "#![forbid(unsafe_code)]"),
        ("vizor-vault-core", "#![cfg_attr(not(test), deny(unsafe_code))]"),
    ):
        lib = root / "crates" / crate / "src" / "lib.rs"
        if not lib.is_file():
            errors.append(f"missing crate root: {lib.relative_to(root)}")
            continue
        if not rust_code(lib.read_text(encoding="utf-8")).lstrip().startswith(expected):
            errors.append(f"{lib.relative_to(root)}: missing {expected}")

    manifest = root / "crates/vizor-vault-protocol/Cargo.toml"
    if manifest.exists() and not re.search(r'(?m)^\[lints\.rust\]\s+unsafe_code\s*=\s*"forbid"\s*$', manifest.read_text()):
        errors.append("vizor-vault-protocol: missing Cargo unsafe_code forbid")
    # Host-only fixture generators and the loopback simulator have their own
    # boundaries. New product crates must enter this scan automatically.
    roots = {root / "crates" / name for name in PROD_RUST_CRATES}
    for manifest in root.glob("**/Cargo.toml"):
        rel = manifest.relative_to(root)
        if set(rel.parts) & {"target", ".git", "artifacts", "build", ".dart_tool", ".fvm"}:
            continue
        if rel.parent.as_posix() not in {"crates/vizor-vault-simulator", "crates/vizor-vault-test-host"}:
            roots.add(manifest.parent)
    for crate in sorted(roots):
        src_dir = crate / "src"
        if not src_dir.is_dir():
            continue
        for rs in sorted(src_dir.rglob("*.rs")):
            rel = rs.relative_to(root)
            if rs.parent == src_dir and rs.name.endswith("_tests.rs"):
                if rel.as_posix() not in ALLOWED_CRATE_ROOT_TEST_FILES:
                    errors.append(
                        f"{rel}: keep private unit tests inside their owning module (#[cfg(test)]) instead of a new crate-root *_tests.rs file"
                    )
            code = rust_code(rs.read_text(encoding="utf-8"))
            # Check every file, including macro bodies and test-looking paths
            # which can be included as production modules with #[path].
            if rel.as_posix() in ALLOWED_UNSAFE_ALLOW_PATHS:
                code = re.sub(r"#\[allow\(unsafe_code\)\]\s*(?=pub\(crate\) fn as_ref\(&self\) -> &sapling::ProofGenerationKey)", "", code, count=1)
            for match in RUST_FORBIDDEN_ALLOW_RE.finditer(code):
                errors.append(f"{rel}: forbidden lint suppression {match.group(0)}")
            # Only explicit, strengthening uses are allowed, even inside
            # token trees where the lint level could be a macro argument.
            if re.search(r"\bunsafe_code\b", re.sub(r"\b(?:deny|forbid)\s*\(\s*unsafe_code\s*\)", "", code)):
                errors.append(f"{rel}: unapproved unsafe_code lint")
            # A production #[path] must not make a test-named file exempt.
            for path_decl in re.finditer(r'#\[path\s*=\s*"([^"]+)"\]\s*(?:#\[[^\]]+\]\s*)*(?:pub(?:\([^)]*\))?\s+)?mod\s+\w+\s*;', rs.read_text()):
                if rel.as_posix() != "crates/vizor-vault-store/src/test_support.rs" and not is_rust_test_file(rel) and is_rust_test_file(Path(path_decl[1])) and not re.search(
                        r"#\[cfg\(test\)\]\s*$", path_decl.string[:path_decl.start()]):
                    errors.append(f"{rel}: production reference to test path {path_decl[1]}")
            prod = strip_rust_tests(code)
            if not is_rust_test_file(rel):
                for match in RUST_STDIO_RE.finditer(prod):
                    errors.append(f"{rel}: forbidden stdio/debug macro {match.group(0)} in production code")
            for match in NETWORK_CLIENT.finditer(prod):
                errors.append(f"{rel}: network client {match[0]}")
    return errors


def check_native_network(root):
    # The host simulator is outside the four production crates. NWPathMonitor
    # observes interface status without opening a connection. This source gate
    # does not certify networking inside prebuilt frameworks or the engine.
    errors = []
    for base, suffix in (("app/android/app/src/main", "*.kt"), ("app/ios/Runner", "*.swift")):
        for path in sorted((root / base).rglob(suffix)):
            code = strip_comments_and_strings_dart(path.read_text(encoding="utf-8"))
            for match in NETWORK_CLIENT.finditer(code):
                errors.append(f"{path.relative_to(root)}: network client {match[0]}")
    return errors


def check_dart_invariants(root):
    errors = []
    lib_dir = root / "app" / "lib"
    if not lib_dir.is_dir():
        return errors
    for dart in sorted(lib_dir.rglob("*.dart")):
        rel = dart.relative_to(root)
        source = dart.read_text(encoding="utf-8")
        if DART_NETWORK_IMPORT.search(source):
            errors.append(f"{rel}: forbidden network import")
        cleaned = strip_comments_and_strings_dart(source)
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
    errors.extend(check_native_network(root))
    errors.extend(check_tracked_secrets(root))
    return errors


if __name__ == "__main__":
    found = check(ROOT)
    if found:
        sys.exit("\n".join(found))
    print("Verified Rust unsafe/stdio/lint boundaries, Dart QR-only channel boundary, and tracked key assets.")
