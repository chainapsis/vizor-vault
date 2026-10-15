#!/usr/bin/env python3
"""Verify the committed full private companion and paired canonical PoC source.

The source lane verifies account admission, unsupported-operation gates and native
ordinary proposal ownership, QR/deadline/cancellation, original-PCZT signatures,
proofs, extraction, atomic checkpoint, owned submission, observation-only restart
recovery and transactional result acknowledgement. Multiple-recipient and
independent-batch checks are adjacent native regressions; this lane does not
claim expanded application or hardware acceptance.
The typed ordinary bridge is included. Application lifecycle/UI evidence, app
E2E and physical acceptance remain separate from this bounded native lane.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import runpy
import re
import shlex
import shutil
import subprocess
import sys
import time
from types import MappingProxyType

from cargo_native_cache import (
    COMPANION_SOURCE, POC_SOURCE, CacheLease, collect_identity,
    filesystem_source_inventory, git_source_inventory, local_workspace_packages,
    helper_sha256, marker_value, pin_cache_environment, require_identity_unchanged,
)


ROOT = Path(__file__).resolve().parents[1]
SOURCE = runpy.run_path(str(ROOT / "scripts/private-companion-source.py"))
SNAPSHOT = runpy.run_path(str(ROOT / "scripts/verify-companion-validation-snapshot.py"))
GIT = SOURCE["run_git"]
SOURCE["GIT_ENV"]["GIT_OPTIONAL_LOCKS"] = "0"
VECTOR_PATH = "fixtures/companion-account/vectors.json"
VIZOR_VECTOR_PATH = "rust/src/wallet/offline/fixtures/account-vectors.json"
SCOPE = "native-ordinary-durable-submission-and-original-pczt-verification"
POC_CHECKS = [
    ["cargo", "test", "--locked", "--offline", "-p", "seal-protocol"],
    ["cargo", "test", "--locked", "--offline", "-p", "seal-test-host"],
    ["cargo", "test", "--locked", "--offline", "-p", "seal-core"],
]
VIZOR_REGRESSION_COUNTS = {
    "wallet::keystone::": 26,
    "wallet::keys::": 46,
    "api::voting::": 54,
    "api::voting_session::": 8,
    "wallet::sync::send::gift_card_input::": 22,
    "wallet::sync::tests::": 13,
    "wallet::sync::proposal_locks::tests::": 15,
    "wallet::sync::pczt::tests::": 29,
    "wallet::sync::send::tests::": 107,
    "wallet::ledger::operations::mined_recovery_tests::": 13,
}
OWNER_SELECTOR = "wallet::sync::offline_signing::tests::"
API_SELECTOR = "api::offline_signing::tests::"
REQUIRED_API_TESTS = {
    "bridge_errors_are_fixed_and_do_not_forward_native_diagnostics",
    "only_final_results_can_be_acknowledged_by_the_app",
    "malformed_operation_ids_fail_before_native_lookup",
}
REQUIRED_OWNER_TESTS = {
    "real_sqlite_proposal_claim_qr_signature_and_proof_keep_exact_owner",
    "generic_consumers_and_mismatched_claims_cannot_take_offline_provenance",
    "claim_and_generic_discard_have_one_atomic_unlock_winner",
    "preparing_cancel_drains_before_unlock_and_old_token_cannot_close_replacement",
    "profile_close_is_idempotent_and_cannot_close_a_foreign_owner",
    "response_replay_is_busy_and_cancelled_verification_cannot_publish",
    "invalid_response_and_wrong_message_kind_are_terminal_for_only_the_exact_owner",
    "original_deadline_and_clock_rollback_reject_before_first_response_frame",
    "cleanup_row_failure_blocks_replacement_and_explicit_worker_failure_reports_it",
    "proposal_origin_rejects_same_account_database_replacement_and_retains_cleanup_tombstone",
    "database_replacement_never_recreates_or_unlocks_a_foreign_file",
    "request_frame_cycle_stays_bounded_without_encoder_exhaustion",
    "prepare_cancel_wakes_owned_network_wait_and_drains_before_replacement",
    "aborted_prepare_future_retires_its_exact_network_and_input_owner",
    "dropped_receive_future_keeps_blocking_worker_owned_until_actual_drain",
    "changed_account_binding_prevents_late_proof_publication",
    "shutdown_cleans_session_owner_and_preserves_durable_reservations",
    "checkpoint_recovery_child",
    "checkpoint_and_process_restart_preserve_exact_durable_owner_and_family",
    "checkpoint_sql_failures_roll_back_both_rows_and_retry_original_verified_material",
    "checkpoint_final_expiry_clock_rollback_and_revocation_cannot_commit",
    "checkpoint_open_rejects_replacement_and_missing_database_before_writes",
    "checkpoint_commit_serializes_close_without_releasing_durable_inputs",
    "checkpoint_recovery_is_read_only_and_rejects_account_binding_drift",
    "independent_batch_checkpoint_and_recovery_preserve_complete_profile",
    "checkpoint_rejects_unverified_and_stale_tokens_without_consuming_current_owner",
    "checkpoint_shutdown_at_final_admission_rolls_back_and_retires_session_inputs",
    "submission::native_submit_stores_clean_result_until_idempotent_ack_and_replays_without_rpc",
    "submission::independent_batch_submission_recovers_canonical_results_and_acknowledges_all_owners",
    "submission::dropped_listener_and_duplicate_submit_share_one_owned_network_attempt",
    "submission::unknown_and_storage_failed_submission_remain_unacknowledgeable_until_mined",
    "submission::retryable_route_failure_and_definite_rejection_preserve_distinct_native_results",
    "submission::foreign_and_missing_database_cutpoints_never_write_or_send_from_replacement",
    "submission::outcome_write_fault_and_worker_panic_preserve_intent_for_observation_only_recovery",
    "submission::ack_insert_unlock_and_commit_failures_roll_back_exact_final_owner",
    "submission::accepted_submission_finishes_through_shutdown_while_new_admission_is_closed",
    "submission::admission_and_cached_final_corruption_never_install_worker_or_dispatch",
    "submission::ack_reservation_mismatches_and_silent_delete_roll_back_both_owners",
    "submission::pre_intent_faults_remain_retryable_and_final_reply_fault_replays_without_rpc",
    "submission::copied_database_and_path_aliases_keep_independent_exact_native_leases",
    "submission::prior_outbox_schema_survives_native_submission_without_rebuild",
    "submission::submission_restart_child",
    "submission::interrupted_submission_restart_observes_only_and_cached_final_replays",
    "submission::expiry_requires_fully_scanned_evidence_and_allows_exact_recovered_ack",
    "submission::mined_payload_and_historical_recovery_errors_never_dispatch_expire_or_ack",
    "submission::admission_without_runtime_never_mutates_or_leaks_a_lease",
    "submission::database_replacement_before_ack_never_opens_or_changes_foreign_storage",
}
OUTBOX_SELECTOR = "wallet::ledger::operations::tests::"
REQUIRED_OUTBOX_TESTS = {
    "signed_checkpoint_atomically_owns_reservation_and_rejects_cancelled_pczt",
    "checkpoint_roundtrip_lists_metadata_without_pczt_bytes",
    "pczt_batch_encoding_preserves_round_boundaries_and_rejects_corruption",
    "checkpoint_rejects_mismatched_pczt_expiry",
    "checkpoint_is_idempotent_only_for_exactly_matching_data",
    "checkpoint_conflict_with_different_data_is_terminal",
    "operation_kind_enforces_external_reference_contract",
    "checkpoint_rejects_a_signature_pczt_that_cannot_be_extracted",
    "broadcast_guard_serializes_only_the_same_operation",
    "old_outbox_migrates_without_losing_pending_payloads",
    "signer_family_constraints_reject_missing_malformed_or_mixed_offline_authority",
    "ledger_outcome_and_failure_helpers_cannot_release_offline_reservations",
    "gift_card_requires_reference_and_acknowledgement",
    "broadcast_outcomes_transition_and_ack_without_network",
    "retryable_failure_preserves_signed_operation",
    "a_final_authority_refusal_discards_the_signed_operation",
    "terminal_failure_discards_signed_operation",
    "ledger_recovery_child",
    "restart_recovers_after_wallet_commit_and_before_outbox_commit",
}

VIZOR_CHECKS = [["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--lib", selector] for selector in ("wallet::offline::", OWNER_SELECTOR, API_SELECTOR, OUTBOX_SELECTOR, *VIZOR_REGRESSION_COUNTS)]
for command in VIZOR_CHECKS:
    if "wallet::sync::send::tests::" in command:
        command.extend(["--", "--include-ignored"])
VIZOR_CHECKS += [["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "-p", package] for package in ("seal-core", "seal-protocol")]
REQUIRED_VIZOR_TESTS = {
    "signing::tests::compact_request_and_full_review_match_independent_frozen_signer",
    "signing::tests::frozen_signature_applies_to_original_proofs_and_preserves_transaction_identity",
    "signing::tests::response_cannot_choose_its_own_expected_review_or_request_binding",
    "signing::tests::forged_and_other_transaction_signatures_fail_on_original_sighash",
    "signing::tests::response_locations_must_equal_the_original_single_ironwood_action",
    "signing::tests::retained_original_and_request_cannot_be_replaced_after_review",
    "signing::tests::proposal_owner_stays_in_original_and_is_absent_from_export",
    "signing::tests::actual_ironwood_proposal_builder_matches_offline_ordinary_profile",
    "signing::tests::actual_builder_rejects_regtest_user_address_in_testnet_request",
    "signing::tests::unknown_online_metadata_never_leaves_in_signing_request",
    "signing::tests::public_prepare_uses_native_offline_source_and_verified_database_binding",
    "signing::tests::canonical_batch_validation_rejects_conflicting_inputs",
    "signing::tests::independent_batch_rejects_partial_foreign_and_reordered_response_sets",
    "signing::tests::independent_batch_request_matches_canonical_review_and_wire",
    "signing::tests::independent_batch_response_applies_every_item_to_its_retained_original",
    "signing::tests::multiple_recipient_request_matches_canonical_review_and_wire",
    "signing::tests::multiple_recipient_response_applies_only_to_retained_original",
    "signing::tests::ordinary_and_multiple_recipient_validators_are_not_interchangeable",
    'session::tests::exact_owner_cancellation_cannot_close_a_replacement',
    'session::tests::deadline_includes_wait_before_first_frame_and_allows_new_owner',
    'session::tests::malformed_input_and_clock_rollback_are_terminal_only_for_the_owner',
    'storage_tests::unsupported_signers_cannot_warm_voting_or_store_signatures_or_ballots',
    'storage_tests::offline_import_persists_distinct_identity_birthday_binding_and_receive_address',
    'storage_tests::metadata_insert_failure_rolls_back_library_account_and_receive_address',
    'storage_tests::invalid_metadata_preserves_offline_identity_without_verified_binding',
    'storage_tests::metadata_types_lengths_capabilities_and_authoritative_account_are_checked',
    'storage_tests::explicit_unknown_key_source_never_becomes_software_or_another_vendor',
    'storage_tests::metadata_delete_failure_rolls_back_account_and_address_cleanup',
    'storage_tests::unsupported_imports_and_invalid_birthday_never_create_a_database',
    'storage_tests::unsupported_signers_cannot_create_proposals_migrations_or_reach_network_signing_paths',
    "qr::tests::unique_fragment_bookkeeping_accepts_maximum_then_rejects_and_disposes",
    "qr::tests::same_metadata_primary_payload_conflict_closes_and_disposes_the_scan",
    "qr::tests::noncanonical_or_trailing_inner_cbor_and_bad_bytewords_fail_terminally",
    "qr::tests::fountain_metadata_and_padding_limits_reject_before_fountain_decoder_ingestion",
    "qr::tests::cumulative_byte_limit_counts_duplicates_separately_from_attempts",
    "tests::mixed_accounts_and_single_in_multipart_fail_terminally",
    "tests::timeout_includes_initial_wait_and_later_frames_and_rejects_clock_rollback",
    "tests::wrong_ur_types_raw_envelopes_and_noncanonical_wrappers_cannot_pair",
    "tests::fragment_header_indices_must_match_canonical_inner_indices",
    "tests::independent_account_vectors_match_the_original_bytes_and_commitments",
    "tests::fingerprint_is_untrusted_metadata_outside_the_account_commitment",
    "tests::cancellation_and_old_scan_failures_leave_a_replacement_independent",
    "tests::account_envelope_rejects_shape_version_kind_network_and_trailing_bytes",
    "tests::independent_fountain_frames_recover_without_any_primary_frame",
    "tests::independent_single_and_shuffled_primary_ur_vectors_reconstruct_exact_accounts",
    "tests::duplicate_attempts_are_bounded_and_error_closes_the_exact_scan",
    "tests::syntactic_account_compatibility_cannot_expand_the_local_pairing_profile",
    "tests::valid_mainnet_viewing_key_decodes_but_cannot_expand_pairing_policy",
    "tests::account_envelope_rejects_bounds_truncation_wrong_types_and_bad_commitments",
}

VIZOR_REGRESSION_REQUIRED = {
    "wallet::sync::send::gift_card_input::": {
        "tests::a_confirmed_card_never_bypasses_an_unavailable_source_signer",
    },
    "wallet::sync::send::tests::": {
        "offline_multiple_recipient_request_is_bounded_and_preserves_memos",
    },
}

POC_TEST_COUNTS = {
    "seal-protocol": 24,
    "seal-test-host": 34,
    "seal-core": 17,
}
REQUIRED_POC_TESTS = {
    "seal-protocol": {
        "batch_request_rejects_amount_and_binding_tampering",
        "batch_request_rejects_count_order_duplicates_and_aggregate_bytes",
        "canonical_batch_messages_round_trip_with_frozen_bindings",
        "response_requires_the_complete_ordered_exact_item_set",
    },
    "seal-test-host": {
        "qr_fixture::tests::companion_account_vectors_reproduce_both_public_accounts",
        "derived_nullifiers_reject_a_protocol_valid_conflicting_batch",
        "frozen_public_batch_replays_through_transport_core_and_host",
        "host_rejects_partial_reordered_and_foreign_response_sets",
        "independent_batch_uses_distinct_owned_notes_and_round_trips",
        "changed_recipient_metadata_is_rejected_before_review",
        "frozen_single_recipient_contract_does_not_enter_the_new_authority",
        "maximum_cap_vector_reviews_signs_and_finalizes_the_original_pczt",
        "middle_three_recipient_pczt_runs_through_the_full_pipeline",
        "minimum_two_recipient_pczt_runs_through_the_full_pipeline",
        "original_pczt_substitution_is_rejected",
        "public_maximum_cap_vector_replays_through_core_and_original_pczt_verification",
        "response_binding_and_signature_are_checked_against_original_pczt",
    },
    "seal-core": {
        "independent_batch::tests::rejects_foreign_account_conflicting_spend_and_foreign_seed_before_output",
        "independent_batch::tests::rejects_manifest_tampering_and_derived_item_substitution",
        "independent_batch::tests::validates_and_signs_the_complete_frozen_batch",
    },
}

ADVANCED_POC_CHECKS = [
    ["cargo", "test", "--locked", "--offline", "-p", "haze-protocol"],
    ["cargo", "test", "--locked", "--offline", "-p", "haze-test-host"],
    ["cargo", "test", "--locked", "--offline", "-p", "haze-core"],
]
ADVANCED_VIZOR_CHECKS = [
    ["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--lib", selector]
    for selector in ("wallet::offline::", OWNER_SELECTOR, API_SELECTOR, OUTBOX_SELECTOR, *VIZOR_REGRESSION_COUNTS)
]
for command in ADVANCED_VIZOR_CHECKS:
    if "wallet::sync::send::tests::" in command:
        command.extend(["--", "--include-ignored"])
ADVANCED_VIZOR_CHECKS += [
    ["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "-p", package]
    for package in ("haze-core", "haze-protocol")
]

ADVANCED_REQUIRED_VIZOR_TESTS = REQUIRED_VIZOR_TESTS | {
    "storage_tests::binding_preserves_actual_capabilities_and_mixed_snapshot_requires_its_bit",
    "mixed_pool_tests::public_original_rebuilds_the_canonical_request_and_review",
    "mixed_pool_tests::public_response_applies_to_the_retained_original_and_finalizes_both_pools",
    "mixed_pool_tests::common_prepared_request_reviews_and_completes_the_mixed_response",
    "mixed_pool_tests::public_prepare_requires_the_stored_mixed_capability_for_the_same_account",
    "mixed_pool_tests::ordinary_and_mixed_admission_stay_disjoint",
    "mixed_pool_tests::wrong_network_account_and_foreign_inputs_are_rejected",
    "mixed_pool_tests::missing_and_cross_pool_signatures_are_rejected",
    "mixed_pool_tests::changed_request_and_review_bindings_are_rejected",
}
ADVANCED_POC_TEST_COUNTS = {
    "haze-protocol": 31,
    "haze-test-host": 72,
    "haze-core": 17,
}
ADVANCED_REQUIRED_POC_TESTS = {
    "haze-protocol": REQUIRED_POC_TESTS["seal-protocol"] | {
        "account_extension_and_complete_pair_are_canonical_roundtrips",
        "linked_request_rejects_internal_value_double_count_and_wrong_output_link",
        "mixed_capability_roundtrips_without_changing_account_or_wire_version",
        "response_rejects_partial_or_foreign_binding",
        "unknown_account_capability_is_rejected_on_the_canonical_wire",
    },
    "haze-test-host": REQUIRED_POC_TESTS["seal-test-host"] | {
        "both_pools_are_verified_signed_and_extracted_without_changing_effects",
        "foreign_ironwood_input_is_rejected_even_when_orchard_input_is_owned",
        "foreign_orchard_input_is_rejected_even_when_ironwood_input_is_owned",
        "native_vault_completes_the_same_reviewed_mixed_operation",
        "ordinary_profile_rejects_linked_funding_pczt",
        "rejects_cross_network_envelope_around_testnet_transactions",
        "rejects_host_recipient_address_substitution",
        "signs_only_the_complete_revalidated_pair",
        "validates_genuine_two_step_linked_tex_pair",
    },
    "haze-core": REQUIRED_POC_TESTS["seal-core"],
}


@dataclass(frozen=True)
class VerificationProfile:
    name: str
    canonical_manifest: str
    scope: str
    snapshot_layout: str
    companion_repository: str
    companion_branch: str
    poc_checks: tuple[tuple[str, ...], ...]
    vizor_checks: tuple[tuple[str, ...], ...]
    exact_test_contracts: tuple[tuple[str, frozenset[str], str], ...]
    counted_test_contracts: tuple[tuple[str, int, frozenset[str], str], ...]
    package_test_contracts: tuple[tuple[str, int, frozenset[str], str | None], ...]
    vector_generator_package: str
    native_scope_limitation: str


def _exact_test_contracts(vizor_tests: set[str]) -> tuple[tuple[str, frozenset[str], str], ...]:
    return (
        ("wallet::offline::", frozenset(vizor_tests), "The actual Vizor account storage test set is incomplete"),
        (OWNER_SELECTOR, frozenset(REQUIRED_OWNER_TESTS), "The actual native ordinary owner test set is incomplete"),
        (API_SELECTOR, frozenset(REQUIRED_API_TESTS), "The typed ordinary bridge test set is incomplete"),
        (OUTBOX_SELECTOR, frozenset(REQUIRED_OUTBOX_TESTS), "The signed-operation family/checkpoint regression set is incomplete"),
    )


def _counted_test_contracts() -> tuple[tuple[str, int, frozenset[str], str], ...]:
    return tuple(
        (
            selector,
            count,
            frozenset(VIZOR_REGRESSION_REQUIRED.get(selector, set())),
            "The adjacent signer regression set is incomplete",
        )
        for selector, count in VIZOR_REGRESSION_COUNTS.items()
    )


def _package_test_contracts(
    counts: dict[str, int], required: dict[str, set[str]], core_package: str, core_doc_suffix: str,
) -> tuple[tuple[str, int, frozenset[str], str | None], ...]:
    return tuple(
        (package, count, frozenset(required[package]), core_doc_suffix if package == core_package else None)
        for package, count in counts.items()
    )


BASELINE_PROFILE = VerificationProfile(
    name="baseline",
    canonical_manifest="integration/vizor/pairing.toml",
    scope=SCOPE,
    snapshot_layout="baseline",
    companion_repository=SOURCE["REPOSITORY"],
    companion_branch=SOURCE["BRANCH"],
    poc_checks=tuple(tuple(command) for command in POC_CHECKS),
    vizor_checks=tuple(tuple(command) for command in VIZOR_CHECKS),
    exact_test_contracts=_exact_test_contracts(REQUIRED_VIZOR_TESTS),
    counted_test_contracts=_counted_test_contracts(),
    package_test_contracts=_package_test_contracts(
        POC_TEST_COUNTS,
        REQUIRED_POC_TESTS,
        "seal-core",
        "/src/lib.rs - AuthorizedRequest (line 224) - compile fail",
    ),
    vector_generator_package="seal-test-host",
    native_scope_limitation="Native proposal owner, atomic checkpoint, owned submission/reconciliation/ACK and synthetic SQLite/QR/proof/restart checks; no application lifecycle wiring or complete transaction app E2E",
)
ADVANCED_PROFILE = VerificationProfile(
    name="advanced",
    canonical_manifest="integration/vizor/advanced-pairing.toml",
    scope="native-advanced-paired-source-and-original-pczt-verification",
    snapshot_layout="advanced",
    companion_repository=SOURCE["REPOSITORY"],
    companion_branch="rowan/haze-advanced-signing",
    poc_checks=tuple(tuple(command) for command in ADVANCED_POC_CHECKS),
    vizor_checks=tuple(tuple(command) for command in ADVANCED_VIZOR_CHECKS),
    exact_test_contracts=_exact_test_contracts(ADVANCED_REQUIRED_VIZOR_TESTS),
    counted_test_contracts=_counted_test_contracts(),
    package_test_contracts=_package_test_contracts(
        ADVANCED_POC_TEST_COUNTS,
        ADVANCED_REQUIRED_POC_TESTS,
        "haze-core",
        "/src/lib.rs - AuthorizedRequest (line 225) - compile fail",
    ),
    vector_generator_package="haze-test-host",
    native_scope_limitation="Advanced native proposal validation and original-PCZT verification; no application lifecycle wiring or complete transaction app E2E",
)
PROFILES = MappingProxyType({profile.name: profile for profile in (BASELINE_PROFILE, ADVANCED_PROFILE)})


class VerificationError(RuntimeError):
    """A bundle or verification result failed its acceptance checks."""


def verification_profile(name: str) -> VerificationProfile:
    try:
        return PROFILES[name]
    except (KeyError, TypeError) as error:
        raise VerificationError("The verification profile is not supported") from error


def require_bundle_manifest(path: Path, profile: VerificationProfile = BASELINE_PROFILE) -> None:
    expected = ROOT / profile.canonical_manifest
    if path != expected:
        raise VerificationError(
            f"Verify the canonical full-source {profile.canonical_manifest} binding for the {profile.name} profile"
        )


def execution_environment(target: Path) -> dict:
    environment = SOURCE["clean_git_environment"]()
    for key in list(environment):
        if (key.startswith("CARGO_") and key != "CARGO_HOME") or key in {
            "RUSTFLAGS", "RUSTC", "RUSTDOC", "RUSTC_BOOTSTRAP", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
        }:
            environment.pop(key, None)
    environment.update({"CARGO_NET_OFFLINE": "true", "RUSTUP_TOOLCHAIN": "1.95.0"})
    return pin_cache_environment(environment, target)


def toolchain_provenance(checkouts: list[Path], target: Path) -> dict:
    cargo_home = Path(os.environ.get("CARGO_HOME", str(Path.home() / ".cargo"))).absolute()
    candidates = {cargo_home / "config", cargo_home / "config.toml"}
    for checkout in checkouts:
        for parent in [checkout, checkout / "rust", *checkout.parents]:
            candidates.update([parent / ".cargo/config", parent / ".cargo/config.toml"])
    if any(path.exists() or path.is_symlink() for path in candidates):
        raise VerificationError("Unexpected Cargo configuration would override the pinned verification environment")
    environment = execution_environment(target)
    rustup = shutil.which("rustup")
    if rustup is None:
        raise VerificationError("Pinned Rust toolchain resolver is unavailable")
    receipt = {"toolchain": "1.95.0", "cargo_home": str(cargo_home), "cargo_configuration": "none", "tools": {}}
    for name, flags in [("cargo", ["--version"]), ("rustc", ["--version", "--verbose"])]:
        selected = subprocess.run([rustup, "which", "--toolchain", "1.95.0", name], env=environment, capture_output=True, text=True, check=True)
        executable = Path(selected.stdout.strip()).resolve(strict=True)
        version = subprocess.run([str(executable), *flags], env=environment, capture_output=True, text=True, check=True)
        receipt["tools"][name] = {"path": str(executable), "sha256": SOURCE["sha256"](executable), "version": version.stdout.strip()}
    return receipt


def verify_test_output(
    arguments: list[str], output: str, profile: VerificationProfile = BASELINE_PROFILE,
) -> dict:
    if arguments[1] != "test":
        return {}
    all_passed = re.findall(r"(?m)^test (.+) \.\.\. ok$", output)
    documents = [name for name in all_passed if name.endswith(" - compile fail")]
    passed = [name for name in all_passed if name not in documents]
    if re.search(r"(?m)^test .+ \.\.\. (?:ignored|FAILED)", output):
        raise VerificationError("A required test failed or was skipped")
    matched = False
    expected_document = None
    for selector, names, error_message in profile.exact_test_contracts:
        if selector not in arguments:
            continue
        expected = {selector + name for name in names}
        if set(passed) != expected or len(passed) != len(expected):
            raise VerificationError(error_message)
        matched = True
        break
    if not matched:
        for selector, count, required_names, error_message in profile.counted_test_contracts:
            if selector not in arguments:
                continue
            if len(passed) != count or any(not name.startswith(selector) for name in passed):
                raise VerificationError(error_message)
            required = {selector + name for name in required_names}
            if not required.issubset(passed):
                raise VerificationError("A named adjacent signer regression is missing")
            matched = True
            break
    if not matched:
        for package, count, required_names, document_suffix in profile.package_test_contracts:
            if package not in arguments:
                continue
            if len(passed) != count or not required_names.issubset(passed):
                raise VerificationError(f"The actual pinned {package} test set is incomplete")
            expected_document = document_suffix
            matched = True
            break
    if not matched:
        raise VerificationError("Unexpected test-output scope")
    if expected_document is None:
        if documents:
            raise VerificationError("An unexpected documentation test entered the bounded scope")
    elif len(documents) != 1 or not documents[0].endswith(expected_document):
        raise VerificationError("The actual pinned validation core one-use type check is incomplete")
    return {"passed": len(passed), "failed": 0, "ignored": 0, "names": sorted(passed),
            "doc_passed": len(documents), "doc_names": documents}


def publish_report(output: Path, receipt: dict) -> None:
    pending = output / "report.pending.json"
    with pending.open("x", encoding="utf-8") as handle:
        json.dump(receipt, handle, indent=2)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
    pending.replace(output / "report.json")


def source_snapshot(path: Path) -> dict:
    """Bind this checkout and protected refs while other worktrees can commit."""
    untracked = GIT(["ls-files", "--others", "--exclude-standard", "-z"], cwd=path).stdout
    head_ref = GIT(["rev-parse", "--symbolic-full-name", "HEAD"], cwd=path).stdout.strip()
    watched_refs = {"refs/heads/main", "refs/remotes/origin/main"}
    if head_ref.startswith("refs/heads/"):
        watched_refs.update({head_ref, "refs/remotes/origin/" + head_ref.removeprefix("refs/heads/")})
    return {
        "head": GIT(["rev-parse", "HEAD"], cwd=path).stdout.strip(),
        "head_ref": head_ref,
        "refs": GIT(["for-each-ref", "--format=%(refname) %(objectname)", *sorted(watched_refs)], cwd=path).stdout,
        "status_sha256": hashlib.sha256(GIT(["status", "--porcelain=v1", "-z"], cwd=path, text=False).stdout).hexdigest(),
        "diff_sha256": hashlib.sha256(GIT(["diff", "--binary", "HEAD"], cwd=path, text=False).stdout).hexdigest(),
        "working_source_sha256": SOURCE["working_source_digest"](path),
        "untracked": {
            name: hashlib.sha256((path / name).read_bytes()).hexdigest()
            for name in untracked.split("\0") if name and (path / name).is_file()
        },
    }


def test_command(command: str) -> list[str]:
    # Commands are arguments, never shell source. Keep this bounded bundle to
    # offline Cargo tests instead of executing arbitrary manifest programs.
    if any(char in command for char in "\n\r;|&<>$`"):
        raise VerificationError("Manifest test commands may not contain shell syntax")
    arguments = shlex.split(command)
    if arguments[:2] != ["cargo", "test"] or not {"--locked", "--offline"} <= set(arguments):
        raise VerificationError("Manifest checks must be cargo test --locked --offline commands")
    if any(value.startswith(("--config", "-Z")) for value in arguments):
        raise VerificationError("Manifest commands may not override Cargo configuration")
    return arguments


def assemble_poc(revision: str, destination: Path) -> str:
    SOURCE["reject_symlink_components"](destination, allow_missing_leaf=True)
    if destination.exists() or ROOT / "artifacts" not in destination.parents:
        raise VerificationError("Pinned PoC assembly must use a new private artifacts directory")
    destination.mkdir(mode=0o700)
    GIT(["init", "--quiet"], cwd=destination)
    guard = SOURCE["install_push_guard"](destination)
    SOURCE["verify_guard"](destination, guard)
    GIT(["-c", "protocol.allow=never", "-c", "protocol.file.allow=always",
         "fetch", "--quiet", "--no-tags", str(ROOT), revision], cwd=destination)
    GIT(["checkout", "--quiet", "--detach", "FETCH_HEAD"], cwd=destination)
    if GIT(["rev-parse", "HEAD"], cwd=destination).stdout.strip() != revision:
        raise VerificationError("PoC source does not match the paired revision")
    SOURCE["verify_guard"](destination, guard)
    return guard


def run_check(
    arguments: list[str], cwd: Path, target: Path, log_path: Path,
    environment: dict | None = None, cargo_path: str | None = None,
    profile: VerificationProfile = BASELINE_PROFILE,
) -> dict:
    environment = environment or execution_environment(target)
    if cargo_path is None:
        rustup = shutil.which("rustup")
        if rustup is None:
            raise VerificationError("Pinned Rust toolchain resolver is unavailable")
        selected = subprocess.run(
            [rustup, "which", "--toolchain", "1.95.0", "cargo"],
            env=environment, capture_output=True, text=True, check=True,
        )
        cargo_path = selected.stdout.strip()
    executable = Path(cargo_path).resolve(strict=True)
    started = time.monotonic()
    metadata = arguments[1] == "metadata"
    stderr_path = log_path.with_suffix(".stderr.log") if metadata else None
    with log_path.open("x", encoding="utf-8") as log:
        if stderr_path is not None:
            with stderr_path.open("x", encoding="utf-8") as stderr:
                result = subprocess.run([str(executable), *arguments[1:]], cwd=cwd, env=environment, stdout=log, stderr=stderr)
        else:
            result = subprocess.run([str(executable), *arguments[1:]], cwd=cwd, env=environment, stdout=log, stderr=subprocess.STDOUT)
    receipt = {
        "arguments": arguments, "executable": str(executable), "executable_sha256": SOURCE["sha256"](executable), "source": str(cwd), "target": str(target),
        "log": str(log_path), "log_sha256": SOURCE["sha256"](log_path),
        "exit_code": result.returncode, "seconds": round(time.monotonic() - started, 3),
    }
    if stderr_path is not None:
        receipt.update(stderr_log=str(stderr_path), stderr_sha256=SOURCE["sha256"](stderr_path))
    if result.returncode:
        raise VerificationError(f"Verification command failed; inspect {log_path}")
    receipt["tests"] = verify_test_output(arguments, log_path.read_text(encoding="utf-8"), profile)
    return receipt


def verify_validation_boundary(
    poc: Path, vizor: Path, revision: str, metadata: Path,
    profile: VerificationProfile = BASELINE_PROFILE,
) -> dict:
    try:
        receipt = SNAPSHOT["verify_sources"](
            poc, vizor, revision, layout=profile.snapshot_layout,
        )
        receipt.update(SNAPSHOT["verify_graph"](
            json.loads(metadata.read_text()), vizor, layout=profile.snapshot_layout,
        ))
    except (SNAPSHOT["SnapshotError"], ValueError, KeyError) as error:
        raise VerificationError("The pinned companion validation source or graph is invalid") from error
    receipt["metadata_sha256"] = SOURCE["sha256"](metadata)
    receipt["layout"] = profile.snapshot_layout
    return receipt


def verify_vectors(poc: Path, vizor: Path, generated: Path) -> str:
    original = (poc / VECTOR_PATH).read_bytes()
    if generated.read_bytes() != original or (vizor / VIZOR_VECTOR_PATH).read_bytes() != original:
        raise VerificationError("Independent companion vectors differ from the pinned PoC generator")
    document = json.loads(original)
    if document.get("schema") != "vizor.offline-account-vectors.v1" or document.get("synthetic") is not True:
        raise VerificationError("Unexpected companion vector identity")
    expected = {"ordinary-send", "native-vault"}
    cases = document.get("cases", [])
    if len(cases) != 2 or {case.get("name") for case in cases} != expected:
        raise VerificationError("Both original synthetic account vectors are required")
    for case in cases:
        name = case["name"]
        raw = (poc / "fixtures" / name / "account-export.cbor").read_bytes()
        if bytes.fromhex(case["envelope_hex"]) != raw or hashlib.sha256(raw).hexdigest() != case["envelope_sha256"]:
            raise VerificationError("Account vector does not match its original canonical envelope")
    return hashlib.sha256(original).hexdigest()


def verify(arguments: argparse.Namespace) -> dict:
    profile = verification_profile(arguments.profile)
    manifest_path = arguments.manifest.absolute()
    require_bundle_manifest(manifest_path, profile)
    manifest = SOURCE["validate_manifest"](
        manifest_path,
        SOURCE["load_manifest"](manifest_path),
        expected_repository=profile.companion_repository,
        expected_branch=profile.companion_branch,
    )
    poc_commands = [test_command(value) for value in manifest["poc_commands"]]
    vizor_commands = [test_command(value) for value in manifest["vizor_commands"]]
    if (
        tuple(tuple(command) for command in poc_commands) != profile.poc_checks
        or tuple(tuple(command) for command in vizor_commands) != profile.vizor_checks
    ):
        raise VerificationError(f"Manifest checks do not match the {profile.name} verification scope")
    source = arguments.source.absolute()
    output = arguments.output.absolute()
    SOURCE["reject_symlink_components"](output, allow_missing_leaf=True)
    if ROOT / "artifacts" not in output.parents or output.exists():
        raise VerificationError("Output must be a new directory below the private PoC artifacts directory")
    if source == ROOT or source in output.parents:
        raise VerificationError("Output may not be within the pinned companion source")
    companion = SOURCE["validate_companion"](source, manifest)
    SOURCE["validate_poc_binding"](manifest["poc_revision"], manifest["fixture_hash"])
    before = {"vizor": source_snapshot(source), "poc": source_snapshot(ROOT)}
    bundle_hash = SOURCE["sha256"](manifest_path)
    output.mkdir(mode=0o700, parents=True)
    poc = output / "poc-source"
    vizor = source
    receipt = {
        "schema": "vizor.private-integration-verification.v2", "status": "running",
        "profile": profile.name, "snapshot_layout": profile.snapshot_layout,
        "scope": profile.scope, "manifest": profile.canonical_manifest, "manifest_sha256": bundle_hash,
        "verifier_sources": {name: SOURCE["sha256"](ROOT / "scripts" / name) for name in ("verify-vizor-integration.py", "verify-vizor-integration.sh", "private-companion-source.py", "verify-companion-validation-snapshot.py", "cargo_native_cache.py")},
        "poc_revision": manifest["poc_revision"], "vizor_base": manifest["base_commit"],
        "source_model": "full-private-repository", "companion_repository": manifest["companion_repository"],
        "companion_revision": manifest["companion_revision"], "companion": companion,
        "expected_tree": manifest["expected_tree"], "checks": [],
        "cache_reused": arguments.reuse_cache,
        "limitations": ["Flutter and app checks run separately", "No physical camera acceptance", profile.native_scope_limitation, "Synthetic RPC and stored scan observations do not establish named-chain submission or confirmation", "Temporary ordinary-heap copies of non-secret request/QR metadata remain", "No physical device acceptance", "Cargo offline dependency mode; no process network sandbox", "Existing online PCZT features are unified; validation crates have no privileged features"],
    }
    poc_target = ROOT / "artifacts/canonical-poc-integration-target" if arguments.reuse_cache else output / "poc-target"
    vizor_target = ROOT / "artifacts/vizor-integration-target" if arguments.reuse_cache else output / "vizor-target"
    cache_leases = []
    cache_identities = {}
    cache_environments = {}
    cache_packages = {}
    try:
        for target in (poc_target, vizor_target):
            SOURCE["reject_symlink_components"](target, allow_missing_leaf=True)
        poc_guard = assemble_poc(manifest["poc_revision"], poc)
        receipt["toolchain"] = toolchain_provenance([poc, vizor], poc_target)
        if arguments.reuse_cache:
            cache_environments = {
                "poc": execution_environment(poc_target),
                "vizor": execution_environment(vizor_target),
            }
            cache_identities = {
                "poc": collect_identity(
                    poc, cache_environments["poc"], POC_SOURCE,
                    filesystem_source_inventory(poc, POC_SOURCE),
                ),
                "vizor": collect_identity(
                    vizor, cache_environments["vizor"], COMPANION_SOURCE,
                    git_source_inventory(vizor, COMPANION_SOURCE),
                ),
            }
            for lane, target in (("poc", poc_target), ("vizor", vizor_target)):
                lease = CacheLease(target, cache_identities[lane])
                cache_leases.append(lease)
            require_identity_unchanged(
                cache_identities["poc"], poc, cache_environments["poc"], POC_SOURCE,
                filesystem_source_inventory(poc, POC_SOURCE),
            )
            require_identity_unchanged(
                cache_identities["vizor"], vizor, cache_environments["vizor"],
                COMPANION_SOURCE, git_source_inventory(vizor, COMPANION_SOURCE),
            )
        metadata = output / "companion-metadata.json"
        receipt["checks"].append(run_check(
            ["cargo", "metadata", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--format-version", "1"],
            vizor, vizor_target, metadata,
            **({"environment": cache_environments["vizor"],
                "cargo_path": cache_identities["vizor"].cargo_path}
               if arguments.reuse_cache else {}),
        ))
        if arguments.reuse_cache:
            poc_metadata = output / "poc-metadata.json"
            receipt["checks"].append(run_check(
                ["cargo", "metadata", "--locked", "--offline", "--format-version", "1"],
                poc, poc_target, poc_metadata, cache_environments["poc"],
                cache_identities["poc"].cargo_path,
            ))
            cache_packages = {
                "poc": local_workspace_packages(json.loads(poc_metadata.read_text()), poc, POC_SOURCE),
                "vizor": local_workspace_packages(json.loads(metadata.read_text()), vizor, COMPANION_SOURCE),
            }
            for index, (lane, cwd, manifest_root) in enumerate((
                ("poc", poc, poc / "Cargo.toml"),
                ("vizor", vizor, vizor / "rust/Cargo.toml"),
            )):
                lease = cache_leases[index]
                for command in lease.prepare_commands(manifest_root, cache_packages[lane]):
                    receipt["checks"].append(run_check(
                        command, cwd, lease.target, output / f"{lane}-cache-clean.log",
                        cache_environments[lane], cache_identities[lane].cargo_path,
                    ))
        receipt["validation_snapshot"] = verify_validation_boundary(
            poc, vizor, manifest["poc_revision"], metadata, profile,
        )
        for lane, commands, cwd, target in [
            ("poc", poc_commands, poc, poc_target),
            ("vizor", vizor_commands, vizor, vizor_target),
        ]:
            for index, command in enumerate(commands):
                print(f"Checking {lane} command {index + 1} against its pinned source", flush=True)
                receipt["checks"].append(run_check(
                    command, cwd, target, output / f"{lane}-{index + 1}.log",
                    profile=profile,
                    **({"environment": cache_environments[lane],
                        "cargo_path": cache_identities[lane].cargo_path}
                       if arguments.reuse_cache else {}),
                ))
        generated = output / "generated-vectors.json"
        receipt["checks"].append(run_check(
            ["cargo", "run", "--locked", "--offline", "-p", profile.vector_generator_package, "--",
             "companion-account-vectors", str(generated)], poc, poc_target, output / "vectors.log",
            **({"environment": cache_environments["poc"],
                "cargo_path": cache_identities["poc"].cargo_path}
               if arguments.reuse_cache else {})))
        receipt["vectors_sha256"] = verify_vectors(poc, vizor, generated)
        if verify_validation_boundary(
            poc, vizor, manifest["poc_revision"], metadata, profile,
        ) != receipt["validation_snapshot"]:
            raise VerificationError("The validation snapshot or dependency evidence changed during checks")
        if toolchain_provenance([poc, vizor], poc_target) != receipt["toolchain"]:
            raise VerificationError("The pinned toolchain or Cargo configuration changed during checks")
        cargo = receipt["toolchain"]["tools"]["cargo"]
        if any(check.get("executable") != cargo["path"] or check.get("executable_sha256") != cargo["sha256"] for check in receipt["checks"]):
            raise VerificationError("A check used a different Cargo executable from the pinned toolchain")
        if arguments.reuse_cache:
            require_identity_unchanged(
                cache_identities["poc"], poc, cache_environments["poc"], POC_SOURCE,
                filesystem_source_inventory(poc, POC_SOURCE),
            )
            require_identity_unchanged(
                cache_identities["vizor"], vizor, cache_environments["vizor"],
                COMPANION_SOURCE, git_source_inventory(vizor, COMPANION_SOURCE),
            )
            for lane, lease in zip(("poc", "vizor"), cache_leases):
                lease.commit()
            receipt["cache_provenance"] = {
                lane: {
                    "target": str(lease.target),
                    "packages": cache_packages[lane],
                    "marker": marker_value(cache_identities[lane]),
                    "helper_sha256": helper_sha256(),
                }
                for lane, lease in zip(("poc", "vizor"), cache_leases)
            }
        for path, guard in [(poc, poc_guard)]:
            SOURCE["verify_guard"](path, guard)
            if GIT(["status", "--porcelain"], cwd=path).stdout:
                raise VerificationError("A test changed an assembled source checkout")
        if SOURCE["validate_companion"](source, manifest) != companion:
            raise VerificationError("Vizor source tree changed during verification")
        if GIT(["rev-parse", "HEAD"], cwd=poc).stdout.strip() != manifest["poc_revision"]:
            raise VerificationError("PoC revision changed during verification")
        receipt["observed_poc_revision"] = GIT(["rev-parse", "HEAD"], cwd=poc).stdout.strip()
        receipt["observed_poc_tree"] = GIT(["rev-parse", "HEAD^{tree}"], cwd=poc).stdout.strip()
        receipt["observed_vizor_tree"] = companion["tree"]
        receipt["observed_vizor_revision"] = companion["head"]
        receipt["assemblies"] = [{"path": str(path), "remotes": GIT(["remote"], cwd=path).stdout.splitlines(), "alternates": False, "push_guard_sha256": guard} for path, guard in [(poc, poc_guard)]]
        if SOURCE["sha256"](manifest_path) != bundle_hash:
            raise VerificationError("Pairing manifest changed during verification")
        SOURCE["validate_manifest"](
            manifest_path,
            SOURCE["load_manifest"](manifest_path),
            expected_repository=profile.companion_repository,
            expected_branch=profile.companion_branch,
        )
        receipt.update({"status": "pass", "poc_assembly_has_no_remotes": True, "push_guards_verified": True})
    except Exception as error:
        receipt.update({"status": "fail", "error": str(error)})
        raise
    except KeyboardInterrupt:
        receipt.update({"status": "fail", "error": "Verification interrupted"})
        raise
    finally:
        try:
            after = {"vizor": source_snapshot(source), "poc": source_snapshot(ROOT)}
            receipt["source_snapshots_preserved"] = before == after
        except (SOURCE["SourceError"], OSError, ValueError, subprocess.CalledProcessError):
            receipt["source_snapshots_preserved"] = False
        if not receipt["source_snapshots_preserved"]:
            receipt.update({"status": "fail", "error": "A pinned source changed during verification"})
        cleanup_errors = []
        for lease in reversed(cache_leases):
            try:
                lease.close()
            except (OSError, RuntimeError) as error:
                cleanup_errors.append(
                    f"cache lease cleanup failed for {lease.target}: {error}"
                )
        if cleanup_errors:
            receipt["cleanupErrors"] = cleanup_errors
            receipt.update(status="fail", error="; ".join(cleanup_errors))
        publish_report(output, receipt)
    if receipt["status"] != "pass":
        raise VerificationError("Pinned source preservation failed")
    return receipt


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=tuple(PROFILES), default="baseline")
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--reuse-cache", action="store_true", help="Reuse private Cargo caches and record that limitation in the receipt")
    arguments = parser.parse_args()
    profile = verification_profile(arguments.profile)
    if arguments.manifest is None:
        arguments.manifest = ROOT / profile.canonical_manifest
    try:
        receipt = verify(arguments)
    except (VerificationError, SOURCE["SourceError"], OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Private integration verification failed: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Private verification interrupted; guarded local assemblies retained", file=sys.stderr)
        return 130
    print(f"Passed {receipt['scope']}; report: {arguments.output / 'report.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
