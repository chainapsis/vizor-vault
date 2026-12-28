use super::*;
use crate::round_api::NOW_MS;
use std::mem::{align_of, offset_of, size_of};

type Fixture = fn() -> (
    round_api::RoundScanBegin,
    Vec<zeroize::Zeroizing<Vec<u8>>>,
    RoundResponseHandle,
    round_api::RoundTerminalCancelToken,
);

fn prepare(
    fixture: Fixture,
) -> (
    VaultRoundPreparedResult,
    VaultRoundResponseHandle,
    VaultNativeToken,
    VaultNativeToken,
) {
    let (scan, fragments, response, terminal) = fixture();
    let scan = scan.scan.into_token();
    for fragment in fragments {
        // SAFETY: the borrowed fixture string stays readable and unchanged.
        let result =
            unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
        assert!(matches!(
            result.status,
            VaultNativeStatus::Ok | VaultNativeStatus::Pending
        ));
    }
    let hidden = crate::round_camera_stopped_test(scan.clone());
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let prepared = vault_round_prepare_hidden(hidden.hidden);
    assert_eq!(prepared.status, VaultNativeStatus::Ok);
    (prepared, response.into(), scan, terminal.into_token())
}

fn assert_empty_commit(value: &VaultRoundCommitResult) {
    assert_eq!(value.state, 0);
    assert_eq!(value.review.bytes, [0; 32]);
    assert_eq!(value.request_retire.bytes, [0; 32]);
    assert_eq!(value.terminal_cancel.bytes, [0; 32]);
}

#[test]
fn prepared_c_layout_is_fixed_and_header_declares_each_entry() {
    assert_eq!(size_of::<VaultRoundPreparedResult>(), 204);
    assert_eq!(align_of::<VaultRoundPreparedResult>(), 4);
    assert_eq!(offset_of!(VaultRoundPreparedResult, outcome), 4);
    assert_eq!(offset_of!(VaultRoundPreparedResult, candidate), 8);
    assert_eq!(offset_of!(VaultRoundPreparedResult, request_retire), 40);
    assert_eq!(offset_of!(VaultRoundPreparedResult, terminal_cancel), 72);
    assert_eq!(offset_of!(VaultRoundPreparedResult, review_binding), 104);
    assert_eq!(offset_of!(VaultRoundPreparedResult, review_bytes), 136);
    assert_eq!(offset_of!(VaultRoundPreparedResult, response), 140);
    assert_eq!(size_of::<VaultRoundCommitResult>(), 104);
    assert_eq!(align_of::<VaultRoundCommitResult>(), 4);
    assert_eq!(offset_of!(VaultRoundCommitResult, state), 4);
    assert_eq!(offset_of!(VaultRoundCommitResult, review), 8);
    assert_eq!(offset_of!(VaultRoundCommitResult, request_retire), 40);
    assert_eq!(offset_of!(VaultRoundCommitResult, terminal_cancel), 72);
    assert_eq!(size_of::<VaultRoundAbortResult>(), 8);
    assert_eq!(offset_of!(VaultRoundAbortResult, retained), 4);
    let header = include_str!("../../include/vault_mobile.h");
    for declaration in [
        "VaultRoundPreparedResult vault_round_prepare_hidden(VaultNativeToken hidden);",
        "VaultRoundReviewResult vault_round_prepared_review(VaultNativeToken candidate);",
        "VaultRoundCommitResult vault_round_prepared_state(VaultNativeToken candidate);",
        "VaultRoundAbortResult vault_round_abort_prepared(VaultNativeToken candidate);",
    ] {
        assert!(header.contains(declaration));
    }
    assert!(header.contains(
        "VaultRoundCommitResult vault_round_commit_prepared(VaultNativeToken candidate,"
    ));
}

#[test]
fn prepared_c_copy_failure_is_empty_and_abort_retains_the_real_response() {
    let _guard = crate::global_c_abi_test_guard();
    for fixture in [
        round_api::intake_tests::abi_next_request_successor as Fixture,
        round_api::intake_tests::abi_next_request_replacement,
    ] {
        let (prepared, response, _, terminal) = prepare(fixture);
        assert!(matches!(prepared.outcome, 1 | 3));
        assert_ne!(prepared.candidate.bytes, [0; 32]);
        assert!(prepared.review_bytes > 0 && prepared.review_bytes as usize <= MAX_OUTPUT_BYTES);
        assert_eq!(prepared.response.display.bytes, [0; 32]);
        assert_eq!(prepared.response.acknowledgement.bytes, [0; 32]);
        FAIL_REVIEW_COPY.with(|fault| fault.set(true));
        let failed = vault_round_prepared_review(prepared.candidate.clone());
        assert_eq!(failed.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(failed.review.bytes, [0; 32]);
        assert_eq!(failed.review_binding, [0; 32]);
        assert!(failed.review_json.data.is_null());
        assert_eq!(failed.review_json.len, 0);
        let copied = vault_round_prepared_review(prepared.candidate.clone());
        assert_eq!(copied.status, VaultNativeStatus::Ok);
        assert_eq!(copied.review.bytes, prepared.candidate.bytes);
        assert_eq!(copied.review_binding, prepared.review_binding);
        assert_eq!(copied.review_json.len, prepared.review_bytes as usize);
        // SAFETY: this test owns the one returned review allocation.
        unsafe { crate::vault_mobile_free(copied.review_json) };
        let committed_review = vault_custody_round_review(prepared.candidate.clone());
        assert_ne!(committed_review.status, VaultNativeStatus::Ok);
        assert!(committed_review.review_json.data.is_null());
        let aborted = vault_round_abort_prepared(prepared.candidate.clone());
        assert_eq!(aborted.status, VaultNativeStatus::Ok);
        assert_eq!(aborted.retained, 1);
        let aborted_state = vault_round_prepared_state(prepared.candidate);
        assert_eq!(
            (aborted_state.status, aborted_state.state),
            (VaultNativeStatus::Ok, 4)
        );
        let display = vault_round_redisplay(response, NOW_MS);
        assert_eq!(display.status, VaultNativeStatus::Ok);
        // SAFETY: this test owns the exact returned metadata allocation.
        unsafe { crate::vault_mobile_free(display.metadata_json) };
        assert_eq!(vault_round_terminal_cancel(terminal), VaultNativeStatus::Ok);
    }
}

#[test]
fn prepared_c_commit_is_idempotent_and_lost_delivery_uses_original_scan() {
    let _guard = crate::global_c_abi_test_guard();
    let (prepared, response, scan, _) =
        prepare(round_api::intake_tests::abi_next_request_replacement);
    let pending = vault_round_prepared_state(prepared.candidate.clone());
    assert_eq!((pending.status, pending.state), (VaultNativeStatus::Ok, 1));
    assert_eq!(pending.review.bytes, [0; 32]);
    let mut wrong = prepared.review_binding;
    wrong[0] ^= 1;
    // SAFETY: both fixed binding arrays are stable and readable for each call.
    let bad =
        unsafe { vault_round_commit_prepared(prepared.candidate.clone(), wrong.as_ptr(), 32) };
    assert_eq!(bad.status, VaultNativeStatus::BindingMismatch);
    assert_empty_commit(&bad);
    let first = unsafe {
        vault_round_commit_prepared(
            prepared.candidate.clone(),
            prepared.review_binding.as_ptr(),
            32,
        )
    };
    assert_eq!((first.status, first.state), (VaultNativeStatus::Ok, 2));
    let duplicate = unsafe {
        vault_round_commit_prepared(
            prepared.candidate.clone(),
            prepared.review_binding.as_ptr(),
            32,
        )
    };
    let queried = vault_round_prepared_state(prepared.candidate.clone());
    assert_eq!(first.review.bytes, duplicate.review.bytes);
    assert_eq!(first.review.bytes, queried.review.bytes);
    assert_eq!(first.request_retire.bytes, duplicate.request_retire.bytes);
    assert_eq!(first.terminal_cancel.bytes, duplicate.terminal_cancel.bytes);
    assert_eq!(vault_round_cancel_intake(scan), VaultNativeStatus::Ok);
    assert_ne!(
        vault_round_redisplay(response, NOW_MS).status,
        VaultNativeStatus::Ok
    );
    assert_ne!(
        vault_custody_round_review(first.review).status,
        VaultNativeStatus::Ok
    );
    let retired = vault_round_prepared_state(prepared.candidate);
    assert_eq!((retired.status, retired.state), (VaultNativeStatus::Ok, 3));
    assert_eq!(retired.review.bytes, [0; 32]);
}

#[test]
fn prepared_c_replay_has_no_candidate_or_new_owner() {
    let _guard = crate::global_c_abi_test_guard();
    let (replay, response, _, _) = prepare(round_api::intake_tests::abi_next_request_replay);
    assert_eq!(replay.outcome, 2);
    assert_eq!(replay.candidate.bytes, [0; 32]);
    assert_eq!(replay.request_retire.bytes, [0; 32]);
    assert_eq!(replay.terminal_cancel.bytes, [0; 32]);
    assert_eq!(replay.review_binding, [0; 32]);
    assert_eq!(replay.review_bytes, 0);
    assert_eq!(replay.response.display.bytes, response.display.bytes);
    assert_eq!(
        replay.response.acknowledgement.bytes,
        response.acknowledgement.bytes
    );
}

#[test]
fn prepared_c_invalid_entries_have_canonical_empty_outputs() {
    let _guard = crate::global_c_abi_test_guard();
    let invalid = vault_round_prepare_hidden(empty_token());
    assert_ne!(invalid.status, VaultNativeStatus::Ok);
    assert_eq!(invalid.outcome, 0);
    assert_eq!(invalid.candidate.bytes, [0; 32]);
    assert_eq!(invalid.request_retire.bytes, [0; 32]);
    assert_eq!(invalid.terminal_cancel.bytes, [0; 32]);
    assert_eq!(invalid.review_binding, [0; 32]);
    assert_eq!(invalid.review_bytes, 0);
    assert_eq!(invalid.response.display.bytes, [0; 32]);
    assert_eq!(invalid.response.acknowledgement.bytes, [0; 32]);
    // SAFETY: invalid lengths/null are rejected before any dereference.
    for len in [0, 31, 32, 33] {
        let result = unsafe { vault_round_commit_prepared(empty_token(), std::ptr::null(), len) };
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
        assert_empty_commit(&result);
    }
    let query = vault_round_prepared_state(empty_token());
    assert_ne!(query.status, VaultNativeStatus::Ok);
    assert_empty_commit(&query);
    let abort = vault_round_abort_prepared(empty_token());
    assert_ne!(abort.status, VaultNativeStatus::Ok);
    assert_eq!(abort.retained, 0);
}
