#!/usr/bin/env python3
"""Focused contract tests for canonical-paired-android-ios-e2e.py."""
from __future__ import annotations

import copy
from dataclasses import replace
import importlib.util
import json
import os
from pathlib import Path
import shutil
import shlex
import stat
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock


SCRIPT = Path(__file__).with_name("canonical-paired-android-ios-e2e.py")
SPEC = importlib.util.spec_from_file_location("canonical_paired_android_ios_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


def frame(index: int, count: int, letter: str | None = None) -> str:
    return f"ur:bytes/{index}-{count}/{letter or chr(96 + index) * 8}"


class VotingNativeContractTest(unittest.TestCase):
    def setUp(self):
        self.context = MODULE.VotingNativeContext(
            "fresh-scanned-account", "test", "71" * 32, "fresh-stored-session", (3, 8),
        )
        self.value = {
            "requestId": "native-voting-owner", "accountUuid": self.context.account_uuid,
            "network": self.context.network, "roundId": self.context.round_id,
            "bundleIndices": [3, 8], "messageIds": ["fresh-first", "fresh-second"],
            "expectedSignatureCounts": [1, 1],
        }
        self.prepared = MODULE.validate_voting_preparation(self.value, self.context, "voting-multi")
        self.completed = {"roundId": self.context.round_id, "persistedBundleIndices": [3, 8]}
        self.response = b"actual displayed response bytes"

    def persist(self, value=None, context=None, owner=None, response=None):
        return MODULE.validate_voting_persistence(
            self.completed if value is None else value, self.prepared,
            self.context if context is None else context,
            self.prepared.owner if owner is None else owner,
            self.response if response is None else response, self.response,
        )

    def test_single_and_multi_use_exact_native_indices(self):
        self.assertEqual(self.persist(), (3, 8))
        context = replace(self.context, bundle_indices=(11,))
        value = {**self.value, "bundleIndices": [11], "messageIds": ["fresh-only"],
                 "expectedSignatureCounts": [1]}
        prepared = MODULE.validate_voting_preparation(value, context, "voting-single")
        self.assertEqual(prepared.message_ids, ("fresh-only",))

    def test_profiles_are_closed_and_member_count_is_explicit(self):
        for profile in ("ordinary", "voting", "voting-single", "", None):
            with self.subTest(profile=profile), self.assertRaises(MODULE.ContractError):
                MODULE.validate_voting_preparation(self.value, self.context, profile)

    def test_context_rejects_duplicate_unordered_unbounded_or_boolean_indices(self):
        for indices in ((), (3, 3), (8, 3), (-1,), (2**32,), (True,), [3, 8], (1, 2, 3)):
            with self.subTest(indices=indices), self.assertRaises(MODULE.ContractError):
                replace(self.context, bundle_indices=indices)

    def test_preparation_rejects_changed_or_unclosed_native_results(self):
        mutations = [
            {**self.value, key: replacement}
            for key, replacement in (
                ("accountUuid", "foreign"), ("network", "main"), ("roundId", "72" * 32),
                ("requestId", ""), ("bundleIndices", [8, 3]), ("bundleIndices", [3]),
                ("bundleIndices", [True, 8]), ("messageIds", ["same", "same"]),
                ("messageIds", ["only"]), ("expectedSignatureCounts", [1, 2]),
                ("expectedSignatureCounts", [True, 1]), ("expectedSignatureCounts", [1]),
                ("txid", "not-a-payment"),
            )
        ]
        missing = dict(self.value)
        del missing["roundId"]
        for value in [*mutations, missing]:
            with self.subTest(value=value), self.assertRaises(MODULE.ContractError):
                MODULE.validate_voting_preparation(value, self.context, "voting-multi")

    def test_each_native_call_rechecks_account_session_round_network_and_owner(self):
        for field, value in (
            ("account_uuid", "foreign"), ("signing_session_id", "other-session"),
            ("round_id", "72" * 32), ("network", "main"), ("bundle_indices", (3, 9)),
        ):
            with self.subTest(field=field), self.assertRaises(MODULE.ContractError):
                self.persist(context=replace(self.context, **{field: value}))
        with self.assertRaises(MODULE.ContractError):
            self.persist(owner="foreign-owner")

    def test_completion_requires_every_ordered_member_and_exact_round(self):
        for value in (
            {**self.completed, "roundId": "72" * 32},
            *({**self.completed, "persistedBundleIndices": indices}
              for indices in ([], [3], [8, 3], [3, 3], [3, 8, 9], [True, 8])),
        ):
            with self.subTest(value=value), self.assertRaises(MODULE.ContractError):
                self.persist(value=value)

    def test_premature_dart_success_and_payment_receipts_cannot_replace_native_completion(self):
        for value in (
            {"success": True}, {"state": "signed_pending_broadcast", "txid": "payment"},
            {**self.completed, "success": True}, {**self.completed, "outboxAbsentAfterAck": True},
        ):
            with self.subTest(value=value), self.assertRaises(MODULE.ContractError):
                self.persist(value=value)

    def test_acceptance_must_use_exact_displayed_response_and_replay_stays_identical(self):
        for response in (b"", b"changed", bytearray(self.response), b"x" * (MODULE.MAX_CBOR + 1)):
            with self.subTest(length=len(response)), self.assertRaises(MODULE.ContractError):
                self.persist(response=response)
        self.assertEqual(self.persist(), self.persist())


class VotingObserverReceiptTest(unittest.TestCase):
    """Consume the actual committed Companion format goldens; no crypto/provenance claim."""
    def setUp(self):
        self.pins = MODULE.SourcePins("1" * 32, "2" * 64, "testnet", "3" * 40,
                                      "4" * 40, "5" * 40, "6" * 40)
        self.request, self.response = bytes([9, 8, 7]), bytes([4, 5])
        self.load(2)

    @staticmethod
    def compact(value):
        # Dart jsonEncode preserves insertion order, without sort/newline/pretty whitespace.
        return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()

    def load(self, count):
        root = SCRIPT.parent / "fixtures/canonical-voting-observer"
        self.export, self.accept, self.completion = (
            json.loads((root / f"{count}-{name}.json").read_text())
            for name in ("native-voting-export-r0", "native-voting-accept-r0", "native-voting-completion")
        )
        self.context = MODULE.VotingNativeContext(
            "account", "test", "01" * 32, "session", tuple(range(count)),
        )
        self.profile = "voting-single" if count == 1 else "voting-multi"
        self.native = MODULE.validate_native_voting_export(
            self.export, self.request, self.compact(self.export), self.pins,
            self.context, self.profile,
        )

    def validate(self, accepted=None, completion=None, response=None, native=None):
        accepted = self.accept if accepted is None else accepted
        return MODULE.validate_native_voting_completion(
            accepted, self.completion if completion is None else completion,
            self.compact(accepted), self.native if native is None else native,
            self.response if response is None else response, self.pins, self.profile,
        )

    def test_committed_one_and_two_member_goldens_match_actual_compact_receipt_hashes(self):
        for count in (1, 2):
            self.load(count)
            self.assertEqual(self.native.receipt_sha, self.accept["nativeExportReceiptSha256"])
            self.assertEqual(MODULE.sha256_bytes(self.compact(self.accept)),
                             self.completion["nativeAcceptReceiptSha256"])
            rows = self.validate()
            self.assertEqual(tuple(row[0] for row in rows), tuple(range(count)))
            self.assertEqual(self.native.transport_identity()["owner"], "native-owner")

    def test_export_checks_exact_context_source_bytes_size_and_profile(self):
        for key, value in (
            ("source", "companion-native-signing-round"), ("ownerRequestId", ""),
            ("accountUuid", "foreign"), ("nativeNetwork", "main"),
            ("signingSessionId", "foreign"), ("roundId", "02" * 32),
            ("roundIndex", False), ("bundleIndices", [1, 0]),
            ("bundleIndices", [False, 1]), ("messageIds", ["same", "same"]),
            ("expectedSignatureCounts", [1, 2]), ("requestBytes", True),
            ("requestSha256", "7" * 64), ("requestArtifactPath", ""),
            ("txid", "not-a-payment"),
        ):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                MODULE.validate_native_voting_export(
                    {**self.export, key: value}, self.request, self.compact(self.export),
                    self.pins, self.context, self.profile,
                )
        for request in (b"changed", b"", bytearray(self.request), b"a" * (MODULE.MAX_CBOR + 1)):
            with self.subTest(request_type=type(request)), self.assertRaises(MODULE.ContractError):
                MODULE.validate_native_voting_export(
                    self.export, request, self.compact(self.export), self.pins, self.context, self.profile,
                )
        for profile in ("ordinary", "voting-single", "voting", None):
            with self.subTest(profile=profile), self.assertRaises(MODULE.ContractError):
                MODULE.validate_native_voting_export(
                    self.export, self.request, self.compact(self.export), self.pins, self.context, profile,
                )

    def test_every_observer_wrapper_rejects_missing_fields(self):
        for name in ("export", "accept", "completion"):
            original = getattr(self, name)
            for key in original:
                value = dict(original)
                del value[key]
                with self.subTest(name=name, key=key), self.assertRaises(MODULE.ContractError):
                    if name == "export":
                        MODULE.validate_native_voting_export(
                            value, self.request, self.compact(value), self.pins, self.context, self.profile,
                        )
                    else:
                        self.validate(**{"accepted" if name == "accept" else "completion": value})

    def test_accept_and_complete_bind_each_source_owner_context_and_byte_identity(self):
        for name in ("accepted", "completion"):
            original = self.accept if name == "accepted" else self.completion
            for key, value in (
                ("schema", "vizor.canonical-send-complete.v1"), ("source", "payment"),
                ("companionCommit", "7" * 40), ("accountUuid", "foreign"),
                ("nativeNetwork", "main"), ("signingSessionId", "foreign"),
                ("ownerRequestId", "foreign"), ("roundId", "02" * 32),
                ("roundIndex", False), ("bundleIndices", [1, 0]),
                ("messageIds", ["changed", "native:1"]), ("expectedSignatureCounts", [True, 1]),
                ("nativeExportReceiptSha256", "7" * 64), ("requestSha256", "7" * 64),
                ("responseSha256", "7" * 64), ("txid", "not-a-payment"),
            ):
                with self.subTest(name=name, key=key), self.assertRaises(MODULE.ContractError):
                    self.validate(**{name: {**original, key: value}})
        for response in (b"changed", b"", bytearray(self.response), b"a" * (MODULE.MAX_CBOR + 1)):
            with self.subTest(response_type=type(response)), self.assertRaises(MODULE.ContractError):
                self.validate(response=response)
        with self.assertRaises(MODULE.ContractError):
            self.validate(accepted={**self.accept, "responseBytes": True})
        with self.assertRaises(MODULE.ContractError):
            self.validate(completion={**self.completion, "nativeAcceptReceiptSha256": "7" * 64})

    def test_results_require_complete_ordered_indices_on_both_calls(self):
        for key in ("result", "repeatedResult"):
            for indices in ([0], [1, 0], [0, 0], [False, 1]):
                value = copy.deepcopy(self.completion)
                value[key]["persistedBundleIndices"] = indices
                with self.subTest(key=key, indices=indices), self.assertRaises(MODULE.ContractError):
                    self.validate(completion=value)
        with self.assertRaises(MODULE.ContractError):
            self.validate(completion={**self.completion, "result": {"success": True}})

    def test_rows_require_exact_order_shape_lengths_and_identical_repeat(self):
        rows = self.completion["storedSignatures"]
        variants = [rows[:1], list(reversed(rows)), [rows[0], rows[0]],
                    [{**rows[0], "bundleIndex": False}, rows[1]]]
        for key, replacement in (("sig", "00"), ("sig", "G" * 128), ("sighash", "a" * 63),
                                 ("rk", "A" * 64), ("extra", True)):
            variants.append([{**rows[0], key: replacement}, rows[1]])
        for changed in variants:
            with self.subTest(changed=changed), self.assertRaises(MODULE.ContractError):
                self.validate(completion={**self.completion, "storedSignatures": changed,
                                          "repeatedStoredSignatures": copy.deepcopy(changed)})
        changed = copy.deepcopy(rows)
        changed[0]["sig"] = "11" * 64
        with self.assertRaises(MODULE.ContractError):
            self.validate(completion={**self.completion, "repeatedStoredSignatures": changed})
        changed = copy.deepcopy(rows)
        changed[1]["bundleIndex"] = True
        with self.assertRaises(MODULE.ContractError):
            self.validate(completion={**self.completion, "repeatedStoredSignatures": changed})

    def test_receipt_binding_uses_exact_actual_bytes_without_json_reserialization(self):
        pretty = json.dumps(self.export, indent=2).encode() + b"\n"
        native = MODULE.validate_native_voting_export(
            self.export, self.request, pretty, self.pins, self.context, self.profile,
        )
        self.assertNotEqual(native.receipt_sha, self.native.receipt_sha)
        with self.assertRaises(MODULE.ContractError):
            self.validate(native=native)


class CanonicalContractTest(unittest.TestCase):
    def setUp(self) -> None:
        self.pins = MODULE.SourcePins(
            "01" * 16,
            "02" * 32,
            "mainnet",
            "03" * 20,
            "04" * 20,
            "05" * 20,
            "06" * 20,
        )
        self.request = b"canonical request"
        self.owner = "owner-request-0"
        self.account = "account-uuid"

    def native_export(self) -> tuple[dict, bytes, dict]:
        value = {
            **self.pins.companion_header("vizor.canonical-native-export.v1"),
            "ownerRequestId": self.owner,
            "roundIndex": 0,
            "requestSha256": MODULE.sha256_bytes(self.request),
            "source": "companion-native-signing-round",
            "accountUuid": self.account,
            "nativeNetwork": "main",
            "messageIds": ["message-0"],
            "expectedSignatureCounts": [2],
            "transactionIds": ["transaction-0"],
            "expiryHeight": 123,
            "proposalId": 7,
            "requestArtifactPath": "/owned/output/native-request-r0.cbor",
            "requestBytes": len(self.request),
        }
        raw = MODULE.canonical_json(value)
        identity = MODULE.validate_native_export(value, self.request, raw, self.pins)
        return value, raw, identity

    def pixel_record(self, index: int, count: int, value: str) -> dict:
        digest = MODULE.sha256_bytes(value.encode())
        return {
            "expectedOrdinal": index,
            "observedOrdinalBefore": index,
            "observedOrdinalAfter": index,
            "total": count,
            "attempt": 1,
            "decoded": value,
            "decodeError": None,
            "expectedSha256": digest,
            "observedSha256": digest,
            "pngSha256": "11" * 32,
            "sandboxPath": f"/data/user/0/{MODULE.VAULT_PACKAGE}/files/frame-{index}.png",
            "ordinalStable": True,
            "matchesExpected": True,
        }

    def test_source_identity_is_closed_and_runtime_pin_is_explicit(self):
        self.assertEqual(self.pins.companion_commit, "05" * 20)
        advanced = MODULE.SourcePins(
            self.pins.namespace, self.pins.run_id, self.pins.network,
            self.pins.vault_commit, self.pins.vault_tree,
            "ff" * 20, "ee" * 20,
        )
        self.assertEqual(advanced.companion_commit, "ff" * 20)
        with self.assertRaisesRegex(MODULE.ContractError, "namespace"):
            MODULE.SourcePins(
                "ABC", self.pins.run_id, self.pins.network,
                self.pins.vault_commit, self.pins.vault_tree,
                self.pins.companion_commit, self.pins.companion_tree,
            )

    def test_boolean_header_rejects_json_integer_one(self):
        value, raw, _ = self.native_export()
        value["syntheticOnly"] = 1
        with self.assertRaisesRegex(MODULE.ContractError, "source identity"):
            MODULE.validate_native_export(value, self.request, raw, self.pins)

    def test_response_input_binds_persisted_literal_android_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            android_receipt = b'{"schema":"literal-android-response-ready","order":1}\n'
            host_pixel_receipt = b'{"schema":"independent-host-pixel-cycle","order":2}\n'
            receipts = MODULE.persist_response_receipts(
                output, android_receipt, host_pixel_receipt,
            )
            self.assertEqual((output / "response-ready.json").read_bytes(), android_receipt)
            self.assertEqual(
                receipts["captureReceiptSha256"],
                MODULE.sha256_bytes(android_receipt),
            )
            self.assertEqual(
                receipts["responseReadySha256"],
                MODULE.sha256_bytes(android_receipt),
            )
            self.assertEqual(
                receipts["responsePixelSha256"],
                MODULE.sha256_bytes(host_pixel_receipt),
            )
            self.assertNotEqual(
                receipts["captureReceiptSha256"], receipts["responsePixelSha256"],
            )

    def test_complete_bundle_identity_detects_non_runner_component_change(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            selected = root / "Selected.app"
            installed = root / "Installed.app"
            (selected / "Frameworks/App.framework").mkdir(parents=True)
            (selected / "Runner").write_bytes(b"same runner")
            (selected / "Frameworks/App.framework/App").write_bytes(b"same native app")
            (selected / "flutter_assets").mkdir()
            (selected / "flutter_assets/AssetManifest.bin").write_bytes(b"assets-v1")
            shutil.copytree(selected, installed)
            self.assertEqual(MODULE.bundle_identity(selected), MODULE.bundle_identity(installed))
            (installed / "flutter_assets/AssetManifest.bin").write_bytes(b"assets-v2")
            self.assertNotEqual(MODULE.bundle_identity(selected), MODULE.bundle_identity(installed))

    def test_android_runtime_requires_expected_avd_emulation_and_airplane_mode(self):
        MODULE.validate_android_runtime("1\n", "Owned_AVD\nOK\n", "Owned_AVD", "1\n")
        for values in (
            ("0", "Owned_AVD\nOK\n", "Owned_AVD", "1"),
            ("1", "Other_AVD\nOK\n", "Owned_AVD", "1"),
            ("1", "Owned_AVD\nOK\n", "Owned_AVD", "0"),
        ):
            with self.subTest(values=values), self.assertRaises(MODULE.ContractError):
                MODULE.validate_android_runtime(*values)

    def test_request_pixel_budget_covers_two_200ms_cycles(self):
        self.assertEqual(MODULE.request_pixel_budget(1), 20.0)
        budget = MODULE.request_pixel_budget(128)
        self.assertGreaterEqual(budget, 128 * 0.2 * 2 + 5)
        self.assertLess(budget, 120)
        for invalid in (0, 129, True):
            with self.subTest(invalid=invalid), self.assertRaises(MODULE.ContractError):
                MODULE.request_pixel_budget(invalid)

    def test_cycle_validation_requires_one_ordered_primary_cycle(self):
        frames = [frame(1, 3), frame(2, 3), frame(3, 3)]
        self.assertEqual(MODULE.validate_cycle(frames), frames)
        self.assertEqual(MODULE.validate_cycle(["ur:bytes/abcdefgh"]), ["ur:bytes/abcdefgh"])
        for invalid in (
            [],
            [frame(2, 2), frame(1, 2)],
            [frame(1, 3), frame(2, 3)],
            [frame(1, 2), frame(1, 2)],
            ["ur:crypto-psbt/abcd"],
        ):
            with self.subTest(invalid=invalid), self.assertRaises(MODULE.ContractError):
                MODULE.validate_cycle(invalid)

    def test_cycle_collector_ignores_partial_cycle_and_deduplicates_ordinals(self):
        expected = [frame(1, 3), frame(2, 3), frame(3, 3)]
        collector = MODULE.CycleCollector(expected)
        observations = [expected[1], expected[1], expected[0], expected[0], expected[1], expected[1], expected[2]]
        completed = [collector.observe(item) for item in observations]
        self.assertEqual(completed, [False, False, False, False, False, False, True])
        self.assertEqual(collector.frames, expected)

    def test_cycle_collector_completes_across_missed_out_of_order_frames(self):
        values = [frame(2, 3), frame(1, 3), frame(2, 3), frame(3, 3)]
        collector = MODULE.CycleCollector()
        self.assertEqual([collector.observe(item) for item in values], [False, False, False, True])
        self.assertEqual(collector.frames, [frame(1, 3), frame(2, 3), frame(3, 3)])
        with self.assertRaisesRegex(MODULE.ContractError, "count changed"):
            collector.observe(frame(1, 2))

    def test_cycle_collector_rejects_conflicting_repeated_ordinal(self):
        collector = MODULE.CycleCollector()
        collector.observe(frame(2, 3, "b" * 8))
        with self.assertRaisesRegex(MODULE.ContractError, "ordinal changed"):
            collector.observe(frame(2, 3, "z" * 8))

    def test_stable_read_rejects_symlink_and_hardlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "target"
            target.write_bytes(b"payload")
            self.assertEqual(MODULE.stable_read(target, 20), b"payload")
            symlink = root / "symlink"
            symlink.symlink_to(target)
            with self.assertRaises(MODULE.ContractError):
                MODULE.stable_read(symlink, 20)
            hardlink = root / "hardlink"
            os.link(target, hardlink)
            with self.assertRaisesRegex(MODULE.ContractError, "linked"):
                MODULE.stable_read(target, 20)

    def test_atomic_write_is_create_new_and_canonical(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "receipt.json"
            raw = MODULE.atomic_json(path, {"b": 2, "a": 1})
            self.assertEqual(raw, b'{"a":1,"b":2}\n')
            self.assertEqual(path.read_bytes(), raw)
            with self.assertRaisesRegex(MODULE.ContractError, "replace"):
                MODULE.atomic_json(path, {"a": 1})

    def test_native_export_rejects_extra_field_changed_request_and_multiple_pczt(self):
        value, raw, identity = self.native_export()
        self.assertEqual(identity["owner"], self.owner)
        changes = []
        extra = copy.deepcopy(value)
        extra["legacyReview"] = {}
        changes.append(extra)
        changed_hash = copy.deepcopy(value)
        changed_hash["requestSha256"] = "00" * 32
        changes.append(changed_hash)
        multiple = copy.deepcopy(value)
        multiple["messageIds"] = ["m0", "m1"]
        changes.append(multiple)
        for changed in changes:
            with self.subTest(keys=set(changed)), self.assertRaises(MODULE.ContractError):
                MODULE.validate_native_export(changed, self.request, raw, self.pins)

    def test_native_export_rejects_source_pin_different_from_explicit_runtime(self):
        value, raw, _ = self.native_export()
        value["companionCommit"] = "ff" * 20
        with self.assertRaisesRegex(MODULE.ContractError, "source identity"):
            MODULE.validate_native_export(value, self.request, raw, self.pins)

    def test_request_export_binds_exact_native_receipt_pairing_and_displayed_cycle(self):
        export, export_raw, native = self.native_export()
        frames = [frame(1, 2), frame(2, 2)]
        pairing_sha = "44" * 32
        value = {
            **self.pins.companion_header("vizor.canonical-request-export.v1"),
            "source": "companion-native-signing-round",
            "accountUuid": self.account,
            "ownerRequestId": self.owner,
            "roundIndex": 0,
            "nativeExportReceiptSha256": MODULE.sha256_bytes(export_raw),
            "companionRequestArtifactPath": export["requestArtifactPath"],
            "requestSha256": MODULE.sha256_bytes(self.request),
            "requestBytes": len(self.request),
            "pairingSha256": pairing_sha,
            "fragmentDataBytes": 200,
            "requestFrameCount": 2,
            "frames": frames,
            "frameSource": "actual-displayed-widget-cycle",
            "pixelVerificationOwner": "Advanced",
        }
        request_raw = MODULE.canonical_json(value)
        self.assertEqual(
            MODULE.validate_request_export(value, self.request, request_raw, native, pairing_sha, self.pins),
            frames,
        )
        for field, changed_value in (
            ("ownerRequestId", "other-owner"),
            ("pairingSha256", "55" * 32),
            ("frameSource", "string-export"),
            ("frames", list(reversed(frames))),
        ):
            changed = copy.deepcopy(value)
            changed[field] = changed_value
            with self.subTest(field=field), self.assertRaises(MODULE.ContractError):
                MODULE.validate_request_export(changed, self.request, request_raw, native, pairing_sha, self.pins)

    def test_voting_request_transport_keeps_the_agreed_closed_keyset(self):
        _, export_raw, native = self.native_export()
        frames = [frame(1, 2), frame(2, 2)]
        pairing_sha = "44" * 32
        value = {
            **self.pins.companion_header("vizor.canonical-voting-request-export.v1"),
            "source": "companion-native-voting-signing-round",
            "accountUuid": self.account, "ownerRequestId": self.owner,
            "roundIndex": 0, "nativeExportReceiptSha256": MODULE.sha256_bytes(export_raw),
            "companionRequestArtifactPath": "/fixture/output/native-request-r0.cbor",
            "requestSha256": MODULE.sha256_bytes(self.request),
            "requestBytes": len(self.request), "pairingSha256": pairing_sha,
            "fragmentDataBytes": 200, "requestFrameCount": len(frames), "frames": frames,
            "frameSource": "actual-displayed-widget-cycle", "pixelVerificationOwner": "Advanced",
        }
        # This boundary validates transport/source bytes only, not a native vote or stored result.
        def validate(changed, profile):
            return MODULE.validate_request_export(
                changed, self.request, MODULE.canonical_json(changed), native,
                pairing_sha, self.pins, profile=profile,
            )
        for profile in ("voting-single", "voting-multi"):
            with self.subTest(profile=profile):
                self.assertEqual(validate(value, profile), frames)
            for key, replacement in (
                ("source", "companion-native-signing-round"),
                ("schema", "vizor.canonical-request-export.v1"),
                ("ownerRequestId", "foreign"), ("accountUuid", "foreign"),
                ("nativeExportReceiptSha256", "77" * 32),
                ("requestSha256", "88" * 32), ("pairingSha256", "99" * 32),
                ("roundIndex", 1), ("roundIndex", False), ("requestBytes", True),
                ("fragmentDataBytes", 800), ("requestFrameCount", 1),
                ("frames", list(reversed(frames))), ("frameSource", "string-export"),
                ("pixelVerificationOwner", "caller"), ("txid", "not-a-payment"),
                ("roundId", "no-optional-voting-context"),
            ):
                with self.subTest(profile=profile, field=key), self.assertRaises(MODULE.ContractError):
                    validate({**value, key: replacement}, profile)
            for key in value:
                changed = dict(value)
                del changed[key]
                with self.subTest(profile=profile, missing=key), self.assertRaises(MODULE.ContractError):
                    validate(changed, profile)
        for profile in ("ordinary", "voting", "voting-three", "", None):
            with self.subTest(profile=profile), self.assertRaises(MODULE.ContractError):
                validate(value, profile)
        ordinary = {**value, "schema": "vizor.canonical-request-export.v1",
                    "source": "companion-native-signing-round"}
        self.assertEqual(validate(ordinary, "ordinary"), frames)
        for profile in ("voting-single", "voting-multi"):
            with self.subTest(profile=profile), self.assertRaises(MODULE.ContractError):
                validate(ordinary, profile)

    def test_response_ready_requires_authorization_deltas_and_each_pixel_binding(self):
        _, _, native = self.native_export()
        request_frames = [frame(1, 2), frame(2, 2)]
        response_frames = [frame(1, 2, "c" * 8), frame(2, 2, "d" * 8)]
        records = [self.pixel_record(i, 2, value) for i, value in enumerate(response_frames, 1)]
        pixel = {
            "frameCount": 2,
            "framePolicy": "1..12",
            "pixelDecode": "ZXing PURE_BARCODE from displayed response screenshot crop",
            "matchesNativeMatrixFragments": True,
            "captureAttempts": records,
            "frames": records,
        }
        value = {
            **self.pins.vault_header("seal.canonical-paired-android-response-ready.v1", include_run=True),
            "ownerRequestId": self.owner,
            "roundIndex": 0,
            "nativeExportReceiptSha256": native["receiptSha"],
            "requestSha256": native["requestSha"],
            "requestFrameCount": len(request_frames),
            "canonicalCoordinatorAccepted": True,
            "protectedReadDelta": 1,
            "authenticationEventDelta": 2,
            "responseFrameCount": 2,
            "responseFramesSha256": MODULE.frame_cycle_sha(response_frames),
            "frames": response_frames,
            "pixelEvidence": pixel,
        }
        self.assertEqual(MODULE.validate_response_ready(value, native, request_frames, self.pins), response_frames)
        for mutator in (
            lambda item: item.__setitem__("protectedReadDelta", 0),
            lambda item: item.__setitem__("protectedReadDelta", True),
            lambda item: item["pixelEvidence"]["frames"][0].__setitem__("ordinalStable", False),
            lambda item: item["pixelEvidence"]["frames"][1].__setitem__("decoded", response_frames[0]),
        ):
            changed = copy.deepcopy(value)
            mutator(changed)
            with self.assertRaises(MODULE.ContractError):
                MODULE.validate_response_ready(changed, native, request_frames, self.pins)

    def completion_values(self):
        _, _, native = self.native_export()
        response = b"canonical response"
        response_sha = MODULE.sha256_bytes(response)
        accepted = {
            **self.pins.companion_header("vizor.canonical-native-accepted.v1"),
            "ownerRequestId": self.owner,
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "nativeExportReceiptSha256": native["receiptSha"],
            "responseSha256": response_sha,
            "responseBytes": len(response),
            "companionNativeAccepted": True,
        }
        accepted_raw = MODULE.canonical_json(accepted)
        operation = {
            "operationId": self.owner,
            "accountUuid": self.account,
            "state": "signed_pending_broadcast",
            "status": "signed",
            "txid": None,
            "message": None,
            "expiryHeight": 123,
            "createdAtMs": 1,
            "updatedAtMs": 2,
            "requiresAck": False,
        }
        checkpoint = {
            **self.pins.companion_header("vizor.canonical-native-checkpoint.v1"),
            "ownerRequestId": self.owner,
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "preparedOperationId": self.owner,
            "checkpointOperationId": self.owner,
            "responseSha256": response_sha,
            "nativeAcceptedReceiptSha256": MODULE.sha256_bytes(accepted_raw),
            "operation": operation,
        }
        checkpoint_raw = MODULE.canonical_json(checkpoint)
        transport = {
            **self.pins.companion_header("vizor.canonical-transport-ready.v1"),
            "ownerRequestId": self.owner,
            "roundIndex": 0,
            "requestSha256": native["requestSha"],
            "responseSha256": response_sha,
            "nativeReceiptSha256": MODULE.sha256_bytes(checkpoint_raw),
            "preparedOperationId": self.owner,
            "checkpointOperationId": self.owner,
            "companionNativeAccepted": True,
            "camera": {
                "source": "test-owned-current-shared-feed",
                "startCalls": 1,
                "stopCalls": 1,
                "disposeCalls": 1,
                "deliveredFrames": 2,
                "running": False,
            },
        }
        return native, response, accepted, accepted_raw, checkpoint, checkpoint_raw, transport

    def test_native_completion_requires_accept_then_exact_checkpoint_owner(self):
        values = self.completion_values()
        MODULE.validate_native_completion(
            values[2], values[4], values[6], values[0], values[1], values[3], values[5], self.pins,
        )
        for target, field, changed_value in (
            (2, "companionNativeAccepted", False),
            (4, "checkpointOperationId", "other-owner"),
            (4, "nativeAcceptedReceiptSha256", "00" * 32),
            (6, "nativeReceiptSha256", "00" * 32),
        ):
            changed = list(copy.deepcopy(values))
            changed[target][field] = changed_value
            with self.subTest(field=field), self.assertRaises(MODULE.ContractError):
                MODULE.validate_native_completion(
                    changed[2], changed[4], changed[6], changed[0], changed[1],
                    changed[3], changed[5], self.pins,
                )

    def test_transport_receipt_is_exact_and_transport_only(self):
        canonical = b"request bytes"
        value = {
            "kind": "request",
            "bytes": len(canonical),
            "frameCount": 2,
            "sha256": MODULE.sha256_bytes(canonical),
            "verification": "transport-only",
        }
        MODULE.validate_transport_receipt(value, "request", canonical, 2)
        for field, changed in (
            ("verification", "cryptographic"),
            ("frameCount", 1),
            ("sha256", "00" * 32),
        ):
            altered = dict(value)
            altered[field] = changed
            with self.subTest(field=field), self.assertRaises(MODULE.ContractError):
                MODULE.validate_transport_receipt(altered, "request", canonical, 2)

    def test_android_private_write_passes_one_quoted_remote_script(self):
        class Runner:
            def __init__(self):
                self.calls = []

            def run(self, command, **kwargs):
                self.calls.append((command, kwargs))

        runner = Runner()
        exchange = MODULE.AndroidExchange(runner, Path("/sdk/adb"), "emulator-5600", self.pins.namespace)
        exchange.write("request.cbor", b"bytes")
        self.assertEqual(len(runner.calls), 1)
        command, kwargs = runner.calls[0]
        self.assertEqual(command[-2], "-c")
        self.assertEqual(len(command[command.index("sh") + 1:]), 2)
        quoted = command[-1]
        self.assertEqual(shlex.split(quoted), [shlex.split(quoted)[0]])
        unquoted = shlex.split(quoted)[0]
        self.assertIn("test ! -L files/seal-canonical-paired/", unquoted)
        self.assertIn("request.cbor.pending", unquoted)
        self.assertEqual(kwargs["input_bytes"], b"bytes")

    def test_android_private_read_uses_shell_v2_and_preserves_bytes(self):
        runner = SimpleNamespace()
        exchange = MODULE.AndroidExchange(
            runner, Path("/sdk/adb"), "emulator-5600", self.pins.namespace,
        )
        remote = "/data/user/0/com.chainapsis.seal.e2e/files/name with $ shell"
        payload = b"\x00binary\r\nbytes\xff"
        completed = SimpleNamespace(returncode=0, stdout=payload, stderr=b"")
        with mock.patch.object(MODULE.subprocess, "run", return_value=completed) as run:
            self.assertEqual(exchange._read_once(remote, 1024, False), payload)

        command = run.call_args.args[0]
        self.assertEqual(command[:5], [
            "/sdk/adb", "-s", "emulator-5600", "shell", "-T",
        ])
        self.assertEqual(
            command[5:],
            ["run-as", MODULE.VAULT_PACKAGE, "cat", "--", shlex.quote(remote)],
        )

    def test_android_private_read_returns_none_only_for_explicit_missing_path(self):
        exchange = MODULE.AndroidExchange(
            SimpleNamespace(), Path("/sdk/adb"), "emulator-5600", self.pins.namespace,
        )
        remote = "files/missing"
        missing = SimpleNamespace(returncode=1, stdout=b"", stderr=(
            f"cat: {remote}: No such file or directory\n".encode()
        ))
        with mock.patch.object(MODULE.subprocess, "run", return_value=missing):
            self.assertIsNone(exchange._read_once(remote, 1024, True))

        with mock.patch.object(MODULE.subprocess, "run", return_value=missing):
            with self.assertRaisesRegex(MODULE.ContractError, "failed \\(1\\)"):
                exchange._read_once(remote, 1024, False)

        empty = SimpleNamespace(returncode=0, stdout=b"", stderr=b"")
        with mock.patch.object(MODULE.subprocess, "run", return_value=empty):
            with self.assertRaisesRegex(MODULE.ContractError, "artifact is invalid"):
                exchange._read_once("files/empty", 1024, True)

    def test_android_private_read_does_not_hide_other_failures(self):
        exchange = MODULE.AndroidExchange(
            SimpleNamespace(), Path("/sdk/adb"), "emulator-5600", self.pins.namespace,
        )
        for stderr in (
            b"cat: files/inaccessible/receipt.json: Permission denied\n",
            b"run-as: package not debuggable: com.chainapsis.seal.e2e\n",
            b"cat: files/receipt.json: No such file or directory\nextra diagnostic\n",
            b"cat: other/path: No such file or directory\n",
        ):
            failed = SimpleNamespace(returncode=1, stdout=b"", stderr=stderr)
            with self.subTest(stderr=stderr), mock.patch.object(
                MODULE.subprocess, "run", return_value=failed,
            ), self.assertRaisesRegex(MODULE.ContractError, stderr.decode().strip()):
                exchange._read_once("files/receipt.json", 1024, True)

    def instrumentation_output(self, code: int = -1) -> tuple[bytes, dict, bytes, list[str], list[str]]:
        _, _, native = self.native_export()
        request_frames = [frame(1, 2), frame(2, 2)]
        response_frames = [frame(1, 2, "c" * 8), frame(2, 2, "d" * 8)]
        records = [self.pixel_record(i, 2, item) for i, item in enumerate(response_frames, 1)]
        pixels = {
            "frameCount": 2,
            "framePolicy": "1..12",
            "pixelDecode": "ZXing PURE_BARCODE from displayed response screenshot crop",
            "matchesNativeMatrixFragments": True,
            "captureAttempts": records,
            "frames": records,
        }
        response = b"canonical response"
        evidence = {
            "schema": "seal.android-canonical-paired-evidence.v1",
            "namespace": self.pins.namespace,
            "network": self.pins.network,
            "source": "companion-native-signing-round",
            "pairingSha256": "77" * 32,
            "runId": self.pins.run_id,
            "ownerRequestId": native["owner"],
            "roundIndex": 0,
            "nativeExportReceiptSha256": native["receiptSha"],
            "requestSha256": native["requestSha"],
            "requestBytes": len(self.request),
            "requestFrameCount": len(request_frames),
            "canonicalCoordinatorAccepted": True,
            "protectedReadDelta": 1,
            "authenticationEventDelta": 2,
            "responseFramesSha256": MODULE.frame_cycle_sha(response_frames),
            "responseSha256": MODULE.sha256_bytes(response),
            "responseMatrices": {"version": 1, "frames": [{}, {}]},
            "decodedResponseFrames": response_frames,
            "displayedResponseFrames": pixels,
            "retainedOwnerPhase": "IDLE",
            "retainedResponsePresent": True,
            "returnedHome": True,
        }
        raw = (
            "INSTRUMENTATION_RESULT: canonicalPairedEvidence="
            + json.dumps(evidence, separators=(",", ":"))
            + f"\nINSTRUMENTATION_CODE: {code}\n"
        ).encode()
        return raw, native, response, request_frames, response_frames

    def test_android_instrumentation_rejects_failure_code_even_with_process_exit_zero(self):
        raw, native, response, request_frames, response_frames = self.instrumentation_output()
        MODULE.validate_android_instrumentation(
            raw, self.pins, native, "77" * 32, len(self.request),
            request_frames, response_frames, MODULE.sha256_bytes(response),
        )
        failed, native, response, request_frames, response_frames = self.instrumentation_output(code=0)
        with self.assertRaisesRegex(MODULE.ContractError, "INSTRUMENTATION_CODE: -1"):
            MODULE.validate_android_instrumentation(
                failed, self.pins, native, "77" * 32, len(self.request),
                request_frames, response_frames, MODULE.sha256_bytes(response),
            )

    def test_companion_launch_detaches_without_waiting_for_resident_app(self):
        class Runner:
            def __init__(self):
                self.run_calls = []
                self.start_calls = []

            def run(self, command, **kwargs):
                self.run_calls.append((command, kwargs))
                return SimpleNamespace(stdout=b"com.keplr.vizor: 123\n", stderr=b"")

            def start(self, name, command):
                self.start_calls.append((name, command))

        with tempfile.TemporaryDirectory() as directory:
            run = MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
            run.args = SimpleNamespace(
                ios_simulator="AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                adb=Path("/sdk/adb"),
                android_serial="emulator-5600",
            )
            run.pins = self.pins
            run.output = Path(directory)
            run.runner = Runner()
            run.start_apps()
            command = run.runner.run_calls[0][0]
            self.assertEqual(command[:3], ["xcrun", "simctl", "launch"])
            self.assertNotIn("--console", command)
            self.assertEqual([name for name, _ in run.runner.start_calls], ["vault-instrumentation"])
            launch = json.loads((Path(directory) / "companion-launch.json").read_text())
            self.assertFalse(launch["consoleAttached"])
            self.assertTrue(launch["leftResidentForEvidenceReview"])

    def test_transport_decode_compares_decoder_output_to_native_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            decoder = root / "decoder.py"
            decoder.write_text(
                "#!/usr/bin/env python3\n"
                "import hashlib,json,pathlib,sys\n"
                "kind,frames,out=sys.argv[1:]\n"
                "values=json.loads(pathlib.Path(frames).read_text())\n"
                "data=b'canonical'\n"
                "pathlib.Path(out).write_bytes(data)\n"
                "print(json.dumps({'kind':kind,'bytes':len(data),'frameCount':len(values),"
                "'sha256':hashlib.sha256(data).hexdigest(),'verification':'transport-only'},"
                "separators=(',',':')))\n"
            )
            decoder.chmod(decoder.stat().st_mode | stat.S_IXUSR)
            output = root / "evidence"
            output.mkdir()
            runner = MODULE.ProcessRunner(output)
            frames = [frame(1, 2), frame(2, 2)]
            value, raw = MODULE.transport_decode(
                runner, decoder, output, "request", frames, b"canonical",
            )
            self.assertEqual(value, b"canonical")
            self.assertEqual(json.loads(raw)["verification"], "transport-only")
            other = root / "other"
            other.mkdir()
            with self.assertRaisesRegex(MODULE.ContractError, "native bytes"):
                MODULE.transport_decode(runner, decoder, other, "request", frames, b"changed")


if __name__ == "__main__":
    unittest.main()
