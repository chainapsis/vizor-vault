#!/usr/bin/env python3
"""Focused immutable Immediate descriptor tests; no host build or device."""
import copy
import json
from pathlib import Path
import tempfile
import unittest

import ios_native_immediate_corpus as corpus


def review_for(case):
    txid = case.record["txid"]
    return {
        "account_commitment": "01" * 32,
        "action_counts": [],
        "consensus_branch_id": 1,
        "conventional_fee_zat": case.fee_zat,
        "effect_hash": txid,
        "expiry_height": 100,
        "external_debit_zat": case.fee_zat,
        "external_payment_zat": 0,
        "fee_overpay_zat": 0,
        "fee_above_standard": False,
        "fee_zat": case.fee_zat,
        "inputs": [
            *[{"action_index": index, "authorization": "required", "pool": "orchard",
               "value_zat": 100_000} for index in range(case.input_count)],
            {"action_index": 0, "authorization": "preauthorized_dummy", "pool": "ironwood",
             "value_zat": 0},
        ],
        "network": case.network,
        "outputs": [{"action_index": 0, "address": "u-test-owned-ironwood", "address_kind": "unified",
                     "amount_zat": case.migrated_zat, "memo_hex": "f6", "memo_kind": "empty",
                     "pool": "ironwood", "receiver_hex": "00", "receiver_kind": "orchard",
                     "role": "owned_internal"}],
        "pool_balances": [],
        "request_digest": "02" * 32,
        "request_id": "03" * 32,
        "required_signatures": [{"action_index": index, "pool": "orchard"}
                                for index in range(case.input_count)],
        "resource_usage": {},
        "review_hash": "04" * 32,
        "schema_version": 2,
        "scope": {"kind": "single"},
        "shielded_sighash": txid,
        "transaction_version": 6,
    }


class ImmediateCorpusTests(unittest.TestCase):
    def test_immutable_inventory_and_case_order(self):
        cases, hashes = corpus.load_corpus()
        self.assertEqual([case.identifier for case in cases], list(corpus.CASE_IDS))
        self.assertEqual(hashes["INDEX.json"], corpus.INDEX_SHA256)
        self.assertEqual(len(hashes), 23)

    def test_required_fee_warning_is_a_boolean_without_policy_recalculation(self):
        case = corpus.select_cases("mainnet")[0]
        for flag in (False, True):
            value = review_for(case)
            value["fee_above_standard"] = flag
            self.assertIs(case.verify_review(value), value)
        for bad in (None, 0, 1, "false"):
            value = review_for(case)
            value["fee_above_standard"] = bad
            with self.subTest(value=bad), self.assertRaises(RuntimeError):
                case.verify_review(value)
        value = review_for(case)
        del value["fee_above_standard"]
        with self.assertRaises(RuntimeError):
            case.verify_review(value)

    def test_full_review_requires_migration_amount_fee_target_and_signatures(self):
        case = corpus.select_cases("mainnet")[0]
        value = review_for(case)
        self.assertIs(case.verify_review(value), value)
        mutations = [
            lambda item: item.__setitem__("external_debit_zat", case.fee_zat + 1),
            lambda item: item["outputs"][0].__setitem__("amount_zat", case.migrated_zat - 1),
            lambda item: item["outputs"][0].__setitem__("role", "external_payment"),
            lambda item: item["inputs"][0].__setitem__("pool", "ironwood"),
            lambda item: item["required_signatures"].pop(),
            lambda item: item.__setitem__("unexpected", True),
        ]
        for mutate in mutations:
            changed = copy.deepcopy(value)
            mutate(changed)
            with self.assertRaises(RuntimeError):
                case.verify_review(changed)

    def test_generated_request_binds_200ms_frames_and_immutable_inputs(self):
        case = corpus.select_cases("testnet")[0]
        review = review_for(case)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            index = corpus.read_file(corpus.CORPUS_ROOT / "INDEX.json", 16 * 1024)
            cases = corpus.read_file(corpus.CORPUS_ROOT / "cases.json", 16 * 1024)
            request = corpus.read_file(case.directory / "request.cbor")
            account = b"synthetic account export shape"
            review_bytes = json.dumps(review, sort_keys=True, separators=(",", ":")).encode()
            transport = {"fragment_data_bytes": 200, "primary_frame_interval_ms": 200,
                         "primary_frame_count": 22, "scope": "companion_primary_cycle_configuration",
                         "camera_measurement": False}
            metadata = {
                "schema": "vizor.native-immediate-ui-fixture.v1", "synthetic_only": True,
                "case": case.identifier, "network": case.network,
                "source": {"producer_commit": corpus.PRODUCER_COMMIT,
                           "corpus_index_sha256": corpus.INDEX_SHA256},
                "account_export": corpus.commitment(account), "account_ur_type": "zos-account",
                "request": corpus.commitment(request), "request_ur_type": "zos-sign-request",
                "expected_response_ur_type": "zos-sign-response",
                "expected_review": corpus.commitment(review_bytes), "source_index": corpus.commitment(index),
                "cases": corpus.commitment(cases), "target_amount_zat": case.migrated_zat,
                "external_payment_zat": 0, "external_debit_zat": case.fee_zat, "fee_zat": case.fee_zat,
                "owned_internal_address": review["outputs"][0]["address"], "input_count": case.input_count,
                "required_signature_count": case.input_count, "request_transport": transport,
            }
            for name, data in (("source-index.json", index), ("cases.json", cases),
                               ("account-export.cbor", account), ("request.cbor", request),
                               ("expected-review.json", review_bytes),
                               ("manifest.json", json.dumps(metadata).encode())):
                (root / name).write_bytes(data)
            for folder, message, count, size, cadence in (
                    ("account-qr", "ImmediateAccountExport", 1, 256, 250),
                    ("request-qr", "ImmediateSigningRequest", 22, 200, 200)):
                directory = root / folder
                directory.mkdir()
                (directory / "frames.json").write_text(json.dumps({
                    "synthetic": True, "message": message, "maxFragmentDataBytes": size,
                    "cadenceMs": cadence, "quietZoneModules": 4, "moduleScale": 4,
                    "frames": [f"ur:{'zos-account' if folder == 'account-qr' else 'zos-sign-request'}/{index}"
                               for index in range(count)],
                }))
            actual, manifest = corpus.verify_generated_request(case, root)
            self.assertEqual(actual["outputs"][0]["amount_zat"], case.migrated_zat)
            self.assertEqual(corpus.decode_json(manifest)["request_transport"], transport)
            for invalid in (False, None):
                changed_manifest = copy.deepcopy(metadata)
                if invalid is None:
                    changed_manifest.pop("synthetic_only")
                else:
                    changed_manifest["synthetic_only"] = invalid
                (root / "manifest.json").write_text(json.dumps(changed_manifest))
                with self.assertRaises(RuntimeError):
                    corpus.verify_generated_request(case, root)
            (root / "manifest.json").write_text(json.dumps(metadata))
            changed = corpus.decode_json((root / "request-qr/frames.json").read_bytes())
            changed["cadenceMs"] = 250
            (root / "request-qr/frames.json").write_text(json.dumps(changed))
            with self.assertRaises(RuntimeError):
                corpus.verify_generated_request(case, root)

    def test_descriptor_is_network_exact_and_bounded(self):
        cases = corpus.select_cases("mainnet")
        reviews = {case.identifier: review_for(case) for case in cases}
        manifests = {case.identifier: f"manifest:{case.identifier}".encode() for case in cases}
        value = corpus.decode_json(corpus.lane_descriptor("mainnet", reviews, manifests))
        self.assertEqual(value["schema"], "seal.ios-native-immediate-ui.v1")
        self.assertEqual([item["profile"] for item in value["cases"]], list(corpus.CASES["mainnet"]))
        reviews.pop(cases[-1].identifier)
        with self.assertRaises(RuntimeError):
            corpus.lane_descriptor("mainnet", reviews, manifests)


if __name__ == "__main__":
    unittest.main()
