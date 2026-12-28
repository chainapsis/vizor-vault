#!/usr/bin/env python3
"""Bind recovery commands and account captures to the current host contract."""

import ast
import base64
import json
from pathlib import Path
import re
import runpy
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RecoveryHostCommandTests(unittest.TestCase):
    def test_keyless_address_checks_cannot_report_credentials_or_protected_reads(self):
        verify = runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))["verify_basic_authentication_events"]
        raw = ("INSTRUMENTATION_RESULT: flutterBasicAuthenticationEvents=[]\n"
               "INSTRUMENTATION_RESULT: flutterBasicProtectedReads=0\n")
        self.assertEqual(verify(raw), [])
        for altered in (raw.replace("[]", "[{}]"), raw.replace("=0", "=1"), raw + raw, ""):
            with self.assertRaises(RuntimeError):
                verify(altered)

    def test_every_host_subcommand_is_implemented(self):
        # Usage text can itself be stale; only the dispatch arms establish
        # which commands the executable accepts.
        host = (ROOT / "crates/vizor-vault-test-host/src/main.rs").read_text()
        implemented = {
            command
            for arm in re.findall(r"Some\((.*?)\)\s*=>", host, re.DOTALL)
            for command in re.findall(r'"([a-z][a-z0-9-]+)"', arm)
        }
        script = ast.parse((ROOT / "scripts/verify-android-recovery.py").read_text())
        commands = []
        for node in ast.walk(script):
            if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name) or \
                    node.func.id != "run" or not node.args or not isinstance(node.args[0], ast.List):
                continue
            arguments = node.args[0].elts
            prefix = [argument.value if isinstance(argument, ast.Constant) else None
                      for argument in arguments[:7]]
            if prefix[:6] == ["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--"]:
                commands.append(prefix[6])
        self.assertGreaterEqual(len(commands), 4)
        for command in commands:
            with self.subTest(command=command):
                self.assertIn(command, implemented)


class AccountQrCaptureTests(unittest.TestCase):
    def setUp(self):
        self.verifier = runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.output = Path(temporary.name)
        # Packet tests leave pixel decoding to the separate Vision check.
        self.captures = [b"\x89PNG\r\n\x1a\nfirst", b"\x89PNG\r\n\x1a\nsecond"]
        self.raw = "\n".join(
            f"INSTRUMENTATION_STATUS: accountQr{index}Part=0/1:{base64.b64encode(png).decode()}"
            for index, png in enumerate(self.captures, 1)
        )
        (self.output / "frames.json").write_text(json.dumps({
            "frames": [[8, 1, 16, 1, 24, 128, 4, 37, 0, 0, 0, 0, 40, 8, 48, 0, 58, 2, 0, 0], [8, 1, 16, 1, 24, 128, 4, 37, 0, 0, 0, 0, 40, 8, 48, 4, 58, 2, 0, 0]],
        }))
        (self.output / "account-export.pb").write_bytes(
            (ROOT / "fixtures/native-vault/account-export.pb").read_bytes())

    def test_writes_both_native_primary_account_captures(self):
        self.verifier["write_account_qr_captures"](self.raw, self.output)
        for index, png in enumerate(self.captures):
            self.assertEqual((self.output / f"frame-{index:03}.png").read_bytes(), png)

    def test_rejects_missing_or_extra_account_captures(self):
        missing = self.raw.splitlines()[0]
        extra = self.raw + "\n" + self.raw.splitlines()[0].replace("accountQr1Part", "accountQr3Part")
        for raw in [missing, extra]:
            with self.subTest(raw=raw), self.assertRaisesRegex(RuntimeError, "Missing or unexpected"):
                self.verifier["write_account_qr_captures"](raw, self.output)

    def test_rejects_single_part_legacy_and_wrong_order_manifests(self):
        for frames in [["UR:VV-ACCOUNT/AAAA"], ["ur:vv-account/1-2/aaaa", "ur:vv-account/2-2/bbbb"],
                       [[8, 1, 16, 1, 24, 128, 4, 37, 0, 0, 0, 0, 40, 8, 48, 4, 58, 2, 0, 0], [8, 1, 16, 1, 24, 128, 4, 37, 0, 0, 0, 0, 40, 8, 48, 0, 58, 2, 0, 0]], []]:
            (self.output / "frames.json").write_text(json.dumps({"frames": frames}))
            with self.subTest(frames=frames), self.assertRaises(RuntimeError):
                self.verifier["write_account_qr_captures"](self.raw, self.output)

    def test_rejects_unbounded_account_protobuf(self):
        for size in [0, 2049]:
            (self.output / "account-export.pb").write_bytes(bytes(size))
            with self.subTest(size=size), self.assertRaisesRegex(RuntimeError, "source bounds"):
                self.verifier["write_account_qr_captures"](self.raw, self.output)

    def test_requires_every_packet_of_the_second_capture(self):
        raw = self.raw.replace("accountQr2Part=0/1:", "accountQr2Part=0/2:")
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            self.verifier["write_account_qr_captures"](raw, self.output)


if __name__ == "__main__":
    unittest.main()
