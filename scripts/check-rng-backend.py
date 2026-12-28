#!/usr/bin/env python3
"""Require the platform default getrandom backend in built mobile libraries.

Run this on the unstripped cargo outputs that `scripts/build-mobile-native.sh`
produces, `target/<triple>/release/libvizor_vault_mobile.{a,so}`, before packaging.
Custom-backend names are searched in the library bytes, which also covers
archive members that this llvm-nm cannot read (the prebuilt Rust standard
library carries newer LLVM bitcode than Xcode's llvm-nm). That search is only
meaningful on unstripped outputs: Android packaging strips `.symtab` from the
APK copy, so a packaged library can only supply the positive platform
evidence. `crates/vizor-vault-mobile/build.rs` separately refuses any
`getrandom_backend` cfg during the build itself. Only that build guard covers
getrandom 0.4's `extern_impl` backend, whose symbols have no fixed name.
"""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT = ROOT / "artifacts" / "rng-backend.json"
# getrandom 0.3 and 0.4 custom backends link `__getrandom_v03_custom`;
# 0.2's `register_custom_getrandom!` defines `__getrandom_custom`.
FORBIDDEN_SYMBOLS = ("__getrandom_v03_custom", "__getrandom_custom")
UNDEFINED_TYPES = {"U", "w", "v"}
FORMATS = {"ios": "mach-o", "android": "elf"}


def object_format(header):
    if header.startswith(b"\x7fELF"):
        return "elf"
    if header[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
        return "mach-o"
    return None


def library_format(data):
    """Classify a library, or the first object member of an ar archive."""
    if not data.startswith(b"!<arch>\n"):
        return object_format(data[:4])
    offset = 8
    while offset + 60 <= len(data):
        header = data[offset:offset + 60]
        name = header[:16].decode("ascii", "replace").strip()
        size = int(header[48:58].decode("ascii").strip())
        start = offset + 60
        body = data[start:start + size]
        if name.startswith("#1/"):
            name_length = int(name[3:])
            name = body[:name_length].rstrip(b"\0").decode("utf-8", "replace")
            body = body[name_length:]
        if name not in ("/", "//", "/SYM64/") and not name.startswith("__.SYMDEF"):
            return object_format(body[:4])
        offset = start + size + (size % 2)
    return None


def parse_nm(output):
    """Return (name, type) pairs from `llvm-nm -P` output."""
    symbols = []
    for line in output.splitlines():
        fields = line.split()
        if len(fields) >= 2 and not line.endswith(":"):
            symbols.append((fields[0], fields[1]))
    return symbols


def imported(symbols, name):
    return any(symbol.split("@", 1)[0] == name and kind in UNDEFINED_TYPES
               for symbol, kind in symbols)


def evaluate(platform, detected_format, symbols, data):
    """Return the evidence that proves the platform backend, or raise."""
    if detected_format != FORMATS[platform]:
        raise AssertionError(f"{platform} library is {detected_format}, not {FORMATS[platform]}")
    # Inspect the unstripped library before Android packaging or iOS dead stripping.
    if b"qr_bench" in data or any("qr_bench" in symbol for symbol, _ in symbols):
        raise AssertionError(f"{platform} library contains a QR bench entry point")
    custom = sorted({symbol for symbol, _ in symbols
                     if any(forbidden in symbol for forbidden in FORBIDDEN_SYMBOLS)}
                    | {forbidden for forbidden in FORBIDDEN_SYMBOLS if forbidden.encode() in data})
    if custom:
        raise AssertionError(f"custom getrandom backend symbols present: {custom}")
    if platform == "ios":
        if not imported(symbols, "_CCRandomGenerateBytes"):
            raise AssertionError("iOS library does not import CCRandomGenerateBytes")
        return ["imports CCRandomGenerateBytes"]
    evidence = []
    if imported(symbols, "getrandom"):
        evidence.append("imports libc getrandom")
    if imported(symbols, "dlsym") and b"getrandom\0" in data:
        evidence.append("resolves getrandom through dlsym")
    if not evidence:
        raise AssertionError("Android library has no libc getrandom path")
    return evidence


def find_nm(explicit):
    if explicit:
        return explicit
    try:
        return subprocess.check_output(["xcrun", "--find", "llvm-nm"], text=True,
                                       stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        pass
    found = shutil.which("llvm-nm")
    if found is None:
        raise SystemExit("llvm-nm not found; pass --nm")
    return found


def library_symbols(nm, path, detected_format):
    """Return readable symbols and the number of members llvm-nm rejected."""
    commands = [[nm, "-P", str(path)]]
    if detected_format == "elf" and path.suffix == ".so":
        commands.append([nm, "-P", "-D", str(path)])
    symbols = []
    unreadable = 0
    for command in commands:
        result = subprocess.run(command, capture_output=True, text=True)
        parsed = parse_nm(result.stdout)
        if result.returncode != 0 and not parsed:
            raise AssertionError(f"{' '.join(command)} failed: {result.stderr.strip()}")
        unreadable += sum(1 for line in result.stderr.splitlines() if ": error: " in line)
        symbols.extend(parsed)
    return symbols, unreadable


def parse_library(value):
    platform, separator, path = value.partition("=")
    if not separator or platform not in FORMATS or not path:
        raise argparse.ArgumentTypeError("use ios=PATH or android=PATH")
    return platform, Path(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", type=parse_library, action="append", required=True,
                        help="ios=PATH or android=PATH; repeat for each library")
    parser.add_argument("--nm", help="llvm-nm to use; defaults to xcrun, then PATH")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    args.output.unlink(missing_ok=True)
    nm = find_nm(args.nm)
    records = []
    for platform, path in args.library:
        data = path.read_bytes()
        detected_format = library_format(data)
        symbols, unreadable = library_symbols(nm, path, detected_format)
        evidence = evaluate(platform, detected_format, symbols, data)
        records.append({"platform": platform, "path": str(path),
                        "sha256": hashlib.sha256(data).hexdigest(), "evidence": evidence,
                        "nm_unreadable_members": unreadable})
    args.output.parent.mkdir(exist_ok=True)
    args.output.write_text(json.dumps({"result": "passed", "libraries": records,
        "scope": "unstripped cargo outputs; packaged libraries carry positive evidence only",
    }, indent=2) + "\n")
    print(f"getrandom: {len(records)} libraries use the platform default backend.")


if __name__ == "__main__":
    main()
