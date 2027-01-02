#!/usr/bin/env python3
"""Exercise the documentation gate against temporary, mutated source copies."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("check-doc-claims.py")
SPEC = importlib.util.spec_from_file_location("doc_claims", SCRIPT)
C = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(C)


class DocClaims(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for path in (C.ARCH, C.SECURITY, C.PROTOCOL, C.FIXTURES, C.PARITY, C.BODY, C.PQ, C.PROTOCOL_LIB, C.FRAME, C.EXPORT,
                     C.REVEAL, C.STORE, C.SPEND, C.SPEND_POOLS, C.ANDROID, C.IOS, C.ADMISSION,
                     C.REFUSALS, C.ROUND, C.REVIEW):
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(C.ROOT / path, target)

    def drift(self, path, before, after):
        with self.subTest(path=path, before=before):
            target = self.root / path
            original = target.read_text()
            self.assertIn(before, original)
            target.write_text(original.replace(before, after))
            try:
                with self.assertRaises(ValueError) as error:
                    C.check(self.root)
                self.assertIn(path, str(error.exception))
            finally:
                target.write_text(original)

    def test_current_contracts_pass(self):
        C.check(self.root)

    def test_missing_input_fails_closed(self):
        (self.root / C.ARCH).unlink()
        with self.assertRaises(FileNotFoundError):
            C.check(self.root)

    def test_transport_bounds_and_consumers(self):
        self.drift(C.ARCH, "ACCOUNT_QR_PQ_KEYS = 1", "ACCOUNT_QR_PQ_KEYS = 2")
        self.drift(C.PROTOCOL, "MAX_PQ_KEYS = 10", "MAX_PQ_KEYS = 11")
        self.drift(C.PROTOCOL, "hard frame payload cap is 1536", "hard frame payload cap is 1537")
        self.drift(C.PARITY, "carries Quantum-Safe key 0 only", "carries Quantum-Safe keys")
        self.drift(C.PARITY, "never further keys", "never further keys. Rescan if Quantum-Safe keys run out")
        self.drift(C.PQ, "MAX_PQ_KEYS: usize = 10", "MAX_PQ_KEYS: usize = 11")
        self.drift(C.BODY, "r.repeated(4, MAX_PQ_KEYS)", "r.repeated(4, 11)")
        self.drift(C.EXPORT, "u32::from(ACCOUNT_QR_PQ_KEYS)", "10")
        self.drift(C.PROTOCOL_LIB, "MAX_FRAGMENT_DATA_BYTES: usize = 1536", "MAX_FRAGMENT_DATA_BYTES: usize = 1537")
        self.drift(C.FRAME, "(2..=MAX_FRAGMENT_DATA_BYTES).contains(&piece)", "(2..=4096).contains(&piece)")
        self.drift(C.FRAME, "bytes > MAX_FRAGMENT_DATA_BYTES", "bytes > 4096")
        self.drift(C.REVEAL, "96 * 1024", "192 * 1024")

    def test_kdf_parameters_and_active_builder(self):
        self.drift(C.SECURITY, "three iterations and one lane", "two iterations and one lane")
        self.drift(C.STORE, "65_536", "32_768")
        self.drift(C.STORE, "ARGON_ITERATIONS: u32 = 3", "ARGON_ITERATIONS: u32 = 1")
        self.drift(C.STORE, "ARGON_LANES: u32 = 1", "ARGON_LANES: u32 = 2")
        self.drift(C.STORE, ".t_cost(ARGON_ITERATIONS)", ".t_cost(1) // .t_cost(ARGON_ITERATIONS)")
        self.drift(C.STORE, ".output_len(DERIVED_BYTES)", ".p_cost(2).output_len(DERIVED_BYTES)")
        self.drift(C.STORE, "Algorithm::Argon2id", "Algorithm::Argon2i")

    def test_refusal_and_actual_pool_guard(self):
        self.drift(C.FIXTURES, "SpendError::OrchardInflow", "SpendError::SaplingOrchardInflow")
        self.drift(C.SPEND, "if output_zat > input_zat", "if output_zat >= input_zat")
        self.drift(C.SPEND, "Err(SpendError::OrchardInflow)", "Ok(())")
        self.drift(C.SPEND_POOLS, "validate_pool_balance(pool, input_zat, output_zat, declared)?;", "")

    def test_admission_table_matches_both_sources(self):
        self.drift(C.ARCH, "`vault_native_status`, ", "")
        self.drift(C.ARCH, "`vault_sapling_new_funds`, ", "")
        self.drift(C.ADMISSION, "'vault_native_status',", "// 'vault_native_status',")
        self.drift(C.ADMISSION, "...vaultCredentialAdmissionRefusalCodes,", "")
        self.drift(C.REFUSALS, "'vault_sapling_new_funds',", "")
        self.drift(C.ARCH, "`vault_busy`,", "`vault_busy`, `vault_busy`,")

    def test_platform_specific_order(self):
        self.drift(C.ANDROID, "relay.admitBound(", "relay.begin(")
        self.drift(C.ARCH, "precedes the OS root borrow", "follows the OS root borrow")
        for path, first, second in (
            (C.ANDROID, "relay.admitBound(", "reserveScope(ScopeKind.NETWORK,"),
            (C.IOS, "storageGate.reserveOwner()", "protectedRelay.beginSwitch("),
        ):
            with self.subTest(path=path):
                target = self.root / path
                original = target.read_text()
                start = original.index(" switchNetwork(")
                body = original[start:].replace(first, "PLACEHOLDER").replace(second, first)
                target.write_text(original[:start] + body.replace("PLACEHOLDER", second))
                with self.assertRaisesRegex(ValueError, "unexpected switch reservation order"):
                    C.check(self.root)

    def test_presentation_only_and_fold_semantics(self):
        self.drift(C.SECURITY, "presentation-only aggregate", "authoritative aggregate")
        self.drift(C.REVIEW, "increase > 0 ? increase : 0", "increase")
        self.drift(C.ROUND, "memberSum + output.amountZat", "memberSum - output.amountZat")

    def test_optimized_interpreter_is_refused(self):
        result = subprocess.run([sys.executable, "-O", SCRIPT], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Optimized Python is forbidden", result.stderr)


if __name__ == "__main__":
    unittest.main()
