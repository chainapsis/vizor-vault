#!/usr/bin/env python3
"""Reject incomplete or substituted instrumentation capture packets."""
import base64
from pathlib import Path
import runpy
import unittest

decode = runpy.run_path(str(Path(__file__).with_name("verify-android-recovery.py")))["decode_capture_packets"]


def packet_lines(payload):
    encoded = base64.b64encode(payload).decode()
    parts = [encoded[i:i + 32768] for i in range(0, len(encoded), 32768)]
    return [f"INSTRUMENTATION_STATUS: accountQr1Part={i}/{len(parts)}:{part}" for i, part in enumerate(parts)]


class CapturePacketsTest(unittest.TestCase):
    def setUp(self):
        self.payload = b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 160
        self.lines = packet_lines(self.payload)

    def test_exact_ordered_capture_is_recovered(self):
        self.assertEqual(decode("\n".join(self.lines), 1), self.payload)

    def test_missing_reordered_duplicate_and_wrong_frame_packets_fail(self):
        for lines in [[], self.lines[:-1], list(reversed(self.lines)), self.lines + self.lines[:1],
                      [line.replace("accountQr1Part", "accountQr2Part") for line in self.lines]]:
            with self.subTest(lines=len(lines)), self.assertRaises((RuntimeError, ValueError)):
                decode("\n".join(lines), 1)

    def test_malformed_count_base64_and_oversized_packet_fail(self):
        for lines in [[line.replace("/2:", "/3:") for line in self.lines],
                      ["INSTRUMENTATION_STATUS: accountQr1Part=0/1:A"],
                      ["INSTRUMENTATION_STATUS: accountQr1Part=0/1:" + "A" * 32769],
                      [self.lines[0]] * 385]:
            with self.subTest(lines=len(lines)), self.assertRaises((RuntimeError, ValueError)):
                decode("\n".join(lines), 1)

    def test_non_png_capture_fails(self):
        with self.assertRaises(RuntimeError):
            decode("\n".join(packet_lines(b"untrusted capture")), 1)


if __name__ == "__main__":
    unittest.main()
