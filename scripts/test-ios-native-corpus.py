#!/usr/bin/env python3
"""Pure immutable-fixture and descriptor mutations; no SDK build or device."""
import copy
import json
import os
from pathlib import Path
import shutil
import tempfile
import unittest

import ios_native_corpus as corpus


def shape_review(case):
    """Shape-only oracle for validator tests, never an SDK/cryptographic receipt."""
    source = case.manifest["review"]
    value = copy.deepcopy(source)
    value.update({"schema_version": 2, "network": case.network, "scope": {"kind": "single"},
                  "fee_above_standard": False,
                  "request_id": "12" * 32, "request_digest": "34" * 32,
                  "account_commitment": case.manifest["base_account_commitment"]})
    for name in ("inputs", "pool_balances", "required_signatures"):
        for item in value[name]:
            item["pool"] = corpus.POOLS[item["pool"]]
            if name == "inputs":
                item["authorization"] = corpus.AUTHORIZATIONS[item["authorization"]]
    value["action_counts"] = [{"pool": corpus.POOLS[item["pool"]], "actions": item["logical_actions"]}
                              for item in source["action_counts"]]
    value["outputs"] = [{
        "action_index": index, "address": item["address"], "amount_zat": item["amount_zat"],
        "pool": corpus.POOLS[item["pool"]], "role": corpus.ROLES[item["role"]],
        "address_kind": "sapling" if item["pool"] == "Sapling" else "unified",
        "receiver_kind": "sapling" if item["pool"] == "Sapling" else "orchard",
        "receiver_hex": "00" * 43, "memo_kind": "empty", "memo_hex": "f6" + "00" * 511,
    } for index, item in enumerate(source["outputs"])]
    value["resource_usage"] = {"signer_pczt_bytes": case.file_record("compact")["bytes"],
        "total_actions": sum(item["actions"] for item in value["action_counts"]),
        "required_signatures": len(source["required_signatures"]), "review_cbor_bytes": 2048}
    return value


def write_json(path, value):
    path.write_text(json.dumps(value, sort_keys=True) + "\n")


def qr_shape(directory, message, fragment_bytes, ur_type):
    directory.mkdir()
    write_json(directory / "frames.json", {
        "synthetic": True, "message": message, "maxFragmentDataBytes": fragment_bytes,
        "cadenceMs": 250, "quietZoneModules": 4, "moduleScale": 4,
        "frames": [f"ur:{ur_type}/shape-only"],
    })
    for name in ("index.html", "frame-000.svg", "frame-000.pgm"):
        (directory / name).write_text("shape only, not a QR raster")


def generated_shape(case, directory):
    directory.mkdir()
    source = case.manifest_bytes
    account = (case.directory / "account-export.cbor").read_bytes()
    request = (case.directory / "request.cbor").read_bytes()
    (directory / "source-manifest.json").write_bytes(source)
    (directory / "account-export.cbor").write_bytes(account)
    (directory / "request.cbor").write_bytes(request)
    write_json(directory / "expected-review.json", shape_review(case))
    review = (directory / "expected-review.json").read_bytes()
    write_json(directory / "manifest.json", {
        "schema": "vizor.native-corpus-ui-fixture.v1", "case": case.identifier, "network": case.network,
        "source": {"producer_commit": corpus.PRODUCER_COMMIT, "corpus_index_sha256": corpus.INDEX_SHA256},
        "account_export": corpus.commitment(account), "account_ur_type": case.manifest["account_ur_type"],
        "request": corpus.commitment(request), "request_ur_type": case.manifest["request_ur_type"],
        "expected_response_ur_type": case.manifest["response_ur_type"],
        "expected_review": corpus.commitment(review), "source_manifest": corpus.commitment(source),
        "proof_or_finalization_verified": False,
    })
    qr_shape(directory / "account-qr", "AccountExport", 256, case.manifest["account_ur_type"])
    qr_shape(directory / "request-qr", "NativeCorpusSigningRequest", 250,
             case.manifest["request_ur_type"])


class NativeCorpusDescriptorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cases, cls.hashes = corpus.load_corpus()

    def test_exact_pinned_inventory_and_separate_native_network_cases(self):
        self.assertEqual(len(self.hashes), 62)
        self.assertEqual(tuple(case.identifier for case in self.cases), corpus.CASE_IDS)
        for network, count, account_bytes in (("mainnet", 3, 383), ("testnet", 3, 387)):
            cases = corpus.select_cases(network)
            self.assertEqual(len(cases), count)
            self.assertTrue(all(case.network == network and case.file_record("account")["bytes"] == account_bytes
                                for case in cases))
        self.assertNotEqual(self.cases[0].file_record("account")["sha256"],
                            corpus.select_cases("mainnet")[0].file_record("account")["sha256"])
        for value in (None, "", "Mainnet", "regtest", "testnet-maximum-no-change"):
            with self.subTest(network=value), self.assertRaises(RuntimeError):
                corpus.select_cases(value)

    def test_descriptor_returns_fresh_data_and_preserves_owned_external_semantics(self):
        case = next(case for case in self.cases if case.identifier == "mainnet-self-payment")
        first = case.manifest
        first["review"]["external_debit_zat"] = 1
        self.assertEqual(case.manifest["review"]["external_debit_zat"], 20000)
        value = case.verify_review(shape_review(case))
        self.assertEqual(value["external_payment_zat"], 10000)
        self.assertEqual(value["external_debit_zat"], value["fee_zat"])
        self.assertEqual([output["role"] for output in value["outputs"]],
                         ["owned_internal", "owned_external_payment"])

    def test_every_case_preserves_all_frozen_review_facts_and_locations(self):
        for case in self.cases:
            with self.subTest(case=case.identifier):
                value = shape_review(case)
                self.assertEqual(case.verify_review(value), value)

    def test_ui_descriptor_preserves_the_exact_integer_expiry_for_every_case(self):
        for network in ("mainnet", "testnet"):
            cases = corpus.select_cases(network)
            reviews = {case.identifier: shape_review(case) for case in cases}
            descriptor = corpus.decode_json(corpus.lane_descriptor(network, reviews))
            for case, item in zip(cases, descriptor["cases"]):
                expected = case.manifest["review"]["expiry_height"]
                with self.subTest(case=case.identifier):
                    self.assertIs(type(item["review"]["expiry_height"]), int)
                    self.assertEqual(item["review"]["expiry_height"], expected)
                for changed in (expected + 1, float(expected), True):
                    mutated = copy.deepcopy(reviews)
                    mutated[case.identifier]["expiry_height"] = changed
                    with self.subTest(case=case.identifier, expiry=changed), self.assertRaises(RuntimeError):
                        corpus.lane_descriptor(network, mutated)

    def test_required_fee_warning_is_a_boolean_without_policy_recalculation(self):
        case = self.cases[0]
        for flag in (False, True):
            value = shape_review(case)
            value["fee_above_standard"] = flag
            self.assertIs(case.verify_review(value), value)
        for bad in (None, 0, 1, "false"):
            value = shape_review(case)
            value["fee_above_standard"] = bad
            with self.subTest(value=bad), self.assertRaises(RuntimeError):
                case.verify_review(value)
        value = shape_review(case)
        del value["fee_above_standard"]
        with self.assertRaises(RuntimeError):
            case.verify_review(value)

    def test_changed_network_account_scope_amount_role_fee_inputs_and_locations_rejected(self):
        case = next(case for case in self.cases if case.identifier == "mainnet-self-payment")
        mutations = [
            lambda x: x.__setitem__("network", "testnet"),
            lambda x: x.__setitem__("account_commitment", "00" * 32),
            lambda x: x.__setitem__("scope", {"kind": "dependent"}),
            lambda x: x.__setitem__("schema_version", True),
            lambda x: x.__setitem__("fee_zat", True),
            lambda x: x.__setitem__("external_debit_zat", 30000),
            lambda x: x["outputs"][1].__setitem__("role", "external_payment"),
            lambda x: x["outputs"][0].__setitem__("address", "wrong-address"),
            lambda x: x["outputs"][0].__setitem__("amount_zat", 1),
            lambda x: x["outputs"].reverse(),
            lambda x: x["inputs"][0].__setitem__("value_zat", 1),
            lambda x: x["required_signatures"].pop(),
            lambda x: x["required_signatures"][0].__setitem__("action_index", False),
            lambda x: x["action_counts"][0].__setitem__("actions", 1000),
            lambda x: x["resource_usage"].__setitem__("signer_pczt_bytes", 1),
            lambda x: x["resource_usage"].__setitem__("review_cbor_bytes", 65537),
            lambda x: x.__setitem__("unexpected", True),
        ]
        for index, mutation in enumerate(mutations):
            value = shape_review(case)
            mutation(value)
            with self.subTest(mutation=index), self.assertRaises(RuntimeError):
                case.verify_review(value)

    def test_immutable_source_rejects_relabel_replacement_extra_missing_link_and_digest(self):
        mutations = [
            lambda root: (root / "unexpected").write_text("extra"),
            lambda root: (root / "mainnet-ordinary/request.cbor").unlink(),
            lambda root: (root / "mainnet-ordinary/request.cbor").write_bytes(
                (root / "testnet-ordinary/request.cbor").read_bytes()),
            lambda root: (root / "mainnet-ordinary/manifest.json").write_text(
                (root / "mainnet-ordinary/manifest.json").read_text().replace('"mainnet"', '"testnet"')),
            lambda root: (root / "sapling-spend.vk").write_bytes(b"wrong"),
        ]
        for index, mutation in enumerate(mutations):
            with tempfile.TemporaryDirectory(prefix="vault-corpus-descriptor-") as temporary:
                root = Path(temporary) / "corpus"
                shutil.copytree(corpus.CORPUS_ROOT, root)
                mutation(root)
                with self.subTest(mutation=index), self.assertRaises((RuntimeError, OSError)):
                    corpus.load_corpus(root)
        with tempfile.TemporaryDirectory(prefix="vault-corpus-descriptor-") as temporary:
            root = Path(temporary) / "corpus"
            shutil.copytree(corpus.CORPUS_ROOT, root)
            request = root / "mainnet-ordinary/request.cbor"
            external = Path(temporary) / "external"
            request.rename(external)
            request.symlink_to(external)
            with self.assertRaises(OSError):
                corpus.load_corpus(root)
            request.unlink()
            os.link(external, request)
            with self.assertRaises(RuntimeError):
                corpus.load_corpus(root)

    def test_generated_metadata_and_frame_contract_fail_closed(self):
        case = corpus.select_cases("mainnet")[1]
        with tempfile.TemporaryDirectory(prefix="vault-corpus-generated-") as temporary:
            root = Path(temporary) / "generated"
            generated_shape(case, root)
            self.assertEqual(corpus.verify_generated_request(case, root), shape_review(case))
            metadata = json.loads((root / "manifest.json").read_text())
            metadata["proof_or_finalization_verified"] = True
            write_json(root / "manifest.json", metadata)
            with self.assertRaises(RuntimeError):
                corpus.verify_generated_request(case, root)

    def test_duplicate_fields_and_unbounded_or_duplicate_frames_rejected(self):
        with self.assertRaises(RuntimeError):
            corpus.decode_json(b'{"network":"mainnet","network":"testnet"}')
        with self.assertRaises(RuntimeError):
            corpus.decode_json(b'{"amount":NaN}')
        case = corpus.select_cases("testnet")[0]
        with tempfile.TemporaryDirectory(prefix="vault-corpus-frames-") as temporary:
            root = Path(temporary) / "qr"
            ur_type = case.manifest["request_ur_type"]
            qr_shape(root, "NativeCorpusSigningRequest", 250, ur_type)
            data, frames = corpus.read_frames(root, "NativeCorpusSigningRequest", 250, 128, ur_type)
            original = json.loads(data)
            for changed in ([frames[0], frames[0]], [frames[0]] * 129,
                            [f"ur:{case.manifest['request_ur_type']}/" + "x" * 4096], [1]):
                value = copy.deepcopy(original)
                value["frames"] = changed
                write_json(root / "frames.json", value)
                with self.subTest(frames=len(changed)), self.assertRaises(RuntimeError):
                    corpus.read_frames(root, "NativeCorpusSigningRequest", 250, 128, ur_type)

    def test_ui_descriptor_is_bounded_ordered_and_network_specific(self):
        for network in ("mainnet", "testnet"):
            cases = corpus.select_cases(network)
            reviews = {case.identifier: shape_review(case) for case in cases}
            data = corpus.lane_descriptor(network, reviews)
            descriptor = corpus.decode_json(data)
            self.assertEqual(tuple(case["profile"] for case in descriptor["cases"]), corpus.CASES[network])
            self.assertEqual(descriptor["network"], network)
            self.assertLessEqual(len(data), 96 * 1024)
            altered = dict(reviews)
            altered.pop(cases[-1].identifier)
            with self.assertRaises(RuntimeError):
                corpus.lane_descriptor(network, altered)
            altered["unknown"] = shape_review(cases[0])
            with self.assertRaises(RuntimeError):
                corpus.lane_descriptor(network, altered)


if __name__ == "__main__":
    unittest.main()
