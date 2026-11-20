#!/usr/bin/env python3
"""Regress built-library RNG backend inspection without invoking a toolchain."""

import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location(
    "rng_backend", Path(__file__).with_name("check-rng-backend.py"))
POLICY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(POLICY)

MACH_O = b"\xcf\xfa\xed\xfe" + b"\0" * 12
ELF = b"\x7fELF" + b"\0" * 12


def ar_member(name, body):
    fields = (name, 16), ("0", 12), ("0", 6), ("0", 6), ("644", 8), (str(len(body)), 10)
    header = "".join(value.ljust(width) for value, width in fields).encode() + b"`\n"
    return header + body + (b"\n" if len(body) % 2 else b"")


class FormatTests(unittest.TestCase):
    def test_objects_and_archive_members_are_classified(self):
        self.assertEqual(POLICY.library_format(ELF), "elf")
        self.assertEqual(POLICY.library_format(MACH_O), "mach-o")
        gnu = b"!<arch>\n" + ar_member("/", b"\0\0\0\0") + ar_member("a.o/", ELF)
        self.assertEqual(POLICY.library_format(gnu), "elf")
        bsd_name = b"vault.o\0\0"
        bsd = b"!<arch>\n" + ar_member("__.SYMDEF", b"\0" * 8) \
            + ar_member(f"#1/{len(bsd_name)}", bsd_name + MACH_O)
        self.assertEqual(POLICY.library_format(bsd), "mach-o")
        self.assertIsNone(POLICY.library_format(b"not a library"))

    def test_platform_must_match_the_detected_format(self):
        with self.assertRaises(AssertionError):
            POLICY.evaluate("android", "mach-o", [("getrandom@LIBC_P", "w")], b"")


class SymbolTests(unittest.TestCase):
    def test_archive_headers_are_not_symbols(self):
        output = "vault.cgu.00.rcgu.o:\n_CCRandomGenerateBytes U 0 0\n_local t 10 4\n"
        self.assertEqual(POLICY.parse_nm(output),
                         [("_CCRandomGenerateBytes", "U"), ("_local", "t")])

    def test_ios_requires_the_platform_import(self):
        self.assertEqual(POLICY.evaluate("ios", "mach-o", [("_CCRandomGenerateBytes", "U")], b""),
                         ["imports CCRandomGenerateBytes"])
        with self.assertRaises(AssertionError):
            POLICY.evaluate("ios", "mach-o", [("_CCRandomGenerateBytes", "T")], b"")

    def test_android_accepts_either_libc_path(self):
        self.assertEqual(POLICY.evaluate("android", "elf", [("getrandom@LIBC_P", "w")], b""),
                         ["imports libc getrandom"])
        self.assertEqual(POLICY.evaluate("android", "elf", [("dlsym@LIBC", "U")], b"x getrandom\0 y"),
                         ["resolves getrandom through dlsym"])
        with self.assertRaises(AssertionError):
            POLICY.evaluate("android", "elf", [("dlsym@LIBC", "U")], b"no name here")

    def test_custom_backend_symbols_fail_on_both_platforms(self):
        for symbol in ("__getrandom_v03_custom", "___getrandom_custom"):
            with self.assertRaises(AssertionError):
                POLICY.evaluate("ios", "mach-o",
                                [("_CCRandomGenerateBytes", "U"), (symbol, "T")], b"")
            with self.assertRaises(AssertionError):
                POLICY.evaluate("android", "elf", [("getrandom@LIBC_P", "w"), (symbol, "U")], b"")

    def test_custom_backend_name_in_an_unreadable_member_still_fails(self):
        with self.assertRaises(AssertionError):
            POLICY.evaluate("ios", "mach-o", [("_CCRandomGenerateBytes", "U")],
                            b"bitcode ... __getrandom_v03_custom ...")


if __name__ == "__main__":
    unittest.main()
