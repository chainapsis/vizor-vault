#!/usr/bin/env python3
"""Pure tests for Android native-corpus evidence verification."""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import unittest


SCRIPT = Path(__file__).with_name("verify-android-native-corpus-e2e.py")
SPEC = importlib.util.spec_from_file_location("verify_android_native_corpus_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def review() -> dict:
    digest = {name: (f"{index:02x}" * 32) for index, name in enumerate((
        "request_id", "request_digest", "account_commitment", "review_hash",
        "effect_hash", "shielded_sighash",
    ), start=1)}
    return {
        "account_commitment": digest["account_commitment"],
        "action_counts": [{"pool": "orchard", "actions": 2}],
        "consensus_branch_id": 1,
        "conventional_fee_zat": 20000,
        "effect_hash": digest["effect_hash"],
        "expiry_height": 100,
        "external_debit_zat": 20000,
        "external_payment_zat": 10000,
        "fee_overpay_zat": 0,
        "fee_above_standard": False,
        "fee_zat": 20000,
        "inputs": [],
        "network": "mainnet",
        "outputs": [
            {
                "pool": "orchard", "action_index": 0,
                "role": "owned_external_payment", "address_kind": "unified",
                "receiver_kind": "orchard", "address": "u1-self",
                "receiver_hex": "01", "amount_zat": 10000,
                "memo_hex": None, "memo_kind": "none",
            },
            {
                "pool": "orchard", "action_index": 1,
                "role": "owned_internal", "address_kind": "unified",
                "receiver_kind": "orchard", "address": "u1-change",
                "receiver_hex": "02", "amount_zat": 70000,
                "memo_hex": None, "memo_kind": "none",
            },
        ],
        "pool_balances": [],
        "request_digest": digest["request_digest"],
        "request_id": digest["request_id"],
        "required_signatures": [{"pool": "orchard", "action_index": 0}],
        "resource_usage": {
            "signer_pczt_bytes": 1, "total_actions": 2,
            "required_signatures": 1, "review_cbor_bytes": 1,
        },
        "review_hash": digest["review_hash"],
        "schema_version": 2,
        "scope": {"kind": "single"},
        "shielded_sighash": digest["shielded_sighash"],
        "transaction_version": 6,
    }


def fixture() -> tuple[dict, bytes, bytes]:
    facts = review()
    expected = json.dumps(facts, separators=(",", ":")).encode()
    handle = "aa" * 32
    binding = bytes.fromhex(handle + "".join(facts[name] for name in (
        "request_id", "request_digest", "account_commitment", "review_hash",
        "effect_hash", "shielded_sighash",
    )))
    response = b"response"
    visibility = MODULE.expected_visibility(facts)
    visibility["expectedReviewSha256"] = hashlib.sha256(expected).hexdigest()
    evidence = {
        "schema": "vault.android-native-corpus-spend-e2e.v1",
        "case": "mainnet-self-payment",
        "network": "mainnet",
        "syntheticOnly": ["vault custody", "authentication", "decoded camera frames"],
        "captures": [{
            "handle": handle,
            "responses": [{"handle": handle, "status": "sharedSpendAccepted"}],
        }],
        "cameraStops": [{"handle": handle, "wasRunning": True, "confirmed": True}],
        "authenticationEvents": [
            {"sequence": 1, "event": "presented"},
            {"sequence": 1, "event": "resolved", "source": "allow"},
            {"sequence": 2, "event": "presented"},
            {"sequence": 2, "event": "resolved", "source": "allow"},
        ],
        "protectedReads": 2,
        "reviewPacketHex": (binding + expected).hex(),
        "responseHex": response.hex(),
        "responseMatrices": {"version": 1, "frames": [{
            "index": 0, "count": 1, "size": 21, "modules": "0" * (21 * 21),
        }]},
        "assistiveApproval": True,
        "reviewVisibility": visibility,
        "responseHiddenOwnerCount": 0,
        "returnedHome": True,
        "oneUseOwnerRetired": True,
        "responsePixelEvidence": "native-matrix-snapshot-no-screenshot-decode",
        "proofAndFinalTransaction": "not-verified-by-app-lane",
        "source": {
            "producerCommit": "11" * 20,
            "corpusIndexSha256": "22" * 32,
            "pairingSha256": "33" * 32,
            "requestSha256": "44" * 32,
            "expectedReviewSha256": hashlib.sha256(expected).hexdigest(),
            "sourceManifestSha256": "55" * 32,
        },
    }
    return evidence, expected, response


class AndroidNativeCorpusEvidenceTest(unittest.TestCase):
    def test_android_sources_register_every_exact_corpus_case(self):
        gradle = (MODULE.ROOT / "app/android/app/build.gradle.kts").read_text()
        instrumentation = (
            MODULE.ROOT
            / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt"
        ).read_text()
        camera = (
            MODULE.ROOT
            / "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EReviewQrView.kt"
        ).read_text()
        self.assertEqual(len(MODULE.CASES), 6)
        for case in MODULE.CASES:
            with self.subTest(case=case):
                self.assertIn(f'"{case}"', gradle)
                self.assertIn(f'"{case}"', instrumentation)
                self.assertIn(f'"{case}"', camera)
        self.assertLess(
            camera.index('getStringExtra("vaultNativeCorpusCase")'),
            camera.index('getStringExtra("vaultNativeProducerProfile")'),
        )
        self.assertIn(
            "val noNativeFixture = nativeProducerProfile == null && nativeCorpusCase == null &&",
            instrumentation,
        )
        self.assertIn("nativeImmediateCase == null", instrumentation)
        self.assertIn("if (noNativeFixture)", instrumentation)
        self.assertIn(
            "project.delete(e2eNativeCorpusQr.get().dir(case))",
            gradle,
        )
        visibility = instrumentation.index("private fun verifyNativeCorpusReviewVisibility")
        payment_group = instrumentation.index("payments.forEachIndexed", visibility)
        signing_group = instrumentation.index(
            'revealFlutter("Signing with\\nAccount 0 · Zcash ${review.getString("network")}")',
            payment_group,
        )
        self.assertLess(payment_group, signing_group)
        self.assertIn(
            'if (internal.isEmpty()) {\n'
            '                revealFlutter("No change returned")\n'
            '            }',
            instrumentation,
        )
        self.assertIn('stage = "Flutter review field: $label"', instrumentation)

    def test_accepts_self_payment_and_disclosed_internal_output(self):
        evidence, expected, response = fixture()
        facts = MODULE.verify_evidence(
            "mainnet-self-payment", evidence, expected, response,
        )
        self.assertEqual(facts["outputs"][0]["role"], "owned_external_payment")
        self.assertEqual(evidence["reviewVisibility"]["paymentAddresses"], ["u1-self"])
        self.assertEqual(evidence["reviewVisibility"]["internalAddresses"], ["u1-change"])

    def test_requires_a_native_boolean_fee_warning_even_when_fixture_bytes_match(self):
        evidence, expected, response = fixture()
        for flag in (None, 0, "false"):
            value = json.loads(expected)
            if flag is None:
                del value["fee_above_standard"]
            else:
                value["fee_above_standard"] = flag
            changed_bytes = json.dumps(value).encode()
            changed = copy.deepcopy(evidence)
            changed["reviewPacketHex"] = (bytes.fromhex(evidence["reviewPacketHex"])[:224] + changed_bytes).hex()
            with self.subTest(flag=flag), self.assertRaises(RuntimeError):
                MODULE.verify_evidence("mainnet-self-payment", changed, changed_bytes, response)

    def test_rejects_hidden_or_reclassified_output(self):
        evidence, expected, response = fixture()
        for mutate in ("payment", "internal"):
            changed = copy.deepcopy(evidence)
            if mutate == "payment":
                changed["reviewVisibility"]["paymentAddresses"] = []
            else:
                changed["reviewVisibility"]["internalAddresses"] = []
            with self.subTest(mutate=mutate), self.assertRaises(RuntimeError):
                MODULE.verify_evidence("mainnet-self-payment", changed, expected, response)

    def test_rejects_network_and_review_substitution(self):
        evidence, expected, response = fixture()
        wrong_network = copy.deepcopy(evidence)
        wrong_network["network"] = "testnet"
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence("mainnet-self-payment", wrong_network, expected, response)
        wrong_review = copy.deepcopy(evidence)
        replacement = review()
        replacement["outputs"][0]["role"] = "external_payment"
        replacement_bytes = json.dumps(replacement, separators=(",", ":")).encode()
        wrong_review["reviewPacketHex"] = bytes.fromhex(
            evidence["reviewPacketHex"][:448]
        ).hex() + replacement_bytes.hex()
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence("mainnet-self-payment", wrong_review, expected, response)

    def test_requires_stable_installed_artifact_identity(self):
        sha = "ab" * 32
        receipt = {
            "schema": "vault.android-native-corpus-install.v1",
            "network": "mainnet",
            "sourceHead": "cd" * 20,
            "app": {
                "package": "com.keplr.vizor.vault.e2e",
                "installedPath": "/data/app/token/app/base.apk",
                "selectedSha256": sha, "pulledBeforeSha256": sha,
                "pulledAfterSha256": sha, "localAfterSha256": sha,
            },
            "test": {
                "package": "com.keplr.vizor.vault.e2e.test",
                "installedPath": "/data/app/token/test/base.apk",
                "selectedSha256": sha, "pulledBeforeSha256": sha,
                "pulledAfterSha256": sha, "localAfterSha256": sha,
            },
            "native": {
                "builtSha256": "bc" * 32, "strippedSha256": sha,
                "packagedSha256": sha, "localAfterSha256": "bc" * 32,
            },
        }
        MODULE.verify_install_receipt(receipt, "mainnet", "cd" * 20)
        with self.assertRaises(RuntimeError):
            MODULE.verify_install_receipt(receipt, "mainnet", "ef" * 20)
        for field in ("pulledBeforeSha256", "pulledAfterSha256", "localAfterSha256"):
            changed = copy.deepcopy(receipt)
            changed["app"][field] = "ef" * 32
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                MODULE.verify_install_receipt(changed, "mainnet")


if __name__ == "__main__":
    unittest.main()
