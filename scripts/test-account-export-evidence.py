#!/usr/bin/env python3
"""Host-only canonical account/name fixture and evidence mutation tests."""
import base64
import hashlib
from pathlib import Path
import runpy
import unittest

ROOT = Path(__file__).resolve().parents[1]
EVIDENCE = runpy.run_path(str(Path(__file__).with_name("account-export-evidence.py")))


class AccountEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.identity = (ROOT / "fixtures/native-vault/account-export.cbor").read_bytes()
        self.name = "Moonlit Envoy"
        self.actual = b"\xa6" + self.identity[1:] + b"\x15\x6d" + self.name.encode()

    def test_six_exact_keys_and_independent_name_preserve_identity(self):
        self.assertEqual(EVIDENCE["verify_named_export"](self.actual, self.identity, self.name), self.identity)
        fields, _ = EVIDENCE["ABI"]["decode_account_export"](self.actual)
        self.assertEqual(set(fields), {2, 3, 4, 5, 6, 21})
        self.assertNotEqual(hashlib.sha256(self.actual).digest(), hashlib.sha256(self.identity).digest())

    def test_wrong_identity_name_duplicate_unknown_and_noncanonical_keys_refuse(self):
        foreign = bytearray(self.actual)
        foreign[foreign.index(bytes([4, 0x58, 0x20])) + 3] ^= 1
        variants = [bytes(foreign), self.identity, self.actual + b"\x15\x61a",
                    b"\xa7" + self.actual[1:] + b"\x15\x61a",
                    self.actual[:-15] + b"\x16\x6d" + self.name.encode(),
                    self.actual[:-15] + b"\x18\x15\x6d" + self.name.encode()]
        for actual in variants:
            with self.subTest(actual=actual[-20:]), self.assertRaises((AssertionError, ValueError)):
                EVIDENCE["verify_named_export"](actual, self.identity, self.name)
        with self.assertRaises(ValueError):
            EVIDENCE["verify_named_export"](self.actual, self.identity, "Valiant Pioneer")

    def test_runtime_and_static_digest_evidence_are_distinct_and_bound(self):
        digest = hashlib.sha256(self.actual).hexdigest()
        record = dict(exportSha256=digest, identitySha256=hashlib.sha256(self.identity).hexdigest(),
                      name=self.name, exportBase64=base64.b64encode(self.actual).decode())
        EVIDENCE["verify_pairing_evidence"](record, [self.identity], digest)
        for key, value in (("identitySha256", digest), ("exportSha256", record["identitySha256"]),
                           ("name", "Valiant Pioneer"), ("exportBase64", base64.b64encode(self.identity).decode())):
            with self.subTest(key=key), self.assertRaises((AssertionError, ValueError)):
                EVIDENCE["verify_pairing_evidence"](dict(record, **{key: value}), [self.identity], digest)


if __name__ == "__main__":
    unittest.main()
