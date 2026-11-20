#!/usr/bin/env python3
"""Pure source and evidence tests for Android Immediate app adaptation."""
from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch


SCRIPTS = Path(__file__).resolve().parent
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))
SCRIPT = SCRIPTS / "verify-android-native-immediate-e2e.py"
SPEC = importlib.util.spec_from_file_location("verify_android_native_immediate_e2e", SCRIPT)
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
        "action_counts": [{"pool": "orchard", "actions": 3}, {"pool": "ironwood", "actions": 1}],
        "consensus_branch_id": 1,
        "conventional_fee_zat": 20000,
        "effect_hash": digest["effect_hash"],
        "expiry_height": 100,
        "external_debit_zat": 20000,
        "external_payment_zat": 0,
        "fee_overpay_zat": 0,
        "fee_above_standard": False,
        "fee_zat": 20000,
        "inputs": [],
        "network": "mainnet",
        "outputs": [{
            "pool": "ironwood", "action_index": 0,
            "role": "owned_internal", "address_kind": "unified",
            "receiver_kind": "ironwood", "address": "u1-full-internal",
            "receiver_hex": "01", "amount_zat": 280000,
            "memo_hex": None, "memo_kind": "none",
        }],
        "pool_balances": [],
        "request_digest": digest["request_digest"],
        "request_id": digest["request_id"],
        "required_signatures": [
            {"pool": "orchard", "action_index": index} for index in range(3)
        ],
        "resource_usage": {
            "signer_pczt_bytes": 1, "total_actions": 4,
            "required_signatures": 3, "review_cbor_bytes": 1,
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
    visibility = MODULE.LEGACY.expected_visibility(facts)
    visibility["expectedReviewSha256"] = hashlib.sha256(expected).hexdigest()
    evidence = {
        "schema": MODULE.EVIDENCE_SCHEMA,
        "case": "main-immediate-3",
        "network": "mainnet",
        "syntheticOnly": [
            "vault custody", "authentication", "decoded camera frames",
            "camera permission pre-grant",
        ],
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
        "allNoteSelectionAuthenticated": False,
        "source": {},
    }
    return evidence, expected, response


class AndroidNativeImmediateEvidenceTests(unittest.TestCase):
    def test_fixture_rejects_missing_or_non_boolean_synthetic_marker(self):
        for manifest in ({}, {"synthetic_only": False}, {"synthetic_only": 1},
                         {"synthetic_only": None}):
            with self.subTest(manifest=manifest), \
                    patch.object(MODULE.corpus, "read_regular", side_effect=[
                        b"pairing", b"request", json.dumps(review()).encode(),
                    ]), \
                    patch.object(MODULE.corpus, "read_object", return_value=manifest):
                with self.assertRaisesRegex(RuntimeError, "explicitly synthetic-only"):
                    MODULE.corpus.verify_fixture("main-immediate-3", Path("fixture"))

    def test_sources_register_exact_immediate_family(self):
        gradle = (MODULE.ROOT / "app/android/app/build.gradle.kts").read_text()
        instrumentation = (
            MODULE.ROOT
            / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt"
        ).read_text()
        camera = (
            MODULE.ROOT
            / "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EReviewQrView.kt"
        ).read_text()
        self.assertEqual(len(MODULE.corpus.CASES), 4)
        for case in MODULE.corpus.CASES:
            with self.subTest(case=case):
                self.assertIn(f'"{case}"', gradle)
                self.assertIn(f'"{case}"', instrumentation)
                self.assertIn(f'"{case}"', camera)
        self.assertIn('"immediate-corpus-request-qr-fixture", case', gradle)
        self.assertIn('getStringExtra("vaultNativeImmediateCase")', camera)
        self.assertLess(
            camera.index('getStringExtra("vaultNativeImmediateCase")'),
            camera.index('getStringExtra("vaultNativeCorpusCase")'),
        )
        self.assertIn(
            "val noNativeFixture = nativeProducerProfile == null && nativeCorpusCase == null &&",
            instrumentation,
        )
        self.assertIn("nativeImmediateCase == null", instrumentation)
        self.assertIn("if (noNativeFixture)", instrumentation)
        self.assertIn('"vault.android-native-immediate-spend-e2e.v1"', instrumentation)
        self.assertIn('put("allNoteSelectionAuthenticated", false)', instrumentation)
        self.assertIn('"camera permission pre-grant"', instrumentation)
        self.assertIn('nativeImmediateCase != null -> "Review migration"', instrumentation)
        self.assertIn('else -> "Review payment"', instrumentation)
        for label in (
            'revealFlutter("Amount")',
            'revealFlutter("${formatZat(targetAmount)} ZEC")',
            'revealFlutter("This account")',
            'revealFlutter("Details")',
        ):
            self.assertIn(label, instrumentation)
        self.assertIn("immediateMigration = true", instrumentation)
        visibility = instrumentation.split(
            "private fun verifyNativeCorpusReviewVisibility(", 1,
        )[1].split("private fun accessibilityDescendants(", 1)[0]
        self.assertIn("check(reviewBytes.contentEquals(expectedBytes))", visibility)
        self.assertIn("if (immediateMigration) check(payments.isEmpty() && internal.size == 1)", visibility)
        self.assertIn(
            'payments.filter { it.getString("role") == "external_payment" }',
            visibility,
        )
        self.assertIn(
            '.sumOf { it.getLong("amount_zat") } + review.getLong("fee_zat") ==',
            visibility,
        )
        self.assertIn('review.getLong("external_debit_zat")', visibility)
        for fact in (
            'revealFlutter("Network fee, ${formatZat(review.getLong("fee_zat"))} ZEC")',
            'clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)',
            'internal.forEach { output ->',
            'revealFlutter("Back to you, ${formatZat(output.getLong("amount_zat"))} ZEC")',
            'revealFlutter("Change pool, ${poolLabel(output.getString("pool"))}")',
            'revealFlutter("Full address, ${output.getString("address")}")',
        ):
            self.assertIn(fact, visibility)
        # Successful review opens its transaction disclosure, not an error's
        # support sheet. Keep the callback distinction explicit after P3.
        self.assertNotIn('clickFlutter("Details for support")', visibility)
        self.assertNotIn('clickFlutter(FlutterControlId.REVIEW_SUPPORT_DETAILS)', visibility)
        self.assertIn("nativeImmediateTargetAmount(reviewPacket)", instrumentation)

    def test_accepts_fee_only_debit_and_full_owned_internal_target(self):
        evidence, expected, response = fixture()
        facts = MODULE.verify_evidence("main-immediate-3", evidence, expected, response)
        self.assertEqual(facts["external_payment_zat"], 0)
        self.assertEqual(facts["external_debit_zat"], facts["fee_zat"])
        self.assertEqual(facts["outputs"][0]["amount_zat"], 280000)
        self.assertEqual(evidence["reviewVisibility"]["paymentAddresses"], [])
        self.assertEqual(
            evidence["reviewVisibility"]["internalAddresses"], ["u1-full-internal"],
        )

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
                MODULE.verify_evidence("main-immediate-3", changed, changed_bytes, response)

    def test_rejects_scope_binding_address_and_lifecycle_mutations(self):
        evidence, expected, response = fixture()
        mutations = []
        changed = copy.deepcopy(evidence)
        changed["allNoteSelectionAuthenticated"] = True
        mutations.append(changed)
        changed = copy.deepcopy(evidence)
        changed["protectedReads"] = 1
        mutations.append(changed)
        changed = copy.deepcopy(evidence)
        changed["reviewVisibility"]["internalAddresses"] = []
        mutations.append(changed)
        changed = copy.deepcopy(evidence)
        packet = bytearray.fromhex(changed["reviewPacketHex"])
        packet[32] ^= 1
        changed["reviewPacketHex"] = packet.hex()
        mutations.append(changed)
        for index, changed in enumerate(mutations):
            with self.subTest(index=index), self.assertRaises(RuntimeError):
                MODULE.verify_evidence("main-immediate-3", changed, expected, response)

    def test_rejects_wrong_case_network_and_reclassified_target(self):
        evidence, expected, response = fixture()
        wrong_network = copy.deepcopy(evidence)
        wrong_network["network"] = "testnet"
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence("main-immediate-3", wrong_network, expected, response)
        changed_review = review()
        changed_review["outputs"][0]["role"] = "external_payment"
        changed_bytes = json.dumps(changed_review, separators=(",", ":")).encode()
        changed = copy.deepcopy(evidence)
        changed["reviewPacketHex"] = evidence["reviewPacketHex"][:448] + changed_bytes.hex()
        with self.assertRaises(RuntimeError):
            MODULE.verify_evidence("main-immediate-3", changed, changed_bytes, response)

    def test_requires_immediate_installed_artifact_schema(self):
        sha = "ab" * 32
        receipt = {
            "schema": MODULE.INSTALL_SCHEMA,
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
        MODULE.LEGACY.verify_install_receipt(
            receipt, "mainnet", "cd" * 20, MODULE.INSTALL_SCHEMA,
        )
        wrong = copy.deepcopy(receipt)
        wrong["schema"] = "vault.android-native-corpus-install.v1"
        with self.assertRaises(RuntimeError):
            MODULE.LEGACY.verify_install_receipt(
                wrong, "mainnet", "cd" * 20, MODULE.INSTALL_SCHEMA,
            )


if __name__ == "__main__":
    unittest.main()
