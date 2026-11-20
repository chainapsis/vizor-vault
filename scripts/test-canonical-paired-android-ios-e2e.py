#!/usr/bin/env python3
"""Focused contract tests for canonical-paired-android-ios-e2e.py."""
from __future__ import annotations

import copy
from dataclasses import replace
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import shutil
import shlex
import sqlite3
import stat
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
import zlib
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


class VotingPairedDriverTest(unittest.TestCase):
    """Receipt examples test formats only; runtime supplies the actual SDK originals."""
    def setUp(self):
        observer = VotingObserverReceiptTest()
        observer.setUp()
        self.pins, self.native = observer.pins, observer.native
        self.request, self.response = observer.request, observer.response
        self.completion_raw = observer.compact(observer.completion)
        self.rows = observer.validate()
        self.profile = observer.profile
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.snapshot = b"format-only coherent snapshot placeholder"
        (self.root / "producer-sidecar-snapshot.db").write_bytes(self.snapshot)
        self.examples = SCRIPT.parent / "fixtures/canonical-voting-paired"
        self.originals_value = json.loads((self.examples / "originals-shape-only.json").read_text())
        for ordinal, row in enumerate(self.originals_value["originals"]):
            path = self.root / f"producer-original-{ordinal}.pczt"
            data = bytes([ordinal + 1, 1])
            path.write_bytes(data)
            row.update(path=str(path), bytes=len(data), sha256=MODULE.sha256_bytes(data))
        self.originals_value["sidecarSnapshotSha256"] = MODULE.sha256_bytes(self.snapshot)
        self.originals_raw = observer.compact(self.originals_value)
        self.originals = self.validate_originals()
        self.stored = json.loads((self.examples / "stored-shape-only.json").read_text())
        self.stored.update(
            nativeCompletionReceiptSha256=MODULE.sha256_bytes(self.completion_raw),
            producerOriginalsReceiptSha256=MODULE.sha256_bytes(self.originals_raw),
            sidecarSnapshotSha256=MODULE.sha256_bytes(self.snapshot),
        )
        self.stored_raw = observer.compact(self.stored)
        self.flow = json.loads((self.examples / "complete-shape-only.json").read_text())
        self.flow.update(nativeCompletionReceiptSha256=MODULE.sha256_bytes(self.completion_raw),
                         storedCheckReceiptSha256=MODULE.sha256_bytes(self.stored_raw))
        self.plan = {
            **self.pins.fixture_header("vizor.current-paired-fixture-plan.v1", self.profile),
            "birthdayHeight": 4000000, "chainTipHeight": 4000003,
            "expectedPairingSha256": "8" * 64, "endpoint": "http://127.0.0.1:12345",
            "funding": {"orchardNoteValues": [], "ironwoodNoteValues": [13000000] * 6},
            "voting": {"roundId": "01" * 32, "snapshotHeight": 4000003,
                       "eaPk": "a" * 64, "ncRoot": "b" * 64, "nullifierImtRoot": "c" * 64,
                       "roundName": "Public paired voting round", "bundleIndices": [0, 1],
                       "treeStateSha256": "d" * 64},
        }

    def validate_originals(self, value=None):
        return MODULE.validate_voting_originals(
            self.originals_value if value is None else value, self.native,
            self.pins, self.profile, self.root,
        )

    def validate_stored(self, value=None):
        return MODULE.validate_voting_stored(
            self.stored if value is None else value, self.native, self.response,
            self.completion_raw, self.originals_raw, self.rows, self.pins, self.profile, self.snapshot,
        )

    def validate_flow(self, value=None):
        return MODULE.validate_voting_flow_completion(
            self.flow if value is None else value, self.native, self.completion_raw,
            self.stored_raw, self.pins,
        )

    def test_all_four_committed_format_examples_bind_the_same_native_owner(self):
        self.validate_stored()
        self.validate_flow()
        transport = json.loads((self.examples / "request-export-shape-only.json").read_text())
        transport["frames"] = ["ur:bytes/shapeonly"]
        self.assertEqual(MODULE.validate_request_export(
            transport, self.request, VotingObserverReceiptTest.compact(transport),
            self.native.transport_identity(), "8" * 64, self.pins, profile=self.profile,
        ), transport["frames"])
        self.assertEqual([item.data for item in self.originals], [b"\x01\x01", b"\x02\x01"])

    def test_new_wrappers_reject_missing_extra_and_cross_source_fields(self):
        for value, validate in ((self.originals_value, self.validate_originals),
                                (self.stored, self.validate_stored), (self.flow, self.validate_flow)):
            variants = [{**value, "unexpected": True}, {**value, "companionCommit": "9" * 40},
                        {**value, "ownerRequestId": "another-owner"}, {**value, "syntheticOnly": 1}]
            variants += [{key: item for key, item in value.items() if key != missing} for missing in value]
            for changed in variants:
                with self.subTest(schema=value["schema"], keys=set(changed)), self.assertRaises(MODULE.ContractError):
                    validate(changed)

    def test_originals_require_unsigned_snapshot_and_exact_ordered_source_bytes(self):
        variants = [
            {**self.originals_value, "signaturesBefore": ["already-signed"]},
            {**self.originals_value, "sidecarSnapshotSha256": "9" * 64},
            {**self.originals_value, "originals": self.originals_value["originals"][:1]},
            {**self.originals_value, "originals": list(reversed(self.originals_value["originals"]))},
        ]
        for key, replacement in (("bundleIndex", False), ("globalOrdinal", True), ("actionIndex", False),
                                 ("messageId", "other"), ("path", "/other/original.pczt"),
                                 ("bytes", True), ("sha256", "9" * 64), ("sighash", "x"), ("rk", "x")):
            changed = copy.deepcopy(self.originals_value)
            changed["originals"][0][key] = replacement
            variants.append(changed)
        for value in variants:
            with self.subTest(value=value), self.assertRaises(MODULE.ContractError):
                self.validate_originals(value)
        path = self.originals[0].path
        # Metadata-only PCZT mutations may preserve a valid signature, but not this byte binding.
        path.write_bytes(b"metadata mutation")
        with self.assertRaises(MODULE.ContractError):
            self.validate_originals()

    def test_stored_and_completion_reject_partial_reordered_changed_or_boolean_results(self):
        for key in ("nativeExportReceiptSha256", "requestSha256", "responseSha256",
                    "nativeCompletionReceiptSha256", "producerOriginalsReceiptSha256", "sidecarSnapshotSha256"):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.validate_stored({**self.stored, key: "9" * 64})
        for rows in (self.stored["storedSignatures"][:1], list(reversed(self.stored["storedSignatures"])),
                     [{**self.stored["storedSignatures"][0], "bundleIndex": False}, self.stored["storedSignatures"][1]]):
            with self.subTest(rows=rows), self.assertRaises(MODULE.ContractError):
                self.validate_stored({**self.stored, "storedSignatures": rows})
        for count in (0, True, 2):
            with self.subTest(count=count), self.assertRaises(MODULE.ContractError):
                self.validate_stored({**self.stored, "storedContinuationTreeStateCalls": count})
        for key, replacement in (("persistedBundleIndices", [0]), ("persistedBundleIndices", [1, 0]),
                                 ("persistedBundleIndices", [False, 1]), ("doneReturnedHome", 1),
                                 ("storedCheckReceiptSha256", "9" * 64)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.validate_flow({**self.flow, key: replacement})
        # Parsed equality cannot replace the literal bytes hashed by the native writer.
        with self.assertRaises(MODULE.ContractError):
            MODULE.validate_voting_stored(self.stored, self.native, self.response,
                self.completion_raw + b"\n", self.originals_raw, self.rows, self.pins, self.profile, self.snapshot)

    def test_plan_closes_profile_network_source_funding_and_round(self):
        for network in ("mainnet", "testnet"):
            pins = replace(self.pins, network=network)
            for profile, count in (("voting-single", 1), ("voting-multi", 2)):
                plan = copy.deepcopy(self.plan)
                plan.update(network=network, profile=profile)
                plan["funding"]["ironwoodNoteValues"] = [13000000] * (1 if count == 1 else 6)
                plan["voting"]["bundleIndices"] = list(range(count))
                MODULE.validate_voting_plan(plan, pins, profile, "8" * 64)
        variants = [{**self.plan, "endpoint": endpoint} for endpoint in (
            "https://remote:443", "http://localhost:1234", "http://127.0.0.1:65536", "http://127.0.0.1:0")]
        for key, value in (("bundleIndices", [False, 1]), ("snapshotHeight", True),
                           ("snapshotHeight", 4000002), ("eaPk", "x"), ("roundName", "other")):
            variants.append({**self.plan, "voting": {**self.plan["voting"], key: value}})
        variants.append({**self.plan, "funding": {"orchardNoteValues": [1], "ironwoodNoteValues": []}})
        for value in variants:
            with self.subTest(value=value), self.assertRaises(MODULE.ContractError):
                MODULE.validate_voting_plan(value, self.pins, self.profile, "8" * 64)

    def test_idle_capture_handles_absent_empty_nonempty_and_real_sqlite_wal(self):
        source = self.root / "actual.db.voting"
        source.write_bytes(b"database bytes")
        wal = Path(str(source) + "-wal")
        for data in (None, b"", b"wal bytes"):
            if data is not None:
                wal.write_bytes(data)
            self.assertEqual(MODULE.capture_idle_sidecar(source), (b"database bytes", data))
        source = self.root / "real.db.voting"
        with sqlite3.connect(source) as connection:
            connection.execute("PRAGMA journal_mode=WAL")
            connection.execute("CREATE TABLE observed(value INTEGER)")
            connection.execute("INSERT INTO observed VALUES(7)")
            connection.commit()
            before = MODULE.capture_idle_sidecar(source)
            stage = self.root / "fixture"
            stage.mkdir()
            raw = MODULE.stage_voting_sidecar(source, stage, "prepared", self.pins, self.profile,
                                              self.native, b"actual ready bytes")
            self.assertEqual(json.loads(raw)["sidecarWalSha256"], MODULE.sha256_bytes(before[1]))
            with sqlite3.connect(stage / "prepared-sidecar.db") as copy_db:
                self.assertEqual(copy_db.execute("PRAGMA integrity_check").fetchone(), ("ok",))
                self.assertEqual(copy_db.execute("SELECT value FROM observed").fetchall(), [(7,)])
            self.assertEqual(MODULE.capture_idle_sidecar(source), before)

    def test_sidecar_capture_rejects_linked_changed_or_oversized_sources(self):
        source = self.root / "live.db.voting"
        source.write_bytes(b"source")
        alias = self.root / "alias"
        alias.symlink_to(source)
        with self.assertRaises(MODULE.ContractError):
            MODULE.capture_idle_sidecar(alias)
        alias.unlink()
        os.link(source, alias)
        with self.assertRaises(MODULE.ContractError):
            MODULE.capture_idle_sidecar(source)
        alias.unlink()
        with mock.patch.object(MODULE, "MAX_DB", 2), self.assertRaises(MODULE.ContractError):
            MODULE.capture_idle_sidecar(source)
        read = MODULE.stable_read
        calls = []
        def changing(path, maximum, **kwargs):
            data = read(path, maximum, **kwargs)
            calls.append(path)
            if len(calls) == 1:
                path.write_bytes(b"changed")
            return data
        with mock.patch.object(MODULE, "stable_read", side_effect=changing), self.assertRaises(MODULE.ContractError):
            MODULE.capture_idle_sidecar(source)

    def test_staging_never_publishes_ready_when_live_sidecar_changes(self):
        stage = self.root / "staging"
        stage.mkdir()
        with mock.patch.object(MODULE, "capture_idle_sidecar", side_effect=[(b"db", b""), (b"changed", b"")]), \
                self.assertRaises(MODULE.ContractError):
            MODULE.stage_voting_sidecar(self.root / "source", stage, "prepared", self.pins,
                                        self.profile, self.native, b"ready")
        self.assertFalse((stage / "prepared-sidecar-staged.json").exists())
        with self.assertRaises(MODULE.ContractError):
            MODULE.stage_voting_sidecar(self.root / "source", stage, "completed", self.pins,
                                        self.profile, self.native, b"ready")

    def verified_receipt(self):
        return {
            "schema": "vault.dynamic-voting-response-verification.v1", "network": self.pins.network,
            "accountCommitment": "a" * 64, "pairingSha256": MODULE.sha256_bytes(b"pairing"),
            "requestSha256": self.native.request_sha, "responseSha256": MODULE.sha256_bytes(self.response),
            "originalPcztSha256": [MODULE.sha256_bytes(item.data) for item in self.originals],
            "roundId": self.native.prepared.context.round_id, "roundName": self.plan["voting"]["roundName"],
            "snapshotHeight": self.plan["voting"]["snapshotHeight"], "hotkeyAddress": "public fixture recipient",
            "rawAmountZat": 26000000, "delegatedAmountZat": 20000000, "memberDelegatedAmountsZat": [10000000]*2,
            "feeZat": 0, "totalLeavingZat": 0, "memberRequestDigests": ["d"*64, "e"*64],
            "memberCount": 2, "signatureCount": 2,
            "signatureMapping": [{"ordinal": item.ordinal, "pool": "ironwood", "actionIndex": 0,
                "originalPcztSha256": MODULE.sha256_bytes(item.data)} for item in self.originals],
        }

    def verify(self, value):
        MODULE.validate_voting_verification(value, self.native, b"pairing", self.response,
            self.originals, self.pins, self.plan["voting"], "a" * 64)

    def test_dynamic_verifier_binds_actual_original_hashes_mapping_and_review_totals(self):
        value = self.verified_receipt()
        self.verify(value)
        for key, changed in (("originalPcztSha256", list(reversed(value["originalPcztSha256"]))),
                             ("signatureMapping", list(reversed(value["signatureMapping"]))),
                             ("snapshotHeight", True), ("feeZat", False), ("totalLeavingZat", 1),
                             ("memberDelegatedAmountsZat", [10000000]), ("memberCount", True),
                             ("memberRequestDigests", [[], "e" * 64]),
                             ("memberRequestDigests", ["e" * 64] * 2), ("responseSha256", "9" * 64)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.verify({**value, key: changed})

    def test_voting_ui_must_match_independent_actual_review_and_one_approval_read(self):
        verified = self.verified_receipt()
        keys = ("roundId", "roundName", "snapshotHeight", "hotkeyAddress", "delegatedAmountZat",
                "rawAmountZat", "memberRequestDigests", "memberDelegatedAmountsZat")
        value = {**{key: verified[key] for key in keys}, "profile": self.profile,
                 "protectedReadDelta": 1, "authenticationEventDelta": 2, "finishCalls": 1}
        def line(value):
            return b"INSTRUMENTATION_RESULT: canonicalPairedVotingEvidence=" + MODULE.canonical_json(value)
        MODULE.validate_voting_ui_evidence(line(value), verified, self.profile)
        for key, replacement in (("protectedReadDelta", 2), ("finishCalls", True), ("hotkeyAddress", "other"),
                                 ("memberRequestDigests", ["e"*64, "d"*64]), ("rawAmountZat", 1)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                MODULE.validate_voting_ui_evidence(line({**value, key: replacement}), verified, self.profile)
        for raw in (b"", line(value) * 2):
            with self.assertRaises(MODULE.ContractError):
                MODULE.validate_voting_ui_evidence(raw, verified, self.profile)

    def test_wait_parses_and_preserves_one_bounded_read_without_reserializing(self):
        path = self.root / "voting-stored-check.json"
        path.write_bytes(self.stored_raw)
        run = MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
        run.fixture_root, run.started_ns = self.root, 0
        value, raw = run._fixture_wait(path.name)
        self.assertEqual(value, self.stored)
        self.assertEqual(raw, self.stored_raw)
        self.assertNotEqual(raw, MODULE.canonical_json(value))

    def test_dynamic_adapter_passes_the_exact_ordered_originals_and_preserves_raw_stdout(self):
        for mutate_source in (False, True):
            run = MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
            run.output = self.root / ("mutation" if mutate_source else "verification")
            run.output.mkdir()
            run.pins, run.voting_plan = self.pins, self.plan["voting"]
            run.connected = {"accountCommitment": "a" * 64}
            run.args = SimpleNamespace(voting_verifier=Path("/prebuilt/verifier"))
            receipt = VotingObserverReceiptTest.compact(self.verified_receipt())
            def command(argv, **kwargs):
                self.assertEqual(argv[0], run.args.voting_verifier)
                self.assertEqual([path.read_bytes() for path in argv[1:]],
                    [b"pairing", self.request, self.response, *[item.data for item in self.originals]])
                if mutate_source:
                    self.originals[0].path.write_bytes(b"metadata changed after verification started")
                return SimpleNamespace(stdout=receipt, stderr=b"")
            run.command = command
            if mutate_source:
                with self.assertRaises(MODULE.ContractError):
                    run._verify_voting_pixels_response(self.native, b"pairing", self.request,
                                                      self.response, self.originals)
            else:
                value, raw = run._verify_voting_pixels_response(self.native, b"pairing", self.request,
                                                               self.response, self.originals)
                self.assertEqual(raw, receipt)
                self.assertEqual(value, json.loads(raw))
                self.assertEqual((run.output / "voting-verification/verification.json").read_bytes(), receipt)

    def test_voting_driver_orders_actual_export_originals_response_stored_and_home(self):
        """Exercise orchestration only; pixel/crypto adapters have independent focused checks."""
        run = MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
        run.pins, run.profile = self.pins, self.profile
        run.output, run.fixture_root = self.root / "output", self.root
        run.input, run.companion_output = self.root / "app-input", self.root / "app-output"
        for path in (run.output, run.input, run.companion_output):
            path.mkdir()
        run.started_ns, run.voting_context = 0, self.native.prepared.context
        run.connected = {"dbFileName": "actual-wallet.db", "accountCommitment": "a" * 64}
        run.sidecar = self.root / "actual-wallet.db.voting"
        run.sidecar.write_bytes(b"stable actual app sidecar bytes")
        run.report = {"receipts": {}}
        compact = VotingObserverReceiptTest.compact
        observer = VotingObserverReceiptTest()
        observer.setUp()
        exported = observer.export
        exported["requestArtifactPath"] = str(run.companion_output / "native-request-r0.cbor")
        exported_raw = compact(exported)
        self.native = MODULE.validate_native_voting_export(exported, self.request, exported_raw,
            self.pins, run.voting_context, self.profile)
        (run.companion_output / "native-request-r0.cbor").write_bytes(self.request)
        transport = json.loads((self.examples / "request-export-shape-only.json").read_text())
        transport.update(nativeExportReceiptSha256=self.native.receipt_sha,
                         companionRequestArtifactPath=exported["requestArtifactPath"],
                         pairingSha256=MODULE.sha256_bytes(b"pairing"), frames=["ur:bytes/shapeonly"])
        self.originals_value["nativeExportReceiptSha256"] = self.native.receipt_sha
        self.originals_raw = compact(self.originals_value)
        accepted = {**observer.accept, "nativeExportReceiptSha256": self.native.receipt_sha}
        accepted_raw = compact(accepted)
        completed = {**observer.completion, "nativeExportReceiptSha256": self.native.receipt_sha,
                     "nativeAcceptReceiptSha256": MODULE.sha256_bytes(accepted_raw)}
        self.completion_raw = compact(completed)
        self.stored.update(nativeExportReceiptSha256=self.native.receipt_sha,
            nativeCompletionReceiptSha256=MODULE.sha256_bytes(self.completion_raw),
            producerOriginalsReceiptSha256=MODULE.sha256_bytes(self.originals_raw))
        self.stored_raw = compact(self.stored)
        self.flow.update(nativeCompletionReceiptSha256=MODULE.sha256_bytes(self.completion_raw),
                         storedCheckReceiptSha256=MODULE.sha256_bytes(self.stored_raw))
        (self.root / "completed-sidecar-snapshot.db").write_bytes(self.snapshot)
        ready = {**self.pins.fixture_header("vizor.current-paired-voting-export-ready.v1", self.profile),
                 "accountUuid": "account", "ownerRequestId": "native-owner", "dbFileName": "actual-wallet.db",
                 "nativeExportReceiptSha256": self.native.receipt_sha, "requestSha256": self.native.request_sha}
        complete_ready = {**self.pins.fixture_header("vizor.current-paired-voting-native-complete-ready.v1", self.profile),
            "accountUuid": "account", "ownerRequestId": "native-owner",
            "nativeCompletionReceiptSha256": MODULE.sha256_bytes(self.completion_raw)}
        events = []
        local = {"native-voting-export-r0.json": (exported, exported_raw),
                 "request-export.json": (transport, compact(transport)),
                 "voting-export-ready.json": (ready, compact(ready)),
                 "native-voting-accept-r0.json": (accepted, accepted_raw),
                 "native-voting-completion.json": (completed, self.completion_raw),
                 "voting-native-complete-ready.json": (complete_ready, compact(complete_ready)),
                 "voting-complete.json": (self.flow, compact(self.flow))}
        def local_wait(name):
            events.append(name)
            if name == "native-voting-accept-r0.json":
                self.assertEqual((run.input / "response.cbor").read_bytes(), self.response)
            if name == "voting-complete.json":
                self.assertEqual((run.input / "voting-stored-check.json").read_bytes(), self.stored_raw)
            return local[name]
        def fixture_wait(name):
            events.append(name)
            if name == "producer-originals.json":
                self.assertTrue((self.root / "prepared-sidecar-staged.json").exists())
                return self.originals_value, self.originals_raw
            if name == "voting-stored-check.json":
                self.assertTrue((self.root / "completed-sidecar-staged.json").exists())
                self.assertEqual((self.root / "native-voting-completion.json").read_bytes(), self.completion_raw)
                return self.stored, self.stored_raw
            self.assertEqual(name, "fixture-check-complete.json")
            self.assertEqual((self.root / "voting-complete.json").read_bytes(), compact(self.flow))
            return self.flow, compact(self.flow)
        response_frames = ["ur:bytes/responseonly"]
        response_ready = {"pixelEvidence": {}}
        response_sha = MODULE.sha256_bytes(self.response)
        complete = {**self.pins.vault_header("vault.canonical-paired-android-complete.v1", include_run=True),
            "ownerRequestId": "native-owner", "roundIndex": 0, "requestSha256": self.native.request_sha,
            "responseSha256": response_sha, "returnedHome": True}
        def android_wait(name):
            events.append(name)
            value = response_ready if name == "response-ready.json" else complete
            return value, compact(value)
        def write_android(name, data):
            events.append(name)
            if name == "response-consumed.json":
                self.assertIn("voting-stored-check.json", events)
                self.assertEqual(data["nativeReceiptSha256"], MODULE.sha256_bytes(self.completion_raw))
        run._local_wait, run._fixture_wait, run._android_wait = local_wait, fixture_wait, android_wait
        run._voting_pages = lambda: []
        run.android = SimpleNamespace(write=write_android, write_json=write_android)
        run.pixel = SimpleNamespace(capture_cycle=mock.Mock(side_effect=AssertionError("voting used simctl")),
            verify_android_crops=lambda *a: (response_frames, b"response pixels"))
        def request_pixels(*args):
            self.assertTrue((self.root / "prepared-sidecar-staged.json").exists())
            self.assertIn("producer-originals.json", events)
            events.append("validated UIKit burst")
            return transport["frames"], b"request pixels", {
                "requestCaptureTriggerSha256": "c" * 64,
                "requestProducerCaptureSha256": "d" * 64,
            }
        run._voting_request_pixels = request_pixels
        run.runner = SimpleNamespace(finish=lambda: {"vault-instrumentation": b"instrumentation"})
        run._verify_voting_pixels_response = lambda *a: (self.verified_receipt(), b"independent receipt")
        def decode(runner, decoder, output, kind, frames, expected=None):
            return (self.request if kind == "request" else self.response), b"transport receipt"
        run.args = SimpleNamespace(transport_decoder=self.root / "decoder")
        with mock.patch.object(MODULE, "transport_decode", side_effect=decode), \
                mock.patch.object(MODULE, "validate_response_ready", return_value=response_frames), \
                mock.patch.object(MODULE, "validate_android_pixel_evidence", return_value=[]), \
                mock.patch.object(MODULE, "validate_android_instrumentation", return_value={"retainedOwnerPhase": "IDLE"}), \
                mock.patch.object(MODULE, "validate_voting_ui_evidence"):
            run._run_voting(b"pairing", b"pairing ready", b"account pixels")
        self.assertEqual(run.report["status"], "passed")
        self.assertEqual(run.report["receipts"]["requestProducerCaptureSha256"], "d" * 64)
        self.assertLess(events.index("validated UIKit burst"), events.index("request.cbor"))
        self.assertEqual((self.root / "stop").read_bytes(), b"completed\n")
        for first, second in (("producer-originals.json", "response-ready.json"),
                              ("native-voting-completion.json", "voting-stored-check.json"),
                              ("voting-stored-check.json", "response-consumed.json"),
                              ("response-consumed.json", "complete.json")):
            self.assertLess(events.index(first), events.index(second))


class VotingBurstContractTest(unittest.TestCase):
    """Offline synthetic wrappers and decoder stubs, never runtime UIKit evidence."""

    def setUp(self):
        observer = VotingObserverReceiptTest()
        observer.setUp()
        self.pins, self.native, self.request = observer.pins, observer.native, observer.request
        self.frames = [frame(1, 2), frame(2, 2)]
        self.trigger = MODULE.voting_burst_trigger(
            self.native, self.request, b"validated export bytes", self.frames,
            self.pins, "voting-multi", "a" * 64,
        )
        self.trigger_raw = MODULE.canonical_json(self.trigger)
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.parent = self.root / "app-output"
        self.parent.mkdir()
        self.burst = self.parent / "request-pixels-burst"
        self.burst.mkdir()
        self.receipt_path = self.parent / "request-pixels-capture-complete.json"
        self.observed_frames = [self.frames[0], self.frames[1], self.frames[0]]
        self.host_count = 0
        self.vision_dimensions = (1, 1)

        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
        # A real one-pixel PNG for file/header tests. It has no QR; only the
        # separate retained-image verification uses the real Vision executable.
        self.png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0))
                    + chunk(b"IDAT", zlib.compress(b"\x00\xff")) + chunk(b"IEND", b""))
        self.metadata = {
            "syntheticOnly": True, "renderer": MODULE.UIKIT_CAPTURE_METHOD,
            "formFactor": "mobile", "theme": "dark", "logicalViewport": [1.0, 1.0],
            "devicePixelRatio": 1.0, "nativeInsets": [0.0] * 4, "textScale": 1.0,
        }
        metadata = MODULE.canonical_json(self.metadata)
        entries = []
        for index in range(1, 4):
            png, meta = f"voting-request-burst-{index:03d}.png", f"voting-request-burst-{index:03d}.json"
            (self.burst / png).write_bytes(self.png)
            (self.burst / meta).write_bytes(metadata)
            start = (index - 1) * 100_000
            entries.append({
                "attempt": index, "png": png, "pngBytes": len(self.png),
                "pngSha256": MODULE.sha256_bytes(self.png), "metadata": meta,
                "metadataBytes": len(metadata), "metadataSha256": MODULE.sha256_bytes(metadata),
                "captureStartUs": start, "captureEndUs": start + 50_000,
                "captureReadEndUs": start + 60_000, "withinCaptureWindow": True,
            })
        self.value = {
            **self.trigger, "schema": MODULE.VOTING_BURST_COMPLETE,
            "captureTriggerSha256": MODULE.sha256_bytes(self.trigger_raw),
            "captureMethod": MODULE.UIKIT_CAPTURE_METHOD, "limits": MODULE.voting_burst_limits(2),
            "elapsedUs": 300_000, "attemptCount": 3, "totalPngBytes": len(self.png) * 3,
            "acquisitionComplete": True, "deadlineExceeded": False,
            "stopReason": "producer-budget", "attempts": entries,
        }
        self.seal()

    def seal(self):
        self.raw = MODULE.canonical_json(self.value)
        self.receipt_path.write_bytes(self.raw)
        self.receipt_identity = MODULE._snapshot(self.receipt_path.stat())

    def validate(self, value=None):
        return MODULE.validate_voting_burst(
            MODULE.canonical_json(self.value if value is None else value), self.trigger, self.trigger_raw,
        )

    def verify(self, after_decode=None, *, parent=None, minimum_mtime_ns=0):
        output = self.root / f"host-{self.host_count}"
        self.host_count += 1
        output.mkdir()
        verifier = MODULE.PixelVerifier(None, Path("offline-stub"), output, self.pins)
        def decode(path, stem):
            index = int(path.stem.split("-")[-1])
            if after_decode:
                after_decode(index, path)
            return self.observed_frames[index - 1], {
                "width": self.vision_dimensions[0], "height": self.vision_dimensions[1],
            }, b"offline decoder receipt"
        verifier.decode = decode
        return verifier.verify_uikit_burst(
            self.parent if parent is None else parent, self.raw, self.trigger, self.trigger_raw,
            self.receipt_identity, minimum_mtime_ns, {"withinWindow": True}, self.frames,
        )

    def test_full_native_context_and_fresh_nonce_are_in_the_closed_trigger(self):
        self.assertEqual(self.trigger["signingSessionId"], self.native.prepared.context.signing_session_id)
        self.assertEqual(self.trigger["roundId"], self.native.prepared.context.round_id)
        self.assertEqual(self.trigger["ownerRequestId"], self.native.prepared.owner)
        self.assertEqual(self.trigger["captureNonce"], "a" * 64)
        self.assertNotIn("limits", self.trigger)
        self.assertNotIn("frames", self.trigger)
        for nonce in ("", "A" * 64, "a" * 32, True):
            with self.subTest(nonce=nonce), self.assertRaises(MODULE.ContractError):
                MODULE.voting_burst_trigger(self.native, self.request, b"export", self.frames,
                                           self.pins, "voting-multi", nonce)
        wrong_network = replace(self.pins, network="mainnet")
        with self.assertRaisesRegex(MODULE.ContractError, "native network"):
            MODULE.voting_burst_trigger(self.native, self.request, b"export", self.frames,
                                       wrong_network, "voting-multi", "a" * 64)

    def test_voting_burst_limits_keep_the_shared_window_and_current_attempt_formula(self):
        for count, maximum in ((9, 43), (17, 67), (128, 400)):
            limits = MODULE.voting_burst_limits(count)
            self.assertEqual(limits["windowUs"], 20_000_000)
            self.assertEqual(limits["producerWindowUs"], 18_000_000)
            self.assertEqual(limits["publicationReserveUs"], 2_000_000)
            self.assertEqual(limits["maximumAttempts"], maximum)
            self.assertEqual(limits["maxTotalPngBytes"], 67_108_864)
        for invalid in (True, 0, 129):
            with self.assertRaises(MODULE.ContractError):
                MODULE.voting_burst_limits(invalid)

    def test_receipt_rejects_every_missing_extra_or_foreign_trigger_binding(self):
        self.validate()
        for key, value in self.trigger.items():
            if key == "schema":
                continue
            different = not value if type(value) is bool else value + 1 if type(value) is int else value + "foreign"
            for changed in ({k: v for k, v in self.value.items() if k != key},
                            {**self.value, key: different}):
                with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                    self.validate(changed)
        for value in ({**self.value, "unexpected": True}, {**self.value, "schema": MODULE.VOTING_BURST_START},
                      {**self.value, "captureTriggerSha256": "b" * 64}, {**self.value, "roundIndex": False}):
            with self.subTest(value=list(value)), self.assertRaises(MODULE.ContractError):
                self.validate(value)

    def test_fixed_limits_failure_receipts_and_integer_types_fail_closed(self):
        for key, expected in self.value["limits"].items():
            for changed in (expected + 1, True):
                value = copy.deepcopy(self.value)
                value["limits"][key] = changed
                with self.subTest(key=key, changed=changed), self.assertRaises(MODULE.ContractError):
                    self.validate(value)
        for key, changed in (("limits", {}), ("captureMethod", "simctl"), ("elapsedUs", 18_000_001),
                             ("elapsedUs", True), ("attemptCount", 23), ("attemptCount", True),
                             ("totalPngBytes", True), ("totalPngBytes", 67_108_865),
                             ("acquisitionComplete", False), ("acquisitionComplete", 1),
                             ("deadlineExceeded", True), ("deadlineExceeded", 0),
                             ("stopReason", "capture-failed"), ("stopReason", {})):
            with self.subTest(key=key, changed=changed), self.assertRaises(MODULE.ContractError):
                self.validate({**self.value, key: changed})
        with self.assertRaises(MODULE.ContractError):
            MODULE.validate_voting_burst(self.raw + b" " * MODULE.MAX_JSON, self.trigger, self.trigger_raw)

    def test_entry_names_timing_bounds_and_aggregate_are_closed(self):
        variants = []
        for key, changed in (("attempt", False), ("attempt", 2), ("png", "../elsewhere.png"),
                             ("png", "/tmp/elsewhere.png"), ("metadata", "voting-request-burst-001.png"),
                             ("pngBytes", 16_777_217), ("metadataBytes", 32_769),
                             ("pngSha256", "bad"), ("metadataSha256", "A" * 64),
                             ("captureStartUs", True), ("captureEndUs", -1),
                             ("captureReadEndUs", 300_001), ("withinCaptureWindow", False),
                             ("withinCaptureWindow", 1), ("ordinal", 1)):
            value = copy.deepcopy(self.value)
            value["attempts"][0][key] = changed
            variants.append(value)
        overlap = copy.deepcopy(self.value)
        overlap["attempts"][1]["captureStartUs"] = 0
        variants.append(overlap)
        variants += [{**self.value, "attempts": self.value["attempts"][:-1]},
                     {**self.value, "totalPngBytes": self.value["totalPngBytes"] + 1}]
        aggregate = copy.deepcopy(self.value)
        aggregate.update(attemptCount=5, totalPngBytes=64 * 1024 * 1024, elapsedUs=600_000)
        aggregate["attempts"] = [
            {**self.value["attempts"][0], "attempt": i,
             "png": f"voting-request-burst-{i:03d}.png", "metadata": f"voting-request-burst-{i:03d}.json",
             "pngBytes": 16 * 1024 * 1024, "captureStartUs": (i - 1) * 100_000,
             "captureEndUs": (i - 1) * 100_000 + 50_000,
             "captureReadEndUs": (i - 1) * 100_000 + 60_000} for i in range(1, 6)
        ]
        variants.append(aggregate)
        for index, value in enumerate(variants):
            with self.subTest(index=index), self.assertRaises(MODULE.ContractError):
                self.validate(value)
        with self.assertRaisesRegex(MODULE.ContractError, "aggregate exceeds"):
            self.validate(aggregate)

    def test_all_entries_are_vision_checked_with_identical_repeated_ordinals_allowed(self):
        observed = []
        frames, raw = self.verify(lambda index, path: observed.append(index))
        self.assertEqual(frames, self.frames)
        self.assertEqual(observed, [1, 2, 3])
        receipt = json.loads(raw)
        self.assertEqual(receipt["producerCaptureReceiptSha256"], MODULE.sha256_bytes(self.raw))
        self.assertEqual(len(receipt["attempts"]), 3)

    def test_foreign_changed_count_or_incomplete_pixels_never_become_complete_coverage(self):
        for observed in ([self.frames[0]] * 3,
                         [self.frames[0], self.frames[1], "ur:crypto-psbt/abcdefgh"],
                         [self.frames[0], self.frames[1], frame(1, 2, "changed")],
                         [self.frames[0], self.frames[1], frame(1, 3)]):
            self.observed_frames = observed
            with self.subTest(observed=observed), self.assertRaises(MODULE.ContractError):
                self.verify()

    def test_later_decode_failure_is_fatal_after_earlier_complete_coverage(self):
        def fail(index, path):
            if index == 3:
                raise MODULE.ContractError("offline simulated Vision failure")
        with self.assertRaisesRegex(MODULE.ContractError, "Vision failure"):
            self.verify(fail)

    def test_missing_extra_symlink_and_hardlinked_capture_files_fail(self):
        target = self.burst / self.value["attempts"][2]["png"]
        target.unlink()
        with self.assertRaises(MODULE.ContractError):
            self.verify()
        target.symlink_to(self.burst / self.value["attempts"][0]["png"])
        with self.assertRaises(MODULE.ContractError):
            self.verify()
        target.unlink()
        os.link(self.burst / self.value["attempts"][0]["png"], target)
        with self.assertRaises(MODULE.ContractError):
            self.verify()
        target.unlink()
        target.write_bytes(self.png)
        (self.burst / "unlisted.png").write_bytes(self.png)
        with self.assertRaises(MODULE.ContractError):
            self.verify()

    def test_capture_directory_links_and_source_freshness_are_refused(self):
        alias = self.root / "output-alias"
        alias.symlink_to(self.parent)
        with self.assertRaises(MODULE.ContractError):
            self.verify(parent=alias)
        with self.assertRaises(MODULE.ContractError):
            self.verify(minimum_mtime_ns=10**30)
        renamed = self.parent / "old-burst"
        self.burst.rename(renamed)
        self.burst.symlink_to(renamed)
        with self.assertRaises(MODULE.ContractError):
            self.verify()

    def test_same_path_burst_directory_rename_and_recreation_is_refused(self):
        def replace_directory(index, path):
            if index == 1:
                displaced = self.parent / "displaced-burst"
                self.burst.rename(displaced)
                shutil.copytree(displaced, self.burst)
        with self.assertRaisesRegex(MODULE.ContractError, "directory changed"):
            self.verify(replace_directory)

    def test_same_path_output_directory_rename_and_recreation_is_refused(self):
        def replace_parent(index, path):
            if index == 1:
                displaced = self.root / "displaced-output"
                self.parent.rename(displaced)
                shutil.copytree(displaced, self.parent)
        with self.assertRaisesRegex(MODULE.ContractError, "directory changed"):
            self.verify(replace_parent)

    def test_later_directory_append_and_vision_dimension_disagreement_fail_closed(self):
        def append(index, path):
            if index == 3:
                (self.burst / "unlisted.png").write_bytes(self.png)
        with self.assertRaisesRegex(MODULE.ContractError, "directory changed"):
            self.verify(append)
        (self.burst / "unlisted.png").unlink()
        self.seal()
        self.vision_dimensions = (2, 1)
        with self.assertRaisesRegex(MODULE.ContractError, "Vision dimensions"):
            self.verify()

    def test_nonregular_fifo_is_refused_without_waiting_for_a_writer(self):
        target = self.burst / self.value["attempts"][0]["png"]
        target.unlink()
        os.mkfifo(target)
        with self.assertRaisesRegex(MODULE.ContractError, "linked or outside bounds"):
            self.verify()

    def test_changed_or_replaced_early_files_and_manifest_are_rechecked_at_the_end(self):
        for name in (self.value["attempts"][0]["png"], self.value["attempts"][0]["metadata"]):
            target = self.burst / name
            original = target.read_bytes()
            def replace_early(index, path):
                if index == 3:
                    target.unlink()
                    target.write_bytes(original)
            self.seal()
            with self.subTest(name=name), self.assertRaises(MODULE.ContractError):
                self.verify(replace_early)
        def replace_manifest(index, path):
            if index == 3:
                self.receipt_path.unlink()
                self.receipt_path.write_bytes(self.raw)
        self.seal()
        with self.assertRaises(MODULE.ContractError):
            self.verify(replace_manifest)

    def test_changed_copied_pixels_and_native_metadata_are_refused(self):
        def change_copy(index, path):
            path.write_bytes(b"changed copy")
        with self.assertRaises(MODULE.ContractError):
            self.verify(change_copy)
        def change_metadata_copy(index, path):
            path.with_suffix(".native.json").write_bytes(b"changed native metadata copy")
        with self.assertRaises(MODULE.ContractError):
            self.verify(change_metadata_copy)
        metadata = {**self.metadata, "renderer": "simctl"}
        raw = MODULE.canonical_json(metadata)
        entry = self.value["attempts"][0]
        (self.burst / entry["metadata"]).write_bytes(raw)
        entry.update(metadataBytes=len(raw), metadataSha256=MODULE.sha256_bytes(raw))
        self.seal()
        with self.assertRaises(MODULE.ContractError):
            self.verify()

    def test_png_hash_size_dimensions_and_metadata_metrics_fail_closed(self):
        for field, changed in (("pngSha256", "b" * 64), ("pngBytes", len(self.png) + 1)):
            previous = self.value["attempts"][0][field]
            self.value["attempts"][0][field] = changed
            self.value["totalPngBytes"] = sum(e["pngBytes"] for e in self.value["attempts"])
            self.seal()
            with self.subTest(field=field), self.assertRaises(MODULE.ContractError):
                self.verify()
            self.value["attempts"][0][field] = previous
            self.value["totalPngBytes"] = sum(e["pngBytes"] for e in self.value["attempts"])
        self.seal()
        for key, changed in (("logicalViewport", [2, 1]), ("logicalViewport", [True, 1]),
                             ("devicePixelRatio", float("nan")), ("textScale", 10**500),
                             ("nativeInsets", [0, -1, 0, 0]), ("extra", "unagreed")):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                MODULE.validate_burst_metadata(MODULE.canonical_json({**self.metadata, key: changed}), self.png)
        for png in (b"not PNG", self.png[:16] + (4097).to_bytes(4, "big") + self.png[20:],
                    self.png[:12] + b"FAKE" + self.png[16:]):
            with self.assertRaises(MODULE.ContractError):
                MODULE.validate_burst_metadata(MODULE.canonical_json(self.metadata), png)

    def arrival(self, *, publish_cost=0.0, validation_cost=0.0, produce=True,
                delayed_publication=False, stale=None, evidence=None):
        root = self.root / f"arrival-{self.host_count}"
        self.host_count += 1
        root.mkdir()
        run = MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
        run.pins, run.profile = self.pins, "voting-multi"
        run.input, run.companion_output, run.output = root / "input", root / "app", root / "host"
        for path in (run.input, run.companion_output, run.output):
            path.mkdir()
        run.report = {}
        run.runner = SimpleNamespace(require_alive=mock.Mock())
        verifier = mock.Mock(return_value=(self.frames, b"offline coverage"))
        run.pixel = SimpleNamespace(verify_uikit_burst=verifier)
        run._capture_ios = mock.Mock(side_effect=AssertionError("simctl fallback"))
        run._local_wait = mock.Mock(side_effect=AssertionError("unbounded local wait"))
        start = run.input / "request-pixels-capture-start.json"
        if stale == "trigger":
            start.write_bytes(b"stale trigger")
        elif stale == "manifest":
            (run.companion_output / "request-pixels-capture-complete.json").write_bytes(b"stale")
        elif stale == "directory":
            (run.companion_output / "request-pixels-burst").mkdir()
        clock = [100.0]
        pending = []
        original_write, original_validate = MODULE.atomic_write, MODULE.validate_voting_burst
        def publish_manifest(data):
            before = run.companion_output.stat()
            (run.companion_output / "request-pixels-burst").mkdir()
            after = run.companion_output.stat()
            if evidence is not None:
                evidence.update(parent_before=before, parent_after=after)
            trigger = json.loads(data)
            value = {**self.value, **trigger, "schema": MODULE.VOTING_BURST_COMPLETE,
                     "captureTriggerSha256": MODULE.sha256_bytes(data)}
            (run.companion_output / "request-pixels-capture-complete.json").write_bytes(
                MODULE.canonical_json(value))
        def publish(path, data):
            raw = original_write(path, data)
            if path == start:
                clock[0] += publish_cost
                if produce:
                    if delayed_publication:
                        pending.append(data)
                    else:
                        publish_manifest(data)
            return raw
        def validate(*args):
            value = original_validate(*args)
            clock[0] += validation_cost
            return value
        def sleep(seconds):
            self.assertGreaterEqual(seconds, 0)
            clock[0] += seconds
            if pending:
                publish_manifest(pending.pop())
        with mock.patch.object(MODULE.secrets, "token_hex", return_value="a" * 64), \
                mock.patch.object(MODULE.time, "monotonic", lambda: clock[0]), \
                mock.patch.object(MODULE.time, "time_ns", return_value=0), \
                mock.patch.object(MODULE.time, "sleep", sleep), \
                mock.patch.object(MODULE, "atomic_write", side_effect=publish), \
                mock.patch.object(MODULE, "validate_voting_burst", side_effect=validate):
            try:
                result = run._voting_request_pixels(
                    self.native, self.request, self.frames, b"validated export bytes",
                )
            finally:
                if evidence is not None:
                    evidence.update(run=run, clock=clock[0], verifier=verifier)
        return result, run, verifier

    def test_host_arrival_binds_the_exact_trigger_and_keeps_producer_and_vision_receipts_separate(self):
        (frames, raw, hashes), run, verifier = self.arrival(publish_cost=1, validation_cost=.1)
        self.assertEqual((frames, raw), (self.frames, b"offline coverage"))
        trigger_raw = (run.input / "request-pixels-capture-start.json").read_bytes()
        producer_raw = (run.output / "request-pixels-capture-complete.json").read_bytes()
        self.assertEqual((run.output / "request-pixels-capture-start.json").read_bytes(), trigger_raw)
        self.assertEqual(hashes, {"requestCaptureTriggerSha256": MODULE.sha256_bytes(trigger_raw),
                                 "requestProducerCaptureSha256": MODULE.sha256_bytes(producer_raw)})
        self.assertNotEqual(hashes["requestProducerCaptureSha256"], MODULE.sha256_bytes(raw))
        timing = run.report["artifacts"]["votingPixelArrival"]
        self.assertEqual(timing["originMonotonic"], 100)
        self.assertEqual(timing["deadlineMonotonic"], 120)
        self.assertTrue(timing["withinWindow"])
        self.assertEqual(verifier.call_args.args[1], producer_raw)
        self.assertFalse((run.input / "request-confirmed.json").exists())
        run._local_wait.assert_not_called()
        run._capture_ios.assert_not_called()

    def test_capture_directory_may_be_created_after_parent_identity_is_pinned(self):
        evidence = {}
        (_, _, _), run, verifier = self.arrival(delayed_publication=True, evidence=evidence)
        before, after = evidence["parent_before"], evidence["parent_after"]
        self.assertEqual((before.st_dev, before.st_ino, before.st_mode),
                         (after.st_dev, after.st_ino, after.st_mode))
        self.assertNotEqual(before.st_nlink, after.st_nlink)
        self.assertTrue((run.companion_output / "request-pixels-burst").is_dir())
        run.runner.require_alive.assert_called_once_with("vault-instrumentation")
        verifier.assert_called_once()

    def test_deadline_starts_before_trigger_publication_and_includes_manifest_validation(self):
        for publication, validation in ((21, 0), (19.5, .6)):
            evidence = {}
            with self.subTest(publication=publication, validation=validation), \
                    self.assertRaises(MODULE.ContractError):
                self.arrival(publish_cost=publication, validation_cost=validation, evidence=evidence)
            evidence["verifier"].assert_not_called()
            self.assertEqual(evidence["run"].report["artifacts"]["votingPixelArrival"]["deadlineMonotonic"], 120)
            self.assertFalse((evidence["run"].input / "request-confirmed.json").exists())

    def test_missing_manifest_uses_only_the_existing_twenty_second_window(self):
        evidence = {}
        with self.assertRaisesRegex(MODULE.ContractError, "in-window UIKit burst"):
            self.arrival(produce=False, evidence=evidence)
        self.assertAlmostEqual(evidence["clock"], 120)
        evidence["verifier"].assert_not_called()
        evidence["run"]._local_wait.assert_not_called()
        evidence["run"]._capture_ios.assert_not_called()

    def test_duplicate_trigger_manifest_or_directory_is_refused_without_overwrite(self):
        for stale in ("trigger", "manifest", "directory"):
            evidence = {}
            with self.subTest(stale=stale), self.assertRaisesRegex(MODULE.ContractError, "already exists"):
                self.arrival(stale=stale, evidence=evidence)

    def test_capture_write_after_seal_and_a_file_changed_during_stable_read_are_refused(self):
        target = self.burst / self.value["attempts"][0]["png"]
        target.write_bytes(self.png)
        with self.assertRaisesRegex(MODULE.ContractError, "after its final manifest"):
            self.verify()
        self.seal()
        descriptor = os.open(self.burst, os.O_RDONLY | os.O_DIRECTORY)
        original_read = MODULE.os.read
        reads = [0]
        def change_during_read(fd, size):
            data = original_read(fd, size)
            reads[0] += 1
            if reads[0] == 1:
                target.write_bytes(b"x" * len(self.png))
            return data
        try:
            with mock.patch.object(MODULE.os, "read", side_effect=change_during_read), \
                    self.assertRaises(MODULE.ContractError):
                MODULE.read_burst_file(descriptor, target.name, MODULE.MAX_PNG, 0)
        finally:
            os.close(descriptor)


class LinkedTexContractTest(unittest.TestCase):
    """Closed receipt/type controls, not cryptographic or producer evidence."""
    def setUp(self):
        self.pins = MODULE.SourcePins("1" * 32, "2" * 64, "testnet", "3" * 40,
                                      "4" * 40, "5" * 40, "6" * 40)
        self.case = "linked-tex-recovery"
        self.request = b"public native original request"
        self.replacement = b"public native replacement request"
        self.parent, self.child, self.fresh_child = (n * 64 for n in ("a", "b", "c"))
        self.value = {
            **self.pins.companion_header("vizor.canonical-linked-tex-facts.v1"),
            "case": self.case, "phase": "original-send", "accountUuid": "account",
            "ownerRequestId": "operation", "requestSha256": MODULE.sha256_bytes(self.request),
            "requestBytes": len(self.request), "requestPrimaryParts": 2,
            "members": [self.member(0, self.parent, 0, 1), self.member(1, self.child, 1, 1)],
            "dependency": {"parentTransactionId": self.parent, "parentOutputIndex": 0,
                           "childTransactionId": self.child, "childInputIndex": 0},
            "recovery": None,
        }
        self.original = self.facts(self.value)

    @staticmethod
    def member(ordinal, txid, inputs, outputs):
        return {"ordinal": ordinal, "messageId": f"message-{ordinal}", "transactionId": txid,
                "pcztSha256": str(ordinal + 1) * 64, "pcztBytes": 512, "requiredSignatures": 1,
                "actions": {"orchard": 0, "ironwood": 1 if not inputs else 0, "sapling": 0,
                            "transparentInputs": inputs, "transparentOutputs": outputs}}

    def facts(self, value, request=None, *, original=None, pins=None, case=None, phase=None):
        return MODULE.validate_linked_tex_facts(
            value, MODULE.canonical_json(value), self.request if request is None else request,
            self.pins if pins is None else pins, self.case if case is None else case,
            value["phase"] if phase is None else phase, original=original,
        )

    def recovery(self, phase="recovery-prepared"):
        return {**self.value, "phase": phase,
                "requestSha256": MODULE.sha256_bytes(self.replacement),
                "requestBytes": len(self.replacement),
                "members": [self.member(0, self.fresh_child, 1, 1)],
                "dependency": {**self.value["dependency"], "childTransactionId": self.fresh_child},
                "recovery": {"originalOwnerRequestId": "operation",
                             "originalPendingReceiptSha256": "d" * 64,
                             "originalChildTransactionId": self.child,
                             "preparedRequestSha256": MODULE.sha256_bytes(self.replacement),
                             "preparedExpiryHeight": 123}}

    def export(self, facts):
        recovery = facts["phase"] != "original-send"
        value = {
            **self.pins.companion_header("vizor.canonical-recovery-native-export.v1" if recovery
                                         else "vizor.canonical-native-export.v1"),
            "ownerRequestId": "operation", "roundIndex": 0, "requestSha256": facts["requestSha"],
            "source": "saved-signing-round" if recovery else "companion-native-signing-round",
            "accountUuid": "account", "nativeNetwork": "test",
            "messageIds": [m[1] for m in facts["members"]],
            "expectedSignatureCounts": [m[3] for m in facts["members"]],
            "transactionIds": [m[2] for m in facts["members"]],
            "expiryHeight": 123, "requestArtifactPath": "/owned/native-request.cbor",
            "requestBytes": facts["requestBytes"],
        }
        value.update({"case": self.case, "phase": facts["phase"]} if recovery else {"proposalId": 7})
        return value

    def validate_export(self, value, facts, request):
        return MODULE.validate_linked_tex_export(value, request, MODULE.canonical_json(value),
                                                  facts, self.pins)

    def test_two_original_members_and_one_saved_member_bind_actual_bytes_and_link(self):
        self.assertEqual(self.original["members"][1][2], self.child)
        for phase in ("recovery-prepared", "recovery-resumed"):
            facts = self.facts(self.recovery(phase), self.replacement, original=self.original)
            self.assertEqual(facts["members"][0][2], self.fresh_child)
            self.assertEqual(facts["dependency"]["parentTransactionId"], self.parent)
            native = self.validate_export(self.export(facts), facts, self.replacement)
            self.assertEqual(native["expiryHeight"], 123)
        self.assertEqual(self.validate_export(self.export(self.original), self.original,
                                             self.request)["owner"], "operation")

    def test_cases_phases_and_network_are_closed(self):
        for case, phase, pins in (
            ("ordinary", "original-send", self.pins),
            (self.case, "recovery", self.pins),
            ("linked-tex", "recovery-resumed", self.pins),
            (self.case, "original-send", replace(self.pins, network="mainnet")),
        ):
            with self.subTest(case=case, phase=phase), self.assertRaises(MODULE.ContractError):
                self.facts(self.value, case=case, phase=phase, pins=pins)
        normal = {**self.value, "case": "linked-tex"}
        self.assertEqual(self.facts(normal, case="linked-tex")["case"], "linked-tex")

    def test_facts_reject_missing_extra_foreign_source_context_and_request(self):
        for key, replacement in (("ownerRequestId", ""), ("accountUuid", ""),
                                 ("requestSha256", "e" * 64), ("requestBytes", True),
                                 ("requestPrimaryParts", False), ("requestPrimaryParts", 129),
                                 ("namespace", "8" * 32), ("phase", "recovery-resumed"),
                                 ("case", "linked-tex"), ("success", True)):
            value = {**self.value, key: replacement}
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.facts(value, phase="original-send")
        for key in self.value:
            value = dict(self.value); del value[key]
            with self.subTest(missing=key), self.assertRaises(MODULE.ContractError):
                self.facts(value, phase="original-send")
        for request in (b"", b"foreign", bytearray(self.request), b"x" * (MODULE.MAX_CBOR+1)):
            with self.subTest(request=type(request)), self.assertRaises(MODULE.ContractError):
                self.facts(self.value, request)

    def test_member_count_order_uniqueness_types_and_action_floor_are_preserved(self):
        changes = [[], self.value["members"][:1], list(reversed(self.value["members"])),
                   [self.value["members"][0]]*2]
        for key, replacement in (("ordinal", True), ("requiredSignatures", True),
                                 ("pcztBytes", 0), ("pcztSha256", "not-a-hash"),
                                 ("transactionId", "not-a-txid"), ("messageId", "")):
            members = copy.deepcopy(self.value["members"])
            members[0][key] = replacement; changes.append(members)
        for key, replacement in (("sapling", 1), ("ironwood", -1),
                                 ("transparentOutputs", False), ("extra", 0)):
            members = copy.deepcopy(self.value["members"])
            members[0]["actions"][key] = replacement; changes.append(members)
        for members in changes:
            with self.subTest(members=members), self.assertRaises(MODULE.ContractError):
                self.facts({**self.value, "members": members})

    def test_dependency_cannot_be_reversed_external_or_outside_member_inputs(self):
        for key, replacement in (("parentTransactionId", self.child),
                                 ("childTransactionId", self.parent),
                                 ("childTransactionId", "f"*64),
                                 ("parentOutputIndex", 1), ("childInputIndex", 1),
                                 ("childInputIndex", False), ("extra", 0)):
            dependency = {**self.value["dependency"], key: replacement}
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.facts({**self.value, "dependency": dependency})

    def test_saved_facts_require_the_same_source_operation_parent_and_original_child(self):
        value = self.recovery()
        for original in (None, {**self.original, "owner": "foreign"},
                         {**self.original, "accountUuid": "foreign"},
                         {**self.original, "pins": replace(self.pins, run_id="e"*64)}):
            with self.subTest(original=original), self.assertRaises(MODULE.ContractError):
                self.facts(value, self.replacement, original=original)
        for key, replacement in (("originalOwnerRequestId", "foreign"),
                                 ("originalPendingReceiptSha256", "bad"),
                                 ("originalChildTransactionId", self.parent),
                                 ("preparedRequestSha256", "f"*64),
                                 ("preparedExpiryHeight", True), ("extra", "x")):
            recovery = {**value["recovery"], key: replacement}
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.facts({**value, "recovery": recovery}, self.replacement, original=self.original)

    def test_recovery_cannot_relabel_the_expired_original_child_as_replacement(self):
        for phase in ("recovery-prepared", "recovery-resumed"):
            value = self.recovery(phase)
            value["members"][0]["transactionId"] = self.child
            value["dependency"]["childTransactionId"] = self.child
            with self.subTest(phase=phase), self.assertRaises(MODULE.ContractError):
                self.facts(value, self.replacement, original=self.original)

    def operation(self, *, final=False):
        return {"operationId": "operation", "accountUuid": "account", "state": "result" if final else "signed_pending_broadcast",
                "status": "broadcasted" if final else None, "txid": self.child if final else None,
                "message": None, "expiryHeight": 123, "createdAtMs": 1, "updatedAtMs": 2,
                "requiresAck": final}

    def pending(self):
        return {**self.pins.companion_header("vizor.canonical-linked-pending.v1"),
                "case": self.case, "phase": "original-send", "accountUuid": "account",
                "ownerRequestId": "operation", "requestSha256": self.original["requestSha"],
                "responseSha256": MODULE.sha256_bytes(b"response"),
                "nativeAcceptedReceiptSha256": MODULE.sha256_bytes(b"accepted"),
                "nativeCheckpointReceiptSha256": MODULE.sha256_bytes(b"checkpoint"),
                "savedOperation": self.operation(), "completionEvents": ["submit", "reconcile"],
                "custodyRetained": True, "sentShown": False, "adoptionCount": 0, "ackCount": 0}

    def check_pending(self, value):
        return MODULE.validate_linked_tex_pending(value, MODULE.canonical_json(value), self.original,
                                                 b"response", b"accepted", b"checkpoint", self.pins,
                                                 native=self.validate_export(self.export(self.original),self.original,self.request))

    def test_pending_requires_unpaid_custody_and_zero_adoption_or_ack(self):
        self.assertEqual(self.check_pending(self.pending())["owner"], "operation")
        for key, replacement in (("ackCount", True), ("ackCount", 1), ("adoptionCount", 1),
                                 ("sentShown", True), ("custodyRetained", False),
                                 ("completionEvents", ["submit", "ack"]),
                                 ("nativeAcceptedReceiptSha256", "e"*64),
                                 ("nativeCheckpointReceiptSha256", "f"*64)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.check_pending({**self.pending(), key: replacement})
        for key, replacement in (("requiresAck", True), ("requiresAck", 0),
                                 ("txid", self.parent), ("status", "broadcasted"),
                                 ("expiryHeight", True), ("expiryHeight", 999), ("createdAtMs", float('nan')),
                                 ("accountUuid", "foreign"), ("operationId", "foreign")):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.check_pending({**self.pending(), "savedOperation": {**self.operation(), key: replacement}})

    def prepared_context(self, *, original_expiry=123, prepared_expiry=123):
        pending_value = self.pending()
        pending_value["savedOperation"]["expiryHeight"] = original_expiry
        original_export = {**self.export(self.original), "expiryHeight": original_expiry}
        pending = MODULE.validate_linked_tex_pending(
            pending_value, MODULE.canonical_json(pending_value), self.original,
            b"response", b"accepted", b"checkpoint", self.pins,
            native=self.validate_export(original_export, self.original, self.request))
        recovery_value = self.recovery()
        recovery_value["recovery"]["originalPendingReceiptSha256"] = pending["receiptSha"]
        recovery_value["recovery"]["preparedExpiryHeight"] = prepared_expiry
        facts = self.facts(recovery_value, self.replacement, original=self.original)
        native = self.validate_export({**self.export(facts), "expiryHeight": prepared_expiry},
                                      facts, self.replacement)
        value = {**self.pins.companion_header("vizor.canonical-linked-prepared.v1"),
                 "case": self.case, "phase": "recovery-prepared", "accountUuid": "account",
                 "ownerRequestId": "operation", "nativeExportReceiptSha256": native["receiptSha"],
                 "requestSha256": facts["requestSha"], "requestBytes": len(self.replacement),
                 "expiryHeight": prepared_expiry, "nativeCloseState": "closed", "returnedHome": True,
                 "savedOperation": dict(pending["operation"]), "acceptCount": 0, "broadcastCount": 0,
                 "adoptionCount": 0, "ackCount": 0}
        return pending, facts, native, value

    def test_prepared_is_request_only_and_bound_to_pending_and_native_export(self):
        pending, facts, native, value = self.prepared_context()
        def check(v):
            return MODULE.validate_linked_tex_prepared(v, MODULE.canonical_json(v), facts,
                                                       native, pending, self.pins)
        self.assertEqual(check(value)["expiryHeight"], 123)
        for key, replacement in (("acceptCount", 1), ("broadcastCount", 1), ("ackCount", True),
                                 ("adoptionCount", 1), ("expiryHeight", 124),
                                 ("nativeCloseState", "busy"), ("returnedHome", False),
                                 ("nativeExportReceiptSha256", "e"*64), ("phase", "recovery-resumed")):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                check({**value, key: replacement})

    def test_prepared_preserves_native_saved_expiry_and_operation_timestamps(self):
        pending, facts, native, value = self.prepared_context()
        for key, replacement in (("expiryHeight", 999), ("createdAtMs", 2), ("updatedAtMs", 1)):
            changed = {**value, "savedOperation": {**value["savedOperation"], key: replacement}}
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                MODULE.validate_linked_tex_prepared(changed, MODULE.canonical_json(changed),
                                                   facts, native, pending, self.pins)

    def test_prepared_distinguishes_original_and_new_request_expiry(self):
        pending, facts, native, value = self.prepared_context(
            original_expiry=4134051, prepared_expiry=4134094)
        def check(v=value, f=facts, n=native):
            return MODULE.validate_linked_tex_prepared(
                v, MODULE.canonical_json(v), f, n, pending, self.pins)
        prepared = check()
        self.assertEqual(prepared["operation"]["expiryHeight"], 4134051)
        self.assertEqual(prepared["expiryHeight"], 4134094)
        for expiry in (4134094, 4134052):
            with self.subTest(saved_expiry=expiry), self.assertRaises(MODULE.ContractError):
                check(v={**value, "savedOperation": {**value["savedOperation"], "expiryHeight": expiry}})
        with self.assertRaises(MODULE.ContractError): check(v={**value, "expiryHeight": 4134051})
        with self.assertRaises(MODULE.ContractError): check(n={**native, "expiryHeight": 4134051})
        with self.assertRaises(MODULE.ContractError):
            check(f={**facts, "recovery": {**facts["recovery"], "preparedExpiryHeight": 4134051}})
        with self.assertRaises(MODULE.ContractError):
            check(v={**value, "expiryHeight": 4134095}, n={**native, "expiryHeight": 4134095})

    def test_resumed_requires_exact_persisted_prepared_bytes_context_members_and_expiry(self):
        pending, prepared_facts, prepared_native, value = self.prepared_context(
            original_expiry=4134051, prepared_expiry=4134094)
        prepared = MODULE.validate_linked_tex_prepared(value, MODULE.canonical_json(value),
                                                       prepared_facts, prepared_native, pending, self.pins)
        resumed_value = self.recovery("recovery-resumed")
        resumed_value["recovery"]["originalPendingReceiptSha256"] = pending["receiptSha"]
        resumed_value["recovery"]["preparedExpiryHeight"] = 4134094
        facts = self.facts(resumed_value, self.replacement, original=self.original)
        native = self.validate_export({**self.export(facts), "expiryHeight": 4134094},
                                      facts, self.replacement)
        def check(facts=facts, native=native, request=self.replacement, saved=prepared):
            MODULE.validate_linked_tex_resume(facts, native, request, prepared_facts,
                                              prepared_native, self.replacement, saved, pending)
        check()
        for key, replacement in (("owner", "foreign"), ("accountUuid", "foreign"),
                                 ("phase", "recovery-prepared"),
                                 ("pins", replace(self.pins, run_id="e"*64)),
                                 ("members", tuple(reversed(self.original["members"])))):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                check(facts={**facts, key: replacement})
        with self.assertRaises(MODULE.ContractError): check(request=b"different")
        with self.assertRaises(MODULE.ContractError): check(native={**native, "expiryHeight": 4134051})
        with self.assertRaises(MODULE.ContractError): check(saved={**prepared, "expiryHeight": 4134051})
        with self.assertRaises(MODULE.ContractError):
            check(facts={**facts, "requestSha": "f"*64})
        with self.assertRaises(MODULE.ContractError):
            check(facts={**facts, "recovery": {**facts["recovery"], "preparedExpiryHeight": 4134095}})
        with self.assertRaises(MODULE.ContractError):
            MODULE.validate_linked_tex_resume(facts, native, self.replacement, prepared_facts,
                {**prepared_native, "expiryHeight": 4134051}, self.replacement, prepared, pending)

    def test_recovery_accept_complete_camera_and_transport_use_distinct_raw_hashes(self):
        facts = self.facts(self.recovery("recovery-resumed"), self.replacement, original=self.original)
        native = self.validate_export(self.export(facts), facts, self.replacement)
        common = {"case": self.case, "phase": "recovery-resumed", "ownerRequestId": "operation",
                  "roundIndex": 0, "requestSha256": facts["requestSha"],
                  "responseSha256": MODULE.sha256_bytes(b"response")}
        accepted = {**self.pins.companion_header("vizor.canonical-recovery-native-accepted.v1"),
                    **common, "nativeExportReceiptSha256": native["receiptSha"],
                    "responseBytes": len(b"response"), "companionNativeAccepted": True}
        accepted_raw = MODULE.canonical_json(accepted)
        camera = {"source": "test-owned-current-shared-feed", "startCalls": 1,
                  "stopCalls": 1, "disposeCalls": 1, "deliveredFrames": 2, "running": False}
        completed = {**self.pins.companion_header("vizor.canonical-recovery-native-complete.v1"),
                     **common, "accountUuid": "account", "nativeExportReceiptSha256": native["receiptSha"],
                     "nativeAcceptedReceiptSha256": MODULE.sha256_bytes(accepted_raw),
                     "nativeCloseState": "closed", "camera": camera}
        completed_raw = MODULE.canonical_json(completed)
        transport = {**self.pins.companion_header("vizor.canonical-recovery-transport-ready.v1"),
                     **common, "nativeReceiptSha256": MODULE.sha256_bytes(completed_raw),
                     "companionNativeAccepted": True, "camera": camera}
        def check(a=accepted, c=completed, t=transport):
            MODULE.validate_linked_tex_recovery_complete(a, c, t, accepted_raw, completed_raw,
                                                          facts, native, b"response", self.pins)
        check()
        for name, record in (("a", accepted), ("c", completed), ("t", transport)):
            for key, replacement in (("ownerRequestId", "foreign"), ("phase", "recovery-prepared"),
                                     ("roundIndex", False), ("requestSha256", "f"*64),
                                     ("responseSha256", "e"*64), ("checkpointOperationId", "operation")):
                with self.subTest(record=name, key=key), self.assertRaises(MODULE.ContractError):
                    check(**{name: {**record, key: replacement}})
        with self.assertRaises(MODULE.ContractError): check(c={**completed, "nativeCloseState": "busy"})
        with self.assertRaises(MODULE.ContractError):
            check(t={**transport, "nativeReceiptSha256": MODULE.sha256_bytes(accepted_raw)})
        for key, replacement in (("startCalls", True), ("disposeCalls", 0),
                                 ("stopCalls", 0), ("deliveredFrames", False), ("running", True)):
            for name, record in (("c", completed), ("t", transport)):
                with self.subTest(camera=key, record=name), self.assertRaises(MODULE.ContractError):
                    check(**{name: {**record, "camera": {**camera, key: replacement}}})

    def result(self, facts):
        result = {**self.operation(final=True), "txid": facts["dependency"]["childTransactionId"]}
        return {**self.pins.companion_header("vizor.canonical-linked-tex-complete.v1"),
                "case": facts["case"], "phase": facts["phase"], "accountUuid": "account",
                "ownerRequestId": "operation", "requestSha256": facts["requestSha"],
                "responseSha256": MODULE.sha256_bytes(b"response"),
                "nativeAcceptedReceiptSha256": MODULE.sha256_bytes(b"accepted"),
                "nativeReceiptSha256": MODULE.sha256_bytes(b"native-complete"),
                "result": result, "adoptedOperationId": "operation",
                "completionEvents": ["submit", "adopt", "ack"], "ack": "acknowledged",
                "outboxAbsentAfterAck": True, "nativeHistoryObserved": True, "doneClearedSendStack": True}

    def check_result(self, value, facts, *, prepared=None):
        return MODULE.validate_linked_tex_result(value, facts, b"response", b"accepted",
                                                b"native-complete", self.pins,
                                                native={"expiryHeight":123}, prepared=prepared)

    def test_final_result_identifies_the_checked_child_not_parent_or_last_history(self):
        facts = self.facts(self.recovery("recovery-resumed"), self.replacement, original=self.original)
        value = self.result(facts)
        pending, pfacts, native, pvalue = self.prepared_context()
        prepared = MODULE.validate_linked_tex_prepared(
            pvalue, MODULE.canonical_json(pvalue), pfacts, native, pending, self.pins)
        self.check_result(value, facts, prepared=prepared)
        for txid in (self.parent, self.child, "f"*64, None):
            with self.subTest(txid=txid), self.assertRaises(MODULE.ContractError):
                self.check_result({**value, "result": {**value["result"], "txid": txid}}, facts, prepared=prepared)
        for key, replacement in (("requiresAck", False), ("status", None), ("operationId", "foreign"), ("expiryHeight", 999)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.check_result({**value, "result": {**value["result"], key: replacement}}, facts, prepared=prepared)

    def test_recovery_result_distinguishes_original_and_prepared_expiry(self):
        pending, pfacts, native, pvalue = self.prepared_context(
            original_expiry=4134051, prepared_expiry=4134094)
        # Isolate terminal validation from Prepared validation, so each expiry
        # regression fails independently on the original host implementation.
        prepared = {"pins": self.pins, "owner": "operation", "accountUuid": "account",
                    "requestSha": pfacts["requestSha"], "expiryHeight": 4134094,
                    "operation": dict(pvalue["savedOperation"])}
        resumed = self.recovery("recovery-resumed")
        resumed["recovery"] = dict(pfacts["recovery"])
        facts = self.facts(resumed, self.replacement, original=self.original)
        value = self.result(facts)
        value["result"]["expiryHeight"] = 4134051
        def check(v=value, n=native, p=prepared):
            MODULE.validate_linked_tex_result(v, facts, b"response", b"accepted",
                b"native-complete", self.pins, native=n, prepared=p)
        check()
        for expiry in (4134094, 4134052):
            with self.subTest(result_expiry=expiry), self.assertRaises(MODULE.ContractError):
                check(v={**value, "result": {**value["result"], "expiryHeight": expiry}})
        with self.assertRaises(MODULE.ContractError): check(n={**native, "expiryHeight": 4134051})
        with self.assertRaises(MODULE.ContractError): check(p={**prepared, "expiryHeight": 4134051})
        with self.assertRaises(MODULE.ContractError):
            check(p={**prepared, "operation": {**prepared["operation"], "expiryHeight": 4134094}})
        with self.assertRaises(MODULE.ContractError): check(p=None)

    def test_ordinary_terminal_expiry_matches_original_native_export(self):
        facts = self.facts({**self.value, "case": "linked-tex"}, case="linked-tex")
        value = self.result(facts)
        value["result"]["expiryHeight"] = 4134051
        def check(v=value, expiry=4134051):
            MODULE.validate_linked_tex_result(v, facts, b"response", b"accepted",
                b"native-complete", self.pins, native={"expiryHeight": expiry})
        check()
        with self.assertRaises(MODULE.ContractError): check(expiry=4134094)
        with self.assertRaises(MODULE.ContractError):
            check(v={**value, "result": {**value["result"], "expiryHeight": 4134094}})

    def test_adoption_precedes_one_ack_and_accept_or_consumed_is_not_delivery(self):
        normal = {**self.value, "case": "linked-tex"}
        facts = self.facts(normal, case="linked-tex")
        value = self.result(facts)
        self.check_result(value, facts)
        for key, replacement in (("completionEvents", ["submit", "ack", "adopt"]),
                                 ("completionEvents", ["submit", "adopt", "ack", "ack"]),
                                 ("adoptedOperationId", "foreign"), ("ack", "absent"),
                                 ("nativeReceiptSha256", "e"*64), ("nativeHistoryObserved", False),
                                 ("outboxAbsentAfterAck", False), ("companionNativeAccepted", True)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.check_result({**value, key: replacement}, facts)
        with self.assertRaises(MODULE.ContractError):
            self.check_result(self.result(self.original), self.original)
        prepared = self.facts(self.recovery(), self.replacement, original=self.original)
        with self.assertRaises(MODULE.ContractError):
            self.check_result(self.result(prepared), prepared)

    def phase_complete(self, phase, index, native, response_sha):
        return {**self.pins.vault_header("vault.canonical-paired-android-linked-phase-complete.v1", include_run=True),
                "case": self.case, "phase": phase, "phaseIndex": index, "ownerRequestId": native["owner"],
                "roundIndex": 0, "requestSha256": native["requestSha"],
                "nativeExportReceiptSha256": native["receiptSha"], "responseSha256": response_sha,
                "returnedHome": True, "retainedOwnerPhase": "IDLE", "retainedResponsePresent": True}

    def test_phase_completion_requires_exact_order_owner_raw_export_and_home(self):
        native = self.validate_export(self.export(self.original), self.original, self.request)
        response_sha = MODULE.sha256_bytes(b"response")
        value = self.phase_complete("original-send", 0, native, response_sha)
        def check(v):
            MODULE.validate_linked_phase_complete(v, self.pins, self.case, "original-send", 0, native, response_sha)
        check(value)
        for key, replacement in (("phase", "recovery-resumed"), ("phaseIndex", True),
                                 ("phaseIndex", 1), ("ownerRequestId", "foreign"),
                                 ("nativeExportReceiptSha256", "e"*64), ("responseSha256", "f"*64),
                                 ("returnedHome", False), ("retainedOwnerPhase", "REVIEWING"),
                                 ("retainedResponsePresent", False), ("extra", True)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                check({**value, key: replacement})

    def test_global_completion_cannot_finish_after_original_or_duplicate_reorder_phase(self):
        raws = [b"exact raw original complete", b"exact raw recovery complete"]
        value = {**self.pins.vault_header("vault.canonical-paired-android-linked-complete.v1", include_run=True),
                 "case": self.case, "signedPhases": ["original-send", "recovery-resumed"],
                 "phaseCompleteReceiptSha256": [MODULE.sha256_bytes(r) for r in raws]}
        MODULE.validate_linked_global_complete(value, self.pins, self.case, raws)
        for key, replacement in (("signedPhases", ["original-send"]),
                                 ("signedPhases", ["recovery-resumed", "original-send"]),
                                 ("signedPhases", ["original-send", "original-send"]),
                                 ("phaseCompleteReceiptSha256", [MODULE.sha256_bytes(raws[0])]*2),
                                 ("phaseCompleteReceiptSha256", list(reversed(value["phaseCompleteReceiptSha256"]))),
                                 ("case", "linked-tex"), ("extra", True)):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                MODULE.validate_linked_global_complete({**value, key: replacement}, self.pins, self.case, raws)
        with self.assertRaises(MODULE.ContractError):
            MODULE.validate_linked_global_complete(value, self.pins, self.case, raws[:1])

    def test_signed_phase_and_path_selection_has_no_prepared_android_exchange(self):
        self.assertEqual(MODULE.linked_signed_phases("linked-tex"), ("original-send",))
        self.assertEqual(MODULE.linked_signed_phases(self.case), ("original-send", "recovery-resumed"))
        root = Path('/owned/namespace')
        self.assertEqual(MODULE.linked_phase_root(root, 'original-send'), root)
        self.assertEqual(MODULE.linked_phase_root(root, 'recovery-prepared'), root/'recovery-prepared')
        for phase in ('../foreign', 'original', 'recovery', '/tmp/foreign'):
            with self.subTest(phase=phase), self.assertRaises(MODULE.ContractError):
                MODULE.linked_phase_root(root, phase)
        android = MODULE.AndroidExchange(None, Path('/not-used/adb'), 'emulator-5600', self.pins.namespace)
        with self.assertRaises(MODULE.ContractError): android.linked_phase('recovery-prepared')

    def test_linked_selection_refuses_wrong_network_or_missing_fixture_before_output(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)/'must-not-exist'
            args = SimpleNamespace(profile=self.case, namespace=self.pins.namespace, run_id=self.pins.run_id,
                                   network='mainnet', vault_commit=self.pins.vault_commit,
                                   vault_tree=self.pins.vault_tree, companion_commit=self.pins.companion_commit,
                                   companion_tree=self.pins.companion_tree, fixture_root=None, output=output)
            with self.assertRaises(MODULE.ContractError): MODULE.CanonicalRun(args)
            args.network='testnet'
            with self.assertRaises(MODULE.ContractError): MODULE.CanonicalRun(args)
            args.profile='linked'
            with self.assertRaises(MODULE.ContractError): MODULE.CanonicalRun(args)
            self.assertFalse(output.exists())

    def test_linked_launch_binds_marker_and_separate_case_without_changing_ordinary_enum(self):
        class Runner:
            def __init__(self): self.started=[]
            def run(self, command, **kwargs): return SimpleNamespace(stdout=b'fixture: 1\n', stderr=b'')
            def start(self, name, command): self.started.append(command)
        class Android:
            def __init__(self): self.markers=[]
            def prepare_linked(self, case, pins): self.markers.append((case,pins))
        with tempfile.TemporaryDirectory() as directory:
            run=MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
            run.profile=self.case; run.pins=self.pins; run.output=Path(directory)
            run.runner=Runner(); run.android=Android()
            run.args=SimpleNamespace(ios_simulator='AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE',
                                     adb=Path('/not-used/adb'),android_serial='emulator-5600')
            run.start_apps()
            self.assertEqual(run.android.markers,[(self.case,self.pins)])
            command=run.runner.started[0]
            self.assertEqual(command[command.index('canonicalProfile')+1], 'ordinary')
            self.assertEqual(command[command.index('canonicalLinkedCase')+1], self.case)

    def test_aggregate_instrumentation_uses_one_real_success_and_all_phase_evidence(self):
        base = CanonicalContractTest(); base.setUp()
        raw, native, response, request_frames, response_frames = base.instrumentation_output()
        evidence = json.loads(raw.splitlines()[0].split(b"=", 1)[1])
        evidence.update(namespace=self.pins.namespace, network="testnet", runId=self.pins.run_id)
        exchanges = [{"phase": phase, "native": native, "request": base.request,
                      "requestFrames": request_frames, "responseFrames": response_frames,
                      "responseSha": MODULE.sha256_bytes(response)}
                     for phase in ("original-send", "recovery-resumed")]
        value = {**self.pins.vault_header("vault.android-canonical-linked-tex-evidence.v1", include_run=True),
                 "case": self.case, "signedPhases": [e["phase"] for e in exchanges],
                 "phases": [{"phase": e["phase"], "evidence": copy.deepcopy(evidence)} for e in exchanges],
                 "globalCompleteSha256": MODULE.sha256_bytes(b"global complete")}
        def check(v=value, trailer=b"\nINSTRUMENTATION_CODE: -1\n"):
            output = b"INSTRUMENTATION_RESULT: canonicalPairedLinkedEvidence="+MODULE.canonical_json(v)+trailer
            return MODULE.validate_linked_android_instrumentation(output,self.pins,self.case,"77"*32,
                                                                   exchanges,b"global complete")
        check()
        for key,replacement in (("signedPhases",["original-send"]),("phases",value["phases"][:1]),
                                ("globalCompleteSha256","e"*64),("case","linked-tex")):
            with self.subTest(key=key),self.assertRaises(MODULE.ContractError):check({**value,key:replacement})
        changed=copy.deepcopy(value);changed["phases"][1]["evidence"]["protectedReadDelta"]=0
        with self.assertRaises(MODULE.ContractError):check(changed)
        for trailer in (b"\nINSTRUMENTATION_CODE: 0\n",b"\nINSTRUMENTATION_CODE: -1\nINSTRUMENTATION_CODE: -1\n"):
            with self.assertRaises(MODULE.ContractError):check(trailer=trailer)

    def test_loopback_receipt_is_required_for_both_submissions_and_actual_paid_child(self):
        value = {**self.pins.fixture_header("vizor.current-paired-loopback-complete.v1",self.case),
                 "txid":self.fresh_child,"rawSha256":"e"*64,"broadcasts":3,"requests":["SendTransaction"]}
        MODULE.validate_linked_loopback(value,self.pins,self.case,self.fresh_child)
        for key,replacement in (("txid",self.parent),("broadcasts",2),("broadcasts",True),
                                ("rawSha256","bad"),("requests",[]),("profile","linked-tex"),("extra",True)):
            with self.subTest(key=key),self.assertRaises(MODULE.ContractError):
                MODULE.validate_linked_loopback({**value,key:replacement},self.pins,self.case,self.fresh_child)

    def test_prepared_rejects_any_transport_signature_or_delivery_artifact(self):
        with tempfile.TemporaryDirectory() as directory:
            app=Path(directory);(app/'input').mkdir();(app/'output').mkdir()
            MODULE.CanonicalRun._linked_prepared_absence(app)
            for root,name in (("input","response.cbor"),("output","native-recovery-accepted-r0.json"),
                              ("output","request-export.json"),("output","send-complete.json")):
                path=app/root/name;path.write_bytes(b'public forbidden artifact')
                with self.subTest(name=name),self.assertRaises(MODULE.ContractError):
                    MODULE.CanonicalRun._linked_prepared_absence(app)
                path.unlink()

    def test_recovery_terminal_keeps_prepared_operation_creation_and_expiry(self):
        pending,facts,native,value=self.prepared_context(original_expiry=4134051,prepared_expiry=4134094)
        prepared=MODULE.validate_linked_tex_prepared(value,MODULE.canonical_json(value),facts,native,pending,self.pins)
        recovered=self.recovery("recovery-resumed")
        recovered["recovery"]["originalPendingReceiptSha256"]=pending["receiptSha"]
        recovered["recovery"]["preparedExpiryHeight"]=4134094
        facts=self.facts(recovered,self.replacement,original=self.original)
        value=self.result(facts)
        value["result"]["expiryHeight"]=4134051
        MODULE.validate_linked_tex_result(value,facts,b"response",b"accepted",b"native-complete",self.pins,native={"expiryHeight":4134094},prepared=prepared)
        for key,replacement in (("createdAtMs",2),("updatedAtMs",1),("expiryHeight",4134094)):
            changed={**value,"result":{**value["result"],key:replacement}}
            with self.subTest(key=key),self.assertRaises(MODULE.ContractError):
                MODULE.validate_linked_tex_result(changed,facts,b"response",b"accepted",b"native-complete",self.pins,native={"expiryHeight":4134094},prepared=prepared)

    def test_native_request_is_staged_before_independent_facts_are_waited(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);app=root/'app';fixture=root/'fixture';local=root/'host'
            for path in (app/'input',app/'output',fixture,local):path.mkdir(parents=True,exist_ok=True)
            run=MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
            run.profile=self.case;run.pins=self.pins;run.companion=app;run.fixture_root=fixture
            run.output=local;run.started_ns=0;run.linked_account='account'
            native=self.export(self.original)
            native['requestArtifactPath']=str(app/'output/native-request-r0.cbor')
            (app/'output/native-request-r0.cbor').write_bytes(self.request)
            def wait(path,name,**kwargs):
                if name=='native-export-r0.json':return native,MODULE.canonical_json(native)
                if name=='request-export.json':return {},b'actual transport'
                if name=='producer-plan-evidence.json':return {},b'actual producer'
                self.assertEqual(name,'linked-tex-facts.json')
                self.assertEqual((fixture/'native-request-r0.cbor').read_bytes(),self.request)
                self.assertEqual((fixture/'native-export-r0.json').read_bytes(),MODULE.canonical_json(native))
                self.assertTrue((fixture/'request-export.json').is_file())
                self.assertTrue((fixture/'producer-plan-evidence.json').is_file())
                return self.value,MODULE.canonical_json(self.value)
            run._linked_wait=wait
            context=run._linked_inputs('original-send')
            self.assertEqual(context['facts']['owner'],'operation')
            self.assertEqual(context['request'],self.request)
            with self.assertRaises(MODULE.ContractError):run._linked_inputs('original-send')

    def test_runner_does_not_create_cold_fixture_directory_before_owner_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);run=MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
            run.companion=root/'app';run.fixture_root=root/'fixture'
            run._linked_wait=mock.Mock(side_effect=MODULE.ContractError('waiting for actual cold export'))
            with self.assertRaisesRegex(MODULE.ContractError,'actual cold export'):
                run._linked_inputs('recovery-prepared',self.original)
            self.assertFalse((run.fixture_root/'recovery-prepared').exists())

    def test_exchange_uses_separate_recovery_receipt_and_current_pixel_budget(self):
        for phase,index in (("original-send",0),("recovery-resumed",1)):
            with self.subTest(phase=phase),tempfile.TemporaryDirectory() as directory:
                root=Path(directory);app=root/'app';fixture=root/'fixture';local=root/'host'
                for path in (app/'input',app/'output',fixture,local):path.mkdir(parents=True,exist_ok=True)
                facts=self.original if index==0 else self.facts(self.recovery(phase),self.replacement,original=self.original)
                request=self.request if index==0 else self.replacement
                native=self.validate_export(self.export(facts),facts,request)
                request_frames=[frame(n,128,chr(97+(n%26))*8) for n in range(1,129)]
                response_frames=[frame(1,2),frame(2,2)]
                class Android:
                    def __init__(self):self.files={}
                    def linked_phase(self,selected):self.phase=selected;return self
                    def write(self,name,data):
                        if name in self.files:raise AssertionError('overwrite')
                        self.files[name]=data;return data
                    def write_json(self,name,value):return self.write(name,MODULE.canonical_json(value))
                android=Android();pixel=mock.Mock()
                pixel.capture_cycle.return_value=(request_frames,b'actual request pixels')
                pixel.verify_android_crops.return_value=(response_frames,b'actual response pixels')
                run=MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
                run.profile=self.case;run.pins=self.pins;run.android=android;run.runner=mock.Mock()
                run.args=SimpleNamespace(pixel_decoder=Path('/never-run'),transport_decoder=Path('/never-run'))
                run._capture_ios=mock.Mock(side_effect=AssertionError('runtime'))
                def wait(path,name,**kwargs):
                    if name=='response-ready.json':return {'pixelEvidence':{}},b'actual response ready'
                    if name=='linked-phase-complete.json':
                        self.assertIn('response-consumed.json',android.files)
                        return self.phase_complete(phase,index,native,MODULE.sha256_bytes(b'response')),b'actual Home complete'
                    return {},b'actual '+name.encode()
                run._linked_wait=wait
                context={'phase':phase,'facts':{**facts,'requestPrimaryParts':128},'factsRaw':b'facts',
                         'native':native,'app':app,'fixture':fixture,'local':local,'request':request,
                         'transport':{'companionRequestArtifactPath':'/owned/native-request.cbor'},
                         'transportRaw':b'transport','expectedPath':'/owned/native-request.cbor'}
                def decode(*args):return (request if args[3]=='request' else b'response'),b'transport receipt'
                with mock.patch.object(MODULE,'PixelVerifier',return_value=pixel),                      mock.patch.object(MODULE,'validate_request_export',return_value=request_frames),                      mock.patch.object(MODULE,'transport_decode',side_effect=decode),                      mock.patch.object(MODULE,'validate_response_ready',return_value=response_frames),                      mock.patch.object(MODULE,'validate_android_pixel_evidence',return_value=[]),                      mock.patch.object(MODULE,'validate_native_completion') as ordinary,                      mock.patch.object(MODULE,'validate_linked_tex_recovery_complete') as recovery:
                    result=run._exchange_linked_phase(context,b'public pairing',index,b'prior complete' if index else None)
                self.assertEqual(pixel.capture_cycle.call_args.kwargs['timeout'],MODULE.request_pixel_budget(128))
                consumed=json.loads(android.files['response-consumed.json'])
                self.assertEqual(result['phase'],phase)
                if index:
                    recovery.assert_called_once();ordinary.assert_not_called()
                    self.assertEqual(consumed['schema'],'vault.canonical-paired-android-recovery-response-consumed.v1')
                    self.assertNotIn('checkpointOperationId',consumed)
                    self.assertNotIn('preparedOperationId',consumed)
                else:
                    ordinary.assert_called_once();recovery.assert_not_called()
                    self.assertEqual(consumed['checkpointOperationId'],'operation')
                self.assertEqual((app/'input/android-response-consumed.json').read_bytes(),android.files['response-consumed.json'])
                self.assertTrue((fixture/'response.cbor').is_file())

    def test_recovery_orchestration_has_two_signed_phases_and_needs_loopback_before_pass(self):
        for missing_loopback, delayed in ((False,True),(False,False),(True,False)):
            with self.subTest(missing_loopback=missing_loopback,delayed=delayed),tempfile.TemporaryDirectory() as directory:
                root=Path(directory);app=root/'app';fixture=root/'fixture';out=root/'host'
                contexts={}
                pending,pfacts,pnative,pvalue=self.prepared_context()
                prepared=MODULE.validate_linked_tex_prepared(pvalue,MODULE.canonical_json(pvalue),pfacts,pnative,pending,self.pins)
                resumed_value=self.recovery('recovery-resumed')
                resumed_value['recovery']['originalPendingReceiptSha256']=pending['receiptSha']
                rfacts=self.facts(resumed_value,self.replacement,original=self.original)
                for phase,facts,request in (('original-send',self.original,self.request),
                        ('recovery-prepared',pfacts,self.replacement),('recovery-resumed',rfacts,self.replacement)):
                    a=MODULE.linked_phase_root(app,phase);f=MODULE.linked_phase_root(fixture,phase);l=out/phase
                    for path in (a/'input',a/'output',f,l):path.mkdir(parents=True,exist_ok=True)
                    native=self.validate_export(self.export(facts),facts,request)
                    contexts[phase]={'phase':phase,'facts':facts,'native':native,'request':request,
                        'app':a,'fixture':f,'local':l,'acceptedRaw':b'accepted',
                        'nativeReceiptRaw':b'checkpoint' if phase=='original-send' else b'native-complete',
                        'response':b'response','responseSha':MODULE.sha256_bytes(b'response'),
                        'completeRaw':phase.encode(),'receipts':{'public':'receipt'}}
                prepared_file=contexts['recovery-prepared']['app']/'output/native-recovery-request-r0.cbor'
                prepared_file.write_bytes(self.replacement)
                final=contexts['recovery-resumed'];result=self.result(rfacts)
                global_value={**self.pins.vault_header('vault.canonical-paired-android-linked-complete.v1',include_run=True),
                    'case':self.case,'signedPhases':['original-send','recovery-resumed'],
                    'phaseCompleteReceiptSha256':[MODULE.sha256_bytes(contexts[p]['completeRaw']) for p in ('original-send','recovery-resumed')]}
                tx=b'actual public transaction payload';(fixture/'captured-final.tx').write_bytes(tx)
                for name in ('captured-parent.tx','captured-original-child.tx','captured-replacement-child.tx'):
                    (fixture/name).write_bytes(tx if name=='captured-replacement-child.tx' else name.encode())
                (root/'fixture-process.json').write_bytes(MODULE.canonical_json({'pid':101,'source':self.pins.companion_commit,'executableSha256':'e'*64}))
                loopback={**self.pins.fixture_header('vizor.current-paired-loopback-complete.v1',self.case),
                    'txid':self.fresh_child,'rawSha256':MODULE.sha256_bytes(tx),'broadcasts':3,'requests':['SendTransaction']}
                run=MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
                run.profile=self.case;run.pins=self.pins;run.companion=app;run.companion_output=app/'output'
                run.fixture_root=fixture;run.output=out;run.started_ns=0;run.report={'status':'incomplete'}
                run.runner=MODULE.ProcessRunner(out)
                stdout_path=out/'vault-instrumentation.stdout.log'
                stdout_path.write_bytes(b'actual aggregate')
                stdout=stdout_path.open('ab');stderr=(out/'vault-instrumentation.stderr.log').open('wb')
                self.addCleanup(stdout.close);self.addCleanup(stderr.close)
                process=SimpleNamespace(poll=mock.Mock(return_value=0),wait=mock.Mock(return_value=0))
                run.runner.children.append(('vault-instrumentation',process,stdout,stderr))
                run.runner.finish=mock.Mock(wraps=run.runner.finish)
                run._linked_inputs=mock.Mock(side_effect=lambda phase,*args:contexts[phase])
                run._exchange_linked_phase=mock.Mock(side_effect=lambda context,*args:context)
                run._android_wait=lambda name:(global_value,MODULE.canonical_json(global_value))
                waiting=[]
                def wait(path,name,**kwargs):
                    if name=='original-pending.json':
                        run.runner.finish.assert_not_called();value=self.pending()
                    elif name=='recovery-prepared-complete.json':
                        run.runner.finish.assert_not_called();value=pvalue
                    elif name=='send-complete.json':value=result
                    elif name=='loopback-complete.json':
                        if missing_loopback:raise MODULE.ContractError('no actual fixture proof')
                        value=loopback
                    elif name=='fixture-exit.json':
                        value={**self.pins.companion_header('vizor.canonical-linked-fixture-exit.v1'),
                               'case':self.case,'pid':101,'exitCode':0,'executableSha256':'e'*64}
                    else:raise AssertionError(name)
                    if delayed and name in ('send-complete.json','loopback-complete.json','fixture-exit.json'):
                        waiting.append((path/name,value))
                        return MODULE.CanonicalRun._linked_wait(run,path,name,**kwargs)
                    return value,MODULE.canonical_json(value)
                run._linked_wait=wait
                def publish_delayed(_):
                    path,value=waiting.pop(0)
                    path.write_bytes(MODULE.canonical_json(value))
                with mock.patch.object(MODULE,'validate_linked_android_instrumentation') as instrumentation, \
                     mock.patch.object(MODULE.time,'sleep',side_effect=publish_delayed):
                    if missing_loopback:
                        with self.assertRaisesRegex(MODULE.ContractError,'no actual fixture proof'):
                            run._run_linked(b'pairing',b'pairing ready',b'account pixels')
                        self.assertEqual(run.report['status'],'incomplete')
                    else:
                        run._run_linked(b'pairing',b'pairing ready',b'account pixels')
                        self.assertEqual(run.report['status'],'passed')
                        self.assertEqual(run.report['txid'],self.fresh_child)
                        self.assertEqual(run.report['signedPhases'],['original-send','recovery-resumed'])
                    run.runner.finish.assert_called_once();instrumentation.assert_called_once()
                self.assertEqual([c.args[0]['phase'] for c in run._exchange_linked_phase.call_args_list],
                                 ['original-send','recovery-resumed'])
                self.assertFalse((out/'recovery-prepared/response.cbor').exists())

    def test_exports_cannot_reorder_members_change_native_context_or_renew_prepared(self):
        facts = self.facts(self.recovery(), self.replacement, original=self.original)
        for current, request in ((self.original, self.request), (facts, self.replacement)):
            value = self.export(current)
            for key, replacement in (("ownerRequestId", "foreign"), ("accountUuid", "foreign"),
                                     ("nativeNetwork", "main"), ("source", "fake"),
                                     ("messageIds", ["foreign"]), ("transactionIds", [self.parent]),
                                     ("expectedSignatureCounts", [True]*len(current["members"])),
                                     ("roundIndex", False), ("requestArtifactPath", "relative"),
                                     ("extra", True)):
                with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                    self.validate_export({**value, key: replacement}, current, request)
        value = self.export(facts)
        for key, replacement in (("proposalId", None), ("proposalId", 0),
                                 ("expiryHeight", 124), ("phase", "recovery-resumed")):
            with self.subTest(key=key), self.assertRaises(MODULE.ContractError):
                self.validate_export({**value, key: replacement}, facts, self.replacement)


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

    # PNG mtime intervals minus the old post-capture waits, rounded to 1 us.
    # These proxy command/read overhead, not exact native acquisition times;
    # coverage tests therefore sample at capture start, midpoint and end.
    measured_capture_costs = (
        .432546, .401692, .408124, .411002, .405773, .391463, .404893,
        .423930, .454503, .426071, .448247, .441909, .432546, .413300,
        .494983, .439188, .437813, .460991, .438528, .460124, .438996,
        .396755, .421347, .422654, .517225, .392577, .433735, .426584,
        .442695, .424947, .440063, .416598, .440567, .454103, .430512,
        .443196, .436317, .429026,
    )

    def _capture_timed_cycle(
        self, phase, *, count=9, costs=(.42,), sample_fraction=1.0,
        missing=False, changed=False, foreign=False, timeout=20.0, evidence=None,
    ):
        expected = [frame(index, count, chr(97 + (index - 1) % 26) * 8)
                    for index in range(1, count + 1)]
        clock = [0.0]
        displayed = {}

        def capture(path):
            duration = costs[len(displayed) % len(costs)]
            sampled = clock[0] + duration * sample_fraction
            ordinal = math.floor((sampled + phase) / 0.2 + 1e-9) % count + 1
            clock[0] += duration
            if missing and ordinal == 4:
                ordinal = 3
            displayed[path] = (
                "ur:crypto-psbt/abcdefgh" if foreign else
                frame(ordinal, count, "z" * 8) if changed else expected[ordinal - 1]
            )

        def sleep(seconds):
            self.assertGreaterEqual(seconds, 0)
            clock[0] += seconds

        with tempfile.TemporaryDirectory() as directory:
            verifier = MODULE.PixelVerifier(None, Path("unused-decoder"), Path(directory), self.pins)
            verifier.decode = lambda path, stem: (displayed[path], {}, b"simulated decoder receipt")
            with mock.patch.object(MODULE.time, "monotonic", lambda: clock[0]), \
                    mock.patch.object(MODULE.time, "sleep", sleep), \
                    mock.patch.object(MODULE, "stable_read", return_value=b"simulated screenshot"):
                try:
                    actual, raw = verifier.capture_cycle("request", capture, expected, timeout=timeout)
                finally:
                    if evidence is not None:
                        failure = Path(directory) / "request-pixel-cycle-failure.json"
                        evidence.update(clock=clock[0], captures=len(displayed))
                        if failure.exists():
                            evidence.update(json.loads(failure.read_bytes()))
            receipt = json.loads(raw)
            self.assertEqual(actual, expected)
            self.assertEqual(receipt["frameCount"], count)
            self.assertLessEqual(len(displayed), min(512, count * 3 + 16))
            self.assertLessEqual(clock[0], timeout)
            schedule = receipt["captureSchedule"]
            self.assertEqual(schedule["deadlineMonotonic"], timeout)
            self.assertEqual(schedule["displayFrameSeconds"], .2)
            self.assertEqual(math.gcd(schedule["strideTicks"], count * 4), 1)
            for attempt in receipt["attempts"]:
                self.assertTrue(attempt["withinCaptureWindow"])
                self.assertLessEqual(attempt["captureStartMonotonic"], attempt["captureEndMonotonic"])
                self.assertLessEqual(attempt["captureEndMonotonic"], attempt["captureReadEndMonotonic"])
                self.assertLessEqual(attempt["captureReadEndMonotonic"], timeout)
            return receipt

    def test_pixel_capture_covers_nine_and_seventeen_parts_with_measured_and_varied_costs(self):
        for count in (9, 17):
            for costs in ((.42,), self.measured_capture_costs,
                          (.39, .42, .47, .50), (.38, .45, .54, .41, .49, .43)):
                for sample_fraction in (0.0, .5, 1.0):
                    for phase_ms in range(0, count * 200, 25):
                        with self.subTest(count=count, costs=costs[:3],
                                          sample=sample_fraction, phase_ms=phase_ms):
                            self._capture_timed_cycle(
                                phase_ms / 1000, count=count, costs=costs,
                                sample_fraction=sample_fraction,
                            )

    def test_old_post_capture_schedules_miss_parts_under_measured_costs(self):
        for count, phase, costs, golden in (
            (9, 0.0, (.42,), False),
            (17, .1, self.measured_capture_costs, True),
        ):
            now, attempts, seen = 0.0, 0, set()
            while now < 20 and attempts < min(512, count * 3 + 16):
                now += costs[attempts % len(costs)]
                seen.add(math.floor((now + phase) / .2 + 1e-9) % count + 1)
                attempts += 1
                now += ((attempts * .6180339887498949) % 1.0) * .2 if golden else .03
            self.assertLess(len(seen), count)
            self._capture_timed_cycle(phase, count=count, costs=costs)

    def test_pixel_capture_still_rejects_a_missing_displayed_part(self):
        with self.assertRaisesRegex(MODULE.ContractError, "complete displayed request"):
            self._capture_timed_cycle(0.0, missing=True)

    def test_pixel_capture_still_rejects_a_changed_displayed_part(self):
        with self.assertRaisesRegex(MODULE.ContractError, "differs from the exported ordinal"):
            self._capture_timed_cycle(0.0, changed=True)

    def test_pixel_capture_still_rejects_a_foreign_displayed_frame(self):
        with self.assertRaises(MODULE.ContractError):
            self._capture_timed_cycle(0.0, foreign=True)

    def test_pixel_capture_preserves_attempt_cap_and_records_absolute_start_lateness(self):
        capped = self._capture_timed_cycle(0.0, count=1, costs=(.01,))
        self.assertEqual(len(capped["attempts"]), 19)
        late = self._capture_timed_cycle(0.0, count=2, costs=(.7,), timeout=3)
        self.assertTrue(any(a["startLatenessSeconds"] > 0 for a in late["attempts"]))
        for index, attempt in enumerate(late["attempts"]):
            self.assertAlmostEqual(attempt["scheduledStartMonotonic"], index * .55)

    def test_pixel_capture_refuses_deadline_overrun_even_if_late_pixels_complete_the_cycle(self):
        evidence = {}
        with self.assertRaisesRegex(MODULE.ContractError, "complete displayed request"):
            self._capture_timed_cycle(0.0, count=2, costs=(.42, 1.0), timeout=1.0, evidence=evidence)
        self.assertTrue(evidence["captureDeadlineExceeded"])
        self.assertEqual(evidence["captures"], 2)
        self.assertFalse(evidence["attempts"][-1]["withinCaptureWindow"])
        self.assertEqual({a["ordinal"] for a in evidence["attempts"]}, {1, 2})
        self.assertEqual(evidence["captureSchedule"]["deadlineMonotonic"], 1.0)

    def test_pixel_capture_cannot_claim_unobserved_large_cycles_within_existing_budget(self):
        evidence = {}
        budget = MODULE.request_pixel_budget(128)
        with self.assertRaisesRegex(MODULE.ContractError, "complete displayed request"):
            self._capture_timed_cycle(0.0, count=128, costs=(.42,), timeout=budget, evidence=evidence)
        self.assertLess(evidence["captures"], 128)
        self.assertLessEqual(evidence["clock"], budget)
        self.assertFalse(evidence["captureDeadlineExceeded"])
        self.assertEqual(evidence["captureSchedule"]["deadlineMonotonic"], budget)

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
            "pixelDecode": "ZXing QR detector from displayed response screenshot crop",
            "matchesNativeMatrixFragments": True,
            "captureAttempts": records,
            "frames": records,
        }
        value = {
            **self.pins.vault_header("vault.canonical-paired-android-response-ready.v1", include_run=True),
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

    def test_response_pixel_descriptor_matches_the_current_native_capture_helper(self):
        native = (SCRIPT.parent.parent / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt").read_text()
        helper = native[native.index("private fun captureSigningRoundResponseFrames("):
                        native.index("private fun decodeSigningRoundMatrices(")]
        descriptors = re.findall(r'\.put\("pixelDecode", "([^"]+)"\)', helper)
        self.assertEqual(descriptors, ["ZXing QR detector from displayed response screenshot crop"])
        frames = [frame(1, 2), frame(2, 2)]
        records = [self.pixel_record(index, 2, value) for index, value in enumerate(frames, 1)]
        # As in the actual response receipt, unsuccessful screenshot attempts
        # remain diagnostic records; only the two exact selected crops count.
        mismatch = {**records[0], "decoded": None, "decodeError": "NotFoundException",
                    "observedSha256": None, "matchesExpected": False}
        evidence = {"frameCount": 2, "framePolicy": "1..12", "pixelDecode": descriptors[0],
                    "matchesNativeMatrixFragments": True,
                    "captureAttempts": [mismatch, *records], "frames": records}
        self.assertEqual(MODULE.validate_android_pixel_evidence(evidence, frames), records)
        for invalid in ("ZXing PURE_BARCODE from displayed response screenshot crop",
                        "ZXing QR detector from screenshot crop", "native-matrix", None, True):
            with self.subTest(descriptor=invalid), self.assertRaises(MODULE.ContractError):
                MODULE.validate_android_pixel_evidence({**evidence, "pixelDecode": invalid}, frames)
        del evidence["pixelDecode"]
        with self.assertRaisesRegex(MODULE.ContractError, "shape changed"):
            MODULE.validate_android_pixel_evidence(evidence, frames)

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
        self.assertIn("test ! -L files/vault-canonical-paired/", unquoted)
        self.assertIn("request.cbor.pending", unquoted)
        self.assertEqual(kwargs["input_bytes"], b"bytes")

    def test_android_private_read_uses_shell_v2_and_preserves_bytes(self):
        runner = SimpleNamespace()
        exchange = MODULE.AndroidExchange(
            runner, Path("/sdk/adb"), "emulator-5600", self.pins.namespace,
        )
        remote = "/data/user/0/com.keplr.vizor.vault.e2e/files/name with $ shell"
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
            b"run-as: package not debuggable: com.keplr.vizor.vault.e2e\n",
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
            "pixelDecode": "ZXing QR detector from displayed response screenshot crop",
            "matchesNativeMatrixFragments": True,
            "captureAttempts": records,
            "frames": records,
        }
        response = b"canonical response"
        evidence = {
            "schema": "vault.android-canonical-paired-evidence.v1",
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

    def test_instrumentation_profile_dispatch_does_not_relax_the_ordinary_source(self):
        raw, native, response, request_frames, response_frames = self.instrumentation_output()
        for profile in ("voting-single", "voting-multi"):
            voting = raw.replace(b"companion-native-signing-round", b"companion-native-voting-signing-round")
            MODULE.validate_android_instrumentation(voting, self.pins, native, "77" * 32,
                len(self.request), request_frames, response_frames, MODULE.sha256_bytes(response), profile=profile)
            with self.assertRaises(MODULE.ContractError):
                MODULE.validate_android_instrumentation(raw, self.pins, native, "77" * 32,
                    len(self.request), request_frames, response_frames, MODULE.sha256_bytes(response), profile=profile)
        for profile in ("voting", None, ""):
            with self.assertRaises(MODULE.ContractError):
                MODULE.validate_android_instrumentation(voting, self.pins, native, "77" * 32,
                    len(self.request), request_frames, response_frames, MODULE.sha256_bytes(response), profile=profile)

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
            run.profile = "ordinary"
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


class LinkedAndroidCompletionTest(unittest.TestCase):
    """Final-process contract controls; no child program or application runs."""

    def completion_run(self, case="linked-tex"):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        output, android = root / "host", root / "android"
        output.mkdir(); android.mkdir()
        base = CanonicalContractTest(); base.setUp()
        raw, native, response, request_frames, response_frames = base.instrumentation_output()
        pins = replace(base.pins, network="testnet")
        evidence = json.loads(raw.splitlines()[0].split(b"=", 1)[1])
        evidence.update(network=pins.network, pairingSha256=MODULE.sha256_bytes(b"pairing"))
        exchanges, phases = [], []
        for index, phase in enumerate(MODULE.linked_signed_phases(case)):
            complete = {
                **pins.vault_header("vault.canonical-paired-android-linked-phase-complete.v1", include_run=True),
                "case": case, "phase": phase, "phaseIndex": index,
                "ownerRequestId": native["owner"], "roundIndex": 0,
                "requestSha256": native["requestSha"], "nativeExportReceiptSha256": native["receiptSha"],
                "responseSha256": MODULE.sha256_bytes(response), "returnedHome": True,
                "retainedOwnerPhase": "IDLE", "retainedResponsePresent": True,
            }
            exchanges.append({"phase": phase, "native": native, "request": base.request,
                              "requestFrames": request_frames, "responseFrames": response_frames,
                              "responseSha": MODULE.sha256_bytes(response),
                              "completeRaw": MODULE.canonical_json(complete)})
            phases.append({"phase": phase, "evidence": copy.deepcopy(evidence)})
        complete = {
            **pins.vault_header("vault.canonical-paired-android-linked-complete.v1", include_run=True),
            "case": case, "signedPhases": [row["phase"] for row in exchanges],
            "phaseCompleteReceiptSha256": [MODULE.sha256_bytes(row["completeRaw"]) for row in exchanges],
        }
        complete_raw = MODULE.canonical_json(complete)
        complete_path = android / "complete.json"
        complete_path.write_bytes(complete_raw)
        aggregate = {
            **pins.vault_header("vault.android-canonical-linked-tex-evidence.v1", include_run=True),
            "case": case, "signedPhases": complete["signedPhases"], "phases": phases,
            "globalCompleteSha256": MODULE.sha256_bytes(complete_raw),
        }
        aggregate_line = b"INSTRUMENTATION_RESULT: canonicalPairedLinkedEvidence=" + MODULE.canonical_json(aggregate)
        stdout_path = output / "vault-instrumentation.stdout.log"
        stdout_path.write_bytes(aggregate_line + b"INSTRUMENTATION_CODE: -1\n")
        stdout = stdout_path.open("ab")
        stderr = (output / "vault-instrumentation.stderr.log").open("wb")
        self.addCleanup(stdout.close); self.addCleanup(stderr.close)
        process = SimpleNamespace(poll=mock.Mock(return_value=0), wait=mock.Mock(return_value=0))
        run = MODULE.CanonicalRun.__new__(MODULE.CanonicalRun)
        run.profile, run.pins, run.output, run.started_ns = case, pins, output, 0
        run.runner = MODULE.ProcessRunner(output)
        run.runner.children.append(("vault-instrumentation", process, stdout, stderr))
        run.android = SimpleNamespace(json=lambda name, **_: MODULE.stable_json(android/name)
                                      if (android/name).exists() else None)
        return run, exchanges, process, complete_path, stdout_path, aggregate_line

    def test_terminal_requires_global_successful_exit_and_unique_bound_aggregate(self):
        for case in MODULE.LINKED_TEX_CASES:
            with self.subTest(case=case):
                run, exchanges, process, complete, _, _ = self.completion_run(case)
                expected = complete.read_bytes()
                self.assertEqual(run._complete_linked_android(b"pairing", exchanges), expected)
                process.wait.assert_called_once_with(timeout=30)
                self.assertEqual((run.output/"vault-global-complete.json").read_bytes(), expected)

    def test_missing_global_after_process_exit_is_still_premature(self):
        run, exchanges, process, complete, _, _ = self.completion_run()
        complete.unlink()
        with self.assertRaisesRegex(MODULE.ContractError, "exited before publishing"):
            run._complete_linked_android(b"pairing", exchanges)
        process.wait.assert_not_called()
        self.assertFalse((run.output/"vault-global-complete.json").exists())

    def test_nonzero_process_exit_cannot_be_made_successful_by_valid_receipts(self):
        run, exchanges, process, _, _, _ = self.completion_run()
        process.poll.return_value = process.wait.return_value = 1
        with self.assertRaisesRegex(MODULE.ContractError, "exited with status 1"):
            run._complete_linked_android(b"pairing", exchanges)
        self.assertFalse((run.output/"vault-global-complete.json").exists())

    def test_foreign_mismatched_or_incomplete_global_cannot_establish_terminal(self):
        for key, value in (("runId", "e"*64), ("phaseCompleteReceiptSha256", ["e"*64]*2),
                           ("signedPhases", ["original-send"]),
                           ("signedPhases", ["recovery-resumed", "original-send"])):
            with self.subTest(key=key, value=value):
                run, exchanges, process, path, _, _ = self.completion_run("linked-tex-recovery")
                complete = json.loads(path.read_bytes()); complete[key] = value
                path.write_bytes(MODULE.canonical_json(complete))
                with self.assertRaises(MODULE.ContractError):
                    run._complete_linked_android(b"pairing", exchanges)
                process.wait.assert_not_called()
                self.assertFalse((run.output/"vault-global-complete.json").exists())

    def test_missing_malformed_duplicate_foreign_aggregate_or_bad_trailer_is_rejected(self):
        for failure in ("missing", "malformed", "duplicate", "foreign", "bad-trailer", "duplicate-trailer"):
            with self.subTest(failure=failure):
                run, exchanges, _, _, path, line = self.completion_run()
                trailer = b"INSTRUMENTATION_CODE: -1\n"
                if failure == "missing": raw = trailer
                elif failure == "malformed": raw = b"INSTRUMENTATION_RESULT: canonicalPairedLinkedEvidence={bad\n"+trailer
                elif failure == "duplicate": raw = line+line+trailer
                elif failure == "foreign": raw = line.replace(run.pins.run_id.encode(), b"e"*64)+trailer
                elif failure == "bad-trailer": raw = line+b"INSTRUMENTATION_CODE: 0\n"
                else: raw = line+trailer+trailer
                path.write_bytes(raw)
                with self.assertRaises(MODULE.ContractError):
                    run._complete_linked_android(b"pairing", exchanges)
                self.assertFalse((run.output/"vault-global-complete.json").exists())

    def test_original_recovery_phase_is_not_terminal(self):
        run, exchanges, process, _, _, _ = self.completion_run("linked-tex-recovery")
        with self.assertRaises(MODULE.ContractError):
            run._complete_linked_android(b"pairing", exchanges[:1])
        process.wait.assert_not_called()
        self.assertFalse((run.output/"vault-global-complete.json").exists())

    def test_early_linked_wait_still_requires_android_alive(self):
        run, _, _, _, _, _ = self.completion_run()
        with self.assertRaisesRegex(MODULE.ContractError, "exited before publishing"):
            run._linked_wait(run.output, "original-pending.json")

    def test_delayed_companion_fixture_and_caller_records_can_follow_verified_terminal(self):
        for name in ("send-complete.json", "loopback-complete.json", "fixture-exit.json"):
            with self.subTest(name=name):
                run, exchanges, _, _, _, _ = self.completion_run()
                run._complete_linked_android(b"pairing", exchanges)
                path = run.output/name
                with mock.patch.object(MODULE.time, "sleep", side_effect=lambda _: path.write_bytes(b'{"actual":"later"}')):
                    value, raw = run._linked_wait(run.output, name, android_terminal_verified=True)
                self.assertEqual(value, {"actual": "later"})
                self.assertEqual(raw, b'{"actual":"later"}')

    def test_missing_downstream_record_still_times_out_after_verified_terminal(self):
        for name in ("send-complete.json", "loopback-complete.json", "fixture-exit.json"):
            with self.subTest(name=name):
                run, exchanges, _, _, _, _ = self.completion_run()
                run._complete_linked_android(b"pairing", exchanges)
                with mock.patch.object(MODULE.time, "monotonic", side_effect=[0.0, 0.0, 301.0]), \
                     mock.patch.object(MODULE.time, "sleep"):
                    with self.assertRaisesRegex(MODULE.ContractError, "timed out waiting"):
                        run._linked_wait(run.output, name, android_terminal_verified=True)


if __name__ == "__main__":
    unittest.main()
