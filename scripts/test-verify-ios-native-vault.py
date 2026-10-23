#!/usr/bin/env python3

import importlib.util
import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).with_name("verify-ios-native-vault.py")
SPEC = importlib.util.spec_from_file_location("ios_native_vault_verifier", SCRIPT)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class IOSNativeVaultVerifierTests(unittest.TestCase):
    def test_every_required_selector_exists_in_the_current_test_sources(self):
        groups = [
            [MODULE.TEST, MODULE.RECOVERY_TEST], MODULE.SIGNING_TESTS,
            MODULE.SCAN_TESTS, MODULE.ADDRESS_TESTS, MODULE.PHRASE_TESTS,
            MODULE.STORAGE_TESTS, MODULE.GATE_TESTS, MODULE.CUSTODY_GATE_TESTS,
            MODULE.NATIVE_WORK_TESTS, MODULE.RETIREMENT_FLOW_TESTS,
        ]
        sources = {
            name: (MODULE.ROOT / "app" / "ios" / "RunnerTests" / f"{name}.swift").read_text()
            for name in ["VaultTests", "RunnerTests", "VaultStorageGateTests", "NativeWorkTests", "RetirementTests"]
        }
        for identifier in [item for group in groups for item in group]:
            suite, selector = identifier.removesuffix("()").split("/", 1)
            self.assertRegex(sources[suite], rf"\bfunc\s+{re.escape(selector)}\s*\(", identifier)

    def test_response_verification_checks_fixture_integrity_then_selected_network(self):
        response = b"canonical response from XCTest"
        with tempfile.TemporaryDirectory() as temporary:
            artifact = Path(temporary) / "response.cbor"
            with mock.patch.object(MODULE.subprocess, "run") as run:
                MODULE.verify_response(response, artifact, "mainnet")

            self.assertEqual(artifact.read_bytes(), response)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[0], mock.call([
                "python3", str(MODULE.ROOT / "scripts/verify-native-vault-network-fixtures.py"),
            ], cwd=MODULE.ROOT, check=True))
            self.assertEqual(run.call_args_list[1], mock.call([
                "cargo", "run", "--locked", "-p", "vault-test-host", "--",
                "verify-vault-response", "--network", "mainnet", str(artifact),
            ], cwd=MODULE.ROOT, check=True))


if __name__ == "__main__":
    unittest.main()
