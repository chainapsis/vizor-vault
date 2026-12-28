use super::*;
use crate::round_api::{
    RoundLease, RoundRequestRetireToken, RoundReviewHandle, RoundTerminalCancelToken,
};

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_prepare_hidden(hidden: VaultNativeToken) -> VaultRoundPreparedResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::prepare_hidden(&RoundHiddenHandle::from_token(hidden)) {
            Ok(round_api::RoundPreparationOutcome::Prepared(value)) => {
                let review_bytes = match u32::try_from(value.review_bytes) {
                    Ok(value) if value != 0 && value as usize <= MAX_OUTPUT_BYTES => value,
                    _ => {
                        let _ = round_api::abort_prepared(&value.candidate);
                        return VaultRoundPreparedResult::error(VaultNativeStatus::ResponseLimit);
                    }
                };
                VaultRoundPreparedResult {
                    status: VaultNativeStatus::Ok,
                    outcome: if value.replacement { 3 } else { 1 },
                    candidate: value.candidate.into_token(),
                    request_retire: value.request_retire.into_token(),
                    terminal_cancel: value.terminal_cancel.into_token(),
                    review_binding: *value.binding.as_bytes(),
                    review_bytes,
                    response: VaultRoundResponseHandle::empty(),
                }
            }
            Ok(round_api::RoundPreparationOutcome::Replay(value)) => VaultRoundPreparedResult {
                outcome: 2,
                response: value.response.into(),
                ..VaultRoundPreparedResult::error(VaultNativeStatus::Ok)
            },
            Err(status) => VaultRoundPreparedResult::error(status),
        },
        || VaultRoundPreparedResult::error(VaultNativeStatus::Internal),
    )
}

/// The `review` field in this read-only packet names the candidate, never a
/// signing review handle. The buffer is released with vault_mobile_free.
#[unsafe(no_mangle)]
pub extern "C" fn vault_round_prepared_review(
    candidate: VaultNativeToken,
) -> VaultRoundReviewResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let token = round_api::RoundCandidateHandle::from_token(candidate);
            match round_api::prepared_review(&token) {
                Ok(snapshot) => copy_review_snapshot(snapshot, token.into_token()),
                Err(status) => VaultRoundReviewResult::error(status),
            }
        },
        || VaultRoundReviewResult::error(VaultNativeStatus::Internal),
    )
}

/// # Safety
/// `observed_binding` must be readable and unchanged for `observed_len` bytes
/// throughout the call. Only a 32-byte binding is accepted.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_round_commit_prepared(
    candidate: VaultNativeToken,
    observed_binding: *const u8,
    observed_len: usize,
) -> VaultRoundCommitResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if observed_binding.is_null() || observed_len != 32 {
                return VaultRoundCommitResult::error(VaultNativeStatus::InvalidInput);
            }
            let mut binding = Zeroizing::new([0; 32]);
            // SAFETY: The caller guarantees the readable, stable region above;
            // the exact checked length is copied into a bounded erasing owner.
            binding.copy_from_slice(unsafe {
                std::slice::from_raw_parts(observed_binding, observed_len)
            });
            match round_api::commit_prepared(
                &round_api::RoundCandidateHandle::from_token(candidate),
                &binding,
            ) {
                Ok(value) => VaultRoundCommitResult::committed(value),
                Err(status) => VaultRoundCommitResult::error(status),
            }
        },
        || VaultRoundCommitResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_prepared_state(
    candidate: VaultNativeToken,
) -> VaultRoundCommitResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::prepared_state(&round_api::RoundCandidateHandle::from_token(candidate))
        {
            Ok(round_api::RoundPreparedState::Prepared) => VaultRoundCommitResult {
                state: 1,
                ..VaultRoundCommitResult::error(VaultNativeStatus::Ok)
            },
            Ok(round_api::RoundPreparedState::Committed(value)) => {
                VaultRoundCommitResult::committed(value)
            }
            Ok(round_api::RoundPreparedState::Aborted { retained }) => VaultRoundCommitResult {
                state: if retained { 4 } else { 3 },
                ..VaultRoundCommitResult::error(VaultNativeStatus::Ok)
            },
            Err(status) => VaultRoundCommitResult::error(status),
        },
        || VaultRoundCommitResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_abort_prepared(candidate: VaultNativeToken) -> VaultRoundAbortResult {
    let _network_entry = crate::network_api::entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultRoundAbortResult {
            status: VaultNativeStatus::Internal,
            retained: 0,
        };
    }
    catch_result(
        || match round_api::abort_prepared(&round_api::RoundCandidateHandle::from_token(candidate))
        {
            Ok(retained) => VaultRoundAbortResult {
                status: VaultNativeStatus::Ok,
                retained: u32::from(retained),
            },
            Err(status) => VaultRoundAbortResult {
                status,
                retained: 0,
            },
        },
        || VaultRoundAbortResult {
            status: VaultNativeStatus::Internal,
            retained: 0,
        },
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_conceal_request(token_value: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_result(
        || {
            round_api::conceal_request(&RoundRequestRetireToken::from_token(token_value))
                .map_or_else(|e| e, |()| VaultNativeStatus::Ok)
        },
        || VaultNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_terminal_cancel(token_value: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_result(
        || {
            round_api::terminal_cancel(&RoundTerminalCancelToken::from_token(token_value))
                .map_or_else(|e| e, |()| VaultNativeStatus::Ok)
        },
        || VaultNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_round_review(review: VaultNativeToken) -> VaultRoundReviewResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let review = RoundReviewHandle::from_token(review);
            let snapshot = match round_api::review(&review) {
                Ok(value) => value,
                Err(status) => return VaultRoundReviewResult::error(status),
            };
            copy_review_snapshot(snapshot, review.into_token())
        },
        || VaultRoundReviewResult::error(VaultNativeStatus::Internal),
    )
}

fn copy_review_snapshot(
    snapshot: round_api::RoundReviewSnapshot,
    token: VaultNativeToken,
) -> VaultRoundReviewResult {
    let source = snapshot.review_json();
    if source.is_empty() || source.len() > MAX_OUTPUT_BYTES {
        return VaultRoundReviewResult::error(VaultNativeStatus::ResponseLimit);
    }
    let mut copied = Vec::new();
    #[cfg(test)]
    if FAIL_REVIEW_COPY.with(|fault| fault.replace(false)) {
        return VaultRoundReviewResult::error(VaultNativeStatus::ResourceLimit);
    }
    if copied.try_reserve_exact(source.len()).is_err() {
        return VaultRoundReviewResult::error(VaultNativeStatus::ResourceLimit);
    }
    copied.extend_from_slice(source);
    let binding = *snapshot.review_binding().as_bytes();
    drop(snapshot);
    VaultRoundReviewResult {
        status: VaultNativeStatus::Ok,
        review: token,
        review_binding: binding,
        review_json: crate::into_buffer(copied),
    }
}

/// # Safety
/// `observed_binding` must identify a valid, readable region that remains
/// unchanged for `observed_len` bytes during this call, with no concurrent
/// mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_round_approve(
    review: VaultNativeToken,
    observed_binding: *const u8,
    observed_len: usize,
    now_ms: u64,
) -> VaultRoundLeaseResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if let Err(status) = round_api::validate_now_ms(now_ms) {
                return VaultRoundLeaseResult::error(status);
            }
            if observed_binding.is_null() || observed_len != 32 {
                return VaultRoundLeaseResult::error(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: Exact bounds were checked, and the caller contract keeps
            // this region valid and unchanged without concurrent mutation.
            let observed = unsafe { std::slice::from_raw_parts(observed_binding, observed_len) };
            let Ok(observed) = <&[u8; 32]>::try_from(observed) else {
                return VaultRoundLeaseResult::error(VaultNativeStatus::InvalidInput);
            };
            match round_api::approve_observed(
                &RoundReviewHandle::from_token(review),
                observed,
                now_ms,
            ) {
                Ok(approved) => VaultRoundLeaseResult {
                    status: VaultNativeStatus::Ok,
                    lease: approved.lease.into_token(),
                },
                Err(status) => VaultRoundLeaseResult::error(status),
            }
        },
        || VaultRoundLeaseResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_rollback(lease: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            round_api::rollback_authorization(RoundLease::from_token(lease))
                .map_or_else(|status| status, |()| VaultNativeStatus::Ok)
        },
        || VaultNativeStatus::Internal,
    )
}

/// # Safety
/// `protected_record` must identify a valid, readable region that remains
/// unchanged for `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_round_finish(
    lease: VaultNativeToken,
    protected_record: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultRoundResponseResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if let Err(status) = round_api::validate_now_ms(now_ms) {
                return VaultRoundResponseResult::error(status);
            }
            if protected_record.is_null() || len != vizor_vault_store::native_vault::PAYLOAD_BYTES {
                return VaultRoundResponseResult::error(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: Exact bounds were checked, and the caller contract keeps
            // this region valid and unchanged without concurrent mutation.
            let protected_record = unsafe { std::slice::from_raw_parts(protected_record, len) };
            match round_api::finish(RoundLease::from_token(lease), protected_record, now_ms) {
                Ok(finished) => VaultRoundResponseResult {
                    status: VaultNativeStatus::Ok,
                    response: finished.response.into(),
                },
                Err(status) => VaultRoundResponseResult::error(status),
            }
        },
        || VaultRoundResponseResult::error(VaultNativeStatus::Internal),
    )
}
