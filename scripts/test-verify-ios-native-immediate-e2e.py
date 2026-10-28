#!/usr/bin/env python3
"""Focused orchestration tests for the iOS native Immediate lane."""
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

import ios_native_corpus as current_corpus
import ios_native_immediate_corpus as corpus


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "verify_ios_native_immediate_e2e", ROOT / "scripts/verify-ios-native-immediate-e2e.py")
lane = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = lane
SPEC.loader.exec_module(lane)


class ImmediateLaneTests(unittest.TestCase):
    def test_fixture_identity_uses_both_current_corpora_and_detects_mutation(self):
        actual = lane.fixture_identity()
        _, immediate = corpus.load_corpus()
        _, current = current_corpus.load_corpus()
        expected = {
            **{f"native-immediate-producer/{name}": digest
               for name, digest in immediate.items()},
            **{f"native-producer-roundtrip/{name}": digest
               for name, digest in current.items()},
        }
        self.assertEqual(actual, expected)

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            immediate_root = root / "native-immediate-producer"
            current_root = root / "native-producer-roundtrip"
            shutil.copytree(corpus.CORPUS_ROOT, immediate_root)
            shutil.copytree(current_corpus.CORPUS_ROOT, current_root)
            self.assertEqual(
                lane.fixture_identity(immediate_root, current_root),
                actual,
            )
            index = current_root / "INDEX.json"
            index.write_bytes(index.read_bytes() + b"\n")
            with self.assertRaises(RuntimeError):
                lane.fixture_identity(immediate_root, current_root)

    def test_build_command_selects_only_immediate_corpus_and_network(self):
        command = lane.base.build_command(Path("build"), "generic/platform=iOS Simulator",
                                          network="mainnet", native_immediate=True)
        self.assertIn("VAULT_NATIVE_PRODUCER_CORPUS=native-immediate", command)
        self.assertNotIn("VAULT_NATIVE_PRODUCER_CORPUS=native-roundtrip", command)
        ordinary = lane.base.build_command(Path("build"), "destination", network="testnet")
        self.assertIn("VAULT_NATIVE_PRODUCER_CORPUS=native-roundtrip", ordinary)
        self.assertNotIn("VAULT_NATIVE_PRODUCER_CORPUS=native-immediate", ordinary)

    def test_parse_args_keeps_finalization_explicit(self):
        value = lane.parse_args(["--network", "testnet", "--simulator", "owned",
                                 "--finalize-responses"])
        self.assertEqual(value.network, "testnet")
        self.assertTrue(value.finalize_responses)
        self.assertFalse(value.build_only)

    def test_runtime_provider_uses_immediate_commands_and_current_response(self):
        case = corpus.select_cases("mainnet")[0]
        commands = []
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            response = root / "response.cbor"
            response.write_bytes(b"fresh app response")
            decoded = root / "decoded.json"
            decoded.write_text("{}")
            destination = root / "canonical"
            profile_output = root / "profile"
            profile_output.mkdir()

            def command(arguments, timeout=60):
                arguments = [str(item) for item in arguments]
                commands.append(arguments)
                if "immediate-corpus-response-qr-fixture" in arguments:
                    destination.mkdir()
                    (destination / "response.cbor").write_bytes(response.read_bytes())
                    (destination / "response-qr").mkdir()
                    frames = {"synthetic": True, "message": "ImmediateSigningResponse",
                              "maxFragmentDataBytes": 400, "cadenceMs": 250,
                              "quietZoneModules": 4, "moduleScale": 4,
                              "frames": ["ur:zos-sign-response/response"]}
                    (destination / "response-qr/frames.json").write_text(json.dumps(frames))
                    (destination / "response-qr/expected-matrices.json").write_text("{}")
                    manifest = {
                        "schema": "vizor.native-immediate-response-fixture.v1", "case": case.identifier,
                        "network": case.network,
                        "source": {"producer_commit": corpus.PRODUCER_COMMIT,
                                   "corpus_index_sha256": corpus.INDEX_SHA256},
                        "response": corpus.commitment(response.read_bytes()), "signature_count": case.input_count,
                        "proof_or_finalization_verified": False,
                    }
                    (destination / "manifest.json").write_text(json.dumps(manifest))
                if "finalize-immediate-corpus-response" in arguments:
                    return json.dumps({
                        "schema": "seal.native-immediate-response-finalization.v1",
                        "case": case.identifier, "network": case.network, "txid": "ab" * 32,
                        "proof_and_extraction_verified": True,
                        "all_note_selection_authenticated": False,
                    })
                return ""

            provider = lane.ImmediateRuntimeProvider(
                (case,), {case.identifier: "zos-sign-response"}, finalize=True)
            with mock.patch.object(lane.base, "command", side_effect=command):
                provider.verify_pairing(case, decoded)
                matrix_root = provider.prepare_response(
                    case, response, destination,
                    {"required_signatures": [{} for _ in range(case.input_count)]})
                receipt = provider.verify_response_frames(case, decoded, response, profile_output)
            self.assertEqual(matrix_root, destination / "response-qr")
            stored = corpus.decode_json((profile_output / "proof-finalization.json").read_bytes())
            self.assertEqual(stored["response_sha256"], corpus.digest(response.read_bytes()))
            self.assertEqual(receipt["sha256"], lane.base.sha256(profile_output / "proof-finalization.json"))
            self.assertEqual(receipt["txid"], "ab" * 32)
            invocations = [item[item.index("--") + 1] for item in commands]
            self.assertEqual(invocations, [
                "verify-immediate-corpus-account-frames",
                "immediate-corpus-response-qr-fixture",
                "verify-immediate-corpus-response-frames",
                "finalize-immediate-corpus-response",
            ])

    def test_runtime_provider_rejects_wrong_or_duplicate_finalization_receipt(self):
        case = corpus.select_cases("testnet")[0]
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            decoded, response = root / "decoded.json", root / "response.cbor"
            decoded.write_text("{}")
            response.write_bytes(b"current response")
            provider = lane.ImmediateRuntimeProvider(
                (case,), {case.identifier: "zos-sign-response"}, finalize=True)
            with mock.patch.object(lane.base, "command", side_effect=["", ""]), \
                    self.assertRaises((RuntimeError, ValueError)):
                provider.verify_response_frames(case, decoded, response, root)
            wrong = json.dumps({
                "schema": "seal.native-immediate-response-finalization.v1",
                "case": "main-immediate-3", "network": case.network, "txid": "ab" * 32,
                "proof_and_extraction_verified": True,
                "all_note_selection_authenticated": False,
            })
            with mock.patch.object(lane.base, "command", side_effect=["", wrong]), \
                    self.assertRaises(RuntimeError):
                provider.verify_response_frames(case, decoded, response, root)
            (root / "proof-finalization.json").write_text("existing")
            with mock.patch.object(lane.base, "command", return_value=""), self.assertRaises(RuntimeError):
                provider.verify_response_frames(case, decoded, response, root)

    def test_runtime_provider_without_finalization_emits_no_proof_receipt(self):
        case = corpus.select_cases("mainnet")[0]
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            decoded, response = root / "decoded.json", root / "response.cbor"
            decoded.write_text("{}")
            response.write_bytes(b"current response")
            provider = lane.ImmediateRuntimeProvider(
                (case,), {case.identifier: "zos-sign-response"}, finalize=False)
            with mock.patch.object(lane.base, "command", return_value="") as command:
                receipt = provider.verify_response_frames(case, decoded, response, root)
            self.assertIsNone(receipt)
            self.assertFalse((root / "proof-finalization.json").exists())
            self.assertEqual(command.call_count, 1)

    def test_run_lane_rejects_ambiguous_provider_selection(self):
        case = corpus.select_cases("testnet")[0]
        provider = lane.ImmediateRuntimeProvider(
            (case,), {case.identifier: "zos-sign-response"})
        with self.assertRaises(RuntimeError):
            lane.base.run_lane({}, "simulator", Path("run"), corpus_cases=(case,),
                               corpus_provider=provider)


if __name__ == "__main__":
    unittest.main()
