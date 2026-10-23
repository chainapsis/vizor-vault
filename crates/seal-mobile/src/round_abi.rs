//! Closed C adapter for the native signing-round owner.

use std::panic::{AssertUnwindSafe, catch_unwind};

#[cfg(test)]
use std::cell::Cell;

use seal_core::{
    native_operation::NativeSigningRoundLimits,
    spend_v2::{PROVISIONAL_MAX_REVIEW_CBOR_BYTES, PROVISIONAL_MAX_REVIEW_ITEMS},
};
use seal_protocol::{
    MAX_ACTION_SIGNATURES, MAX_ENVELOPE_BYTES, MAX_INDEPENDENT_BATCH_ITEMS, MAX_PCZT_BYTES,
    MAX_UR_FRAGMENT_BYTES,
};

use crate::{
    MAX_OUTPUT_BYTES, SealMobileBuffer,
    native_api::{SealNativeRollbackResult, SealNativeStatus, SealNativeToken},
    round_api::{
        self, RoundDeliveryState, RoundHiddenHandle, RoundHiddenOutcome, RoundLease,
        RoundRequestRetireToken, RoundResponseHandle, RoundReviewHandle, RoundScanFrameStatus,
        RoundScanHandle, RoundScanPhase, RoundTerminalCancelToken,
    },
};

const FRAME_INCOMPLETE: u32 = 1;
const FRAME_DUPLICATE: u32 = 2;
const FRAME_READY: u32 = 3;

const CLOSED_ROUND_MEMBERS: usize = MAX_INDEPENDENT_BATCH_ITEMS;
const CLOSED_ROUND_SIGNATURES: usize = MAX_ACTION_SIGNATURES;
const CLOSED_ROUND_PREFIX_BYTES: usize = MAX_ENVELOPE_BYTES;
const CLOSED_ROUND_RESPONSE_ITEMS: usize = CLOSED_ROUND_MEMBERS;

fn closed_round_facts() -> Option<usize> {
    CLOSED_ROUND_MEMBERS.checked_mul(PROVISIONAL_MAX_REVIEW_ITEMS)
}

fn closed_round_member_review_bytes() -> Option<usize> {
    CLOSED_ROUND_MEMBERS
        .checked_mul(PROVISIONAL_MAX_REVIEW_CBOR_BYTES)?
        .checked_add(MAX_PCZT_BYTES)?
        .checked_add(164usize.checked_mul(CLOSED_ROUND_MEMBERS)?)?
        .checked_add(5usize.checked_mul(CLOSED_ROUND_SIGNATURES)?)
}

fn closed_round_aggregate_review_bytes(facts: usize) -> Option<usize> {
    CLOSED_ROUND_PREFIX_BYTES
        .checked_add(CLOSED_ROUND_MEMBERS.checked_mul(PROVISIONAL_MAX_REVIEW_CBOR_BYTES)?)?
        .checked_add(164usize.checked_mul(CLOSED_ROUND_MEMBERS)?)?
        .checked_add(5usize.checked_mul(CLOSED_ROUND_SIGNATURES)?)?
        .checked_add(3usize.checked_mul(49)?)?
        .checked_add(facts.checked_mul(17)?)
}

fn closed_round_review_bytes(facts: usize) -> Option<usize> {
    Some(closed_round_member_review_bytes()?.max(closed_round_aggregate_review_bytes(facts)?))
}

fn closed_round_limits() -> Result<NativeSigningRoundLimits, SealNativeStatus> {
    let facts = closed_round_facts().ok_or(SealNativeStatus::Internal)?;
    NativeSigningRoundLimits::new(
        CLOSED_ROUND_MEMBERS,
        facts,
        CLOSED_ROUND_SIGNATURES,
        CLOSED_ROUND_PREFIX_BYTES,
        closed_round_review_bytes(facts).ok_or(SealNativeStatus::Internal)?,
        CLOSED_ROUND_RESPONSE_ITEMS,
    )
    .map_err(|_| SealNativeStatus::Internal)
}

#[cfg(test)]
thread_local! {
    static FAIL_REVIEW_COPY: Cell<bool> = const { Cell::new(false) };
    static FAIL_RESPONSE_COPY: Cell<bool> = const { Cell::new(false) };
}

#[repr(C)]
pub struct SealRoundScanResult {
    pub status: SealNativeStatus,
    pub scan: SealNativeToken,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
    pub frame_state: u32,
}

#[repr(C)]
pub struct SealRoundScanStatusResult {
    pub status: SealNativeStatus,
    pub phase: u32,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundHiddenResult {
    pub status: SealNativeStatus,
    pub hidden: SealNativeToken,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundHiddenAcknowledgeResult {
    pub status: SealNativeStatus,
    pub outcome: u32,
    pub review: SealNativeToken,
    pub request_retire: SealNativeToken,
    pub terminal_cancel: SealNativeToken,
    pub response: SealRoundResponseHandle,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundReviewResult {
    pub status: SealNativeStatus,
    pub review: SealNativeToken,
    pub review_binding: [u8; 32],
    pub review_json: SealMobileBuffer,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundLeaseResult {
    pub status: SealNativeStatus,
    pub lease: SealNativeToken,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct SealRoundResponseHandle {
    pub display: SealNativeToken,
    pub acknowledgement: SealNativeToken,
}

#[repr(C)]
pub struct SealRoundResponseResult {
    pub status: SealNativeStatus,
    pub response: SealRoundResponseHandle,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundDisplayResult {
    pub status: SealNativeStatus,
    pub response_json: SealMobileBuffer,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundDeliveryResult {
    pub status: SealNativeStatus,
    pub delivery_state: u32,
}

fn token(bytes: [u8; 32]) -> SealNativeToken {
    SealNativeToken { bytes }
}
fn empty_token() -> SealNativeToken {
    token([0; 32])
}

impl SealRoundScanResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            scan: empty_token(),
            unique_fragments: 0,
            expected_fragments: 0,
            lifetime_kind: 0,
            remaining_ms: 0,
            frame_state: 0,
        }
    }
}
impl SealRoundScanStatusResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            phase: 0,
            unique_fragments: 0,
            expected_fragments: 0,
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}
impl SealRoundHiddenResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            hidden: empty_token(),
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}
impl SealRoundHiddenAcknowledgeResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            outcome: 0,
            review: empty_token(),
            request_retire: empty_token(),
            terminal_cancel: empty_token(),
            response: SealRoundResponseHandle::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}
impl SealRoundReviewResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            review: empty_token(),
            review_binding: [0; 32],
            review_json: SealMobileBuffer::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

impl SealRoundLeaseResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            lease: empty_token(),
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

impl SealRoundResponseHandle {
    fn empty() -> Self {
        Self {
            display: empty_token(),
            acknowledgement: empty_token(),
        }
    }

    fn into_typed(self) -> RoundResponseHandle {
        RoundResponseHandle::from_parts(self.display.bytes, self.acknowledgement.bytes)
    }
}

impl SealRoundResponseResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            response: SealRoundResponseHandle::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

impl SealRoundDisplayResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            response_json: SealMobileBuffer::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

impl SealRoundDeliveryResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            delivery_state: 0,
        }
    }
}

fn catch_result<T>(f: impl FnOnce() -> T, internal: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| internal())
}

/// Starts the product signing-round scanner with the native-selected network and
/// closed native policy. No caller controls policy or resource limits.
#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_round_scan_begin() -> SealRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let limits = match closed_round_limits() {
                Ok(limits) => limits,
                Err(status) => return SealRoundScanResult::error(status),
            };
            match round_api::scan_begin_supported(crate::selected_network(), limits) {
                Ok(value) => SealRoundScanResult {
                    status: SealNativeStatus::Ok,
                    scan: token(value.scan.bytes()),
                    unique_fragments: 0,
                    expected_fragments: 0,
                    lifetime_kind: value.lifetime_kind,
                    remaining_ms: value.remaining_ms,
                    frame_state: if value.staged_final_candidate { 4 } else { 0 },
                },
                Err(status) => SealRoundScanResult::error(status),
            }
        },
        || SealRoundScanResult::error(SealNativeStatus::Internal),
    )
}

/// # Safety
/// `fragment` must identify a valid, readable region that remains unchanged for
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_round_scan_frame(
    scan: SealNativeToken,
    fragment: *const u8,
    len: usize,
) -> SealRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if fragment.is_null() || len == 0 || len > MAX_UR_FRAGMENT_BYTES {
                return SealRoundScanResult::error(SealNativeStatus::InvalidInput);
            }
            // SAFETY: Pointer and length bounds were checked, and the caller
            // contract keeps this region valid and unchanged without concurrent
            // mutation.
            let bytes = unsafe { std::slice::from_raw_parts(fragment, len) };
            let Ok(fragment) = std::str::from_utf8(bytes) else {
                return SealRoundScanResult::error(SealNativeStatus::InvalidInput);
            };
            let scan_handle = RoundScanHandle::from_bytes(scan.bytes);
            match round_api::scan_frame(scan_handle, fragment) {
                Ok(value) => {
                    let (status, unique_fragments, expected_fragments, frame_state) =
                        match value.status {
                            RoundScanFrameStatus::Incomplete {
                                unique_fragments,
                                expected_fragments,
                            } => (
                                SealNativeStatus::Pending,
                                unique_fragments,
                                expected_fragments,
                                FRAME_INCOMPLETE,
                            ),
                            RoundScanFrameStatus::Duplicate {
                                unique_fragments,
                                expected_fragments,
                            } => (
                                SealNativeStatus::Pending,
                                unique_fragments,
                                expected_fragments,
                                FRAME_DUPLICATE,
                            ),
                            RoundScanFrameStatus::RequestReady {
                                unique_fragments,
                                expected_fragments,
                            } => (
                                SealNativeStatus::Ok,
                                unique_fragments,
                                expected_fragments,
                                FRAME_READY,
                            ),
                        };
                    SealRoundScanResult {
                        status,
                        scan: token(scan_handle.bytes()),
                        unique_fragments,
                        expected_fragments,
                        lifetime_kind: value.lifetime_kind,
                        remaining_ms: value.remaining_ms,
                        frame_state,
                    }
                }
                Err(status) => SealRoundScanResult::error(status),
            }
        },
        || SealRoundScanResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_scan_status(scan: SealNativeToken) -> SealRoundScanStatusResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::scan_status(RoundScanHandle::from_bytes(scan.bytes)) {
            Ok(value) => SealRoundScanStatusResult {
                status: SealNativeStatus::Ok,
                phase: match value.phase {
                    RoundScanPhase::Collecting => 1,
                    RoundScanPhase::Receiving => 2,
                    RoundScanPhase::AwaitingCameraStop => 3,
                    RoundScanPhase::AwaitingHiddenAcknowledgement => 4,
                    RoundScanPhase::Preparing => 5,
                },
                unique_fragments: value.unique_fragments,
                expected_fragments: value.expected_fragments,
                lifetime_kind: value.lifetime_kind,
                remaining_ms: value.remaining_ms,
            },
            Err(status) => SealRoundScanStatusResult::error(status),
        },
        || SealRoundScanStatusResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_camera_stopped(scan: SealNativeToken) -> SealRoundHiddenResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::camera_stopped(RoundScanHandle::from_bytes(scan.bytes)) {
            Ok(value) => SealRoundHiddenResult {
                status: SealNativeStatus::Ok,
                hidden: token(value.hidden.bytes()),
                lifetime_kind: value.lifetime_kind,
                remaining_ms: value.remaining_ms,
            },
            Err(status) => SealRoundHiddenResult::error(status),
        },
        || SealRoundHiddenResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_acknowledge_hidden(
    hidden: SealNativeToken,
) -> SealRoundHiddenAcknowledgeResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::acknowledge_hidden(RoundHiddenHandle::from_bytes(hidden.bytes)) {
            Ok(RoundHiddenOutcome::Reviewed(value)) => SealRoundHiddenAcknowledgeResult {
                status: SealNativeStatus::Ok,
                outcome: 1,
                review: token(value.review().bytes()),
                request_retire: token(value.request_retire().bytes()),
                terminal_cancel: token(value.terminal_cancel().bytes()),
                response: SealRoundResponseHandle::empty(),
                lifetime_kind: value.lifetime_kind(),
                remaining_ms: value.remaining_ms(),
            },
            Ok(RoundHiddenOutcome::ReviewedReplacement(value)) => {
                SealRoundHiddenAcknowledgeResult {
                    status: SealNativeStatus::Ok,
                    outcome: 3,
                    review: token(value.review().bytes()),
                    request_retire: token(value.request_retire().bytes()),
                    terminal_cancel: token(value.terminal_cancel().bytes()),
                    response: SealRoundResponseHandle::empty(),
                    lifetime_kind: value.lifetime_kind(),
                    remaining_ms: value.remaining_ms(),
                }
            }
            Ok(RoundHiddenOutcome::Replay(value)) => {
                let (display, acknowledgement) = value.response.parts();
                SealRoundHiddenAcknowledgeResult {
                    status: SealNativeStatus::Ok,
                    outcome: 2,
                    review: empty_token(),
                    request_retire: empty_token(),
                    terminal_cancel: empty_token(),
                    response: SealRoundResponseHandle {
                        display: token(display),
                        acknowledgement: token(acknowledgement),
                    },
                    lifetime_kind: value.lifetime_kind,
                    remaining_ms: value.remaining_ms,
                }
            }
            Err(status) => SealRoundHiddenAcknowledgeResult::error(status),
        },
        || SealRoundHiddenAcknowledgeResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_cancel_intake(scan: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            round_api::cancel_intake(RoundScanHandle::from_bytes(scan.bytes))
                .map_or_else(|e| e, |()| SealNativeStatus::Ok)
        },
        || SealNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_conceal_request(token_value: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            round_api::conceal_request(RoundRequestRetireToken::from_bytes(token_value.bytes))
                .map_or_else(|e| e, |()| SealNativeStatus::Ok)
        },
        || SealNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_terminal_cancel(token_value: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            round_api::terminal_cancel(RoundTerminalCancelToken::from_bytes(token_value.bytes))
                .map_or_else(|e| e, |()| SealNativeStatus::Ok)
        },
        || SealNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_round_review(review: SealNativeToken) -> SealRoundReviewResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let snapshot = match round_api::review(RoundReviewHandle::from_bytes(review.bytes)) {
                Ok(value) => value,
                Err(status) => return SealRoundReviewResult::error(status),
            };
            let source = snapshot.review_json();
            if source.is_empty() || source.len() > MAX_OUTPUT_BYTES {
                return SealRoundReviewResult::error(SealNativeStatus::ResponseLimit);
            }
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_REVIEW_COPY.with(|fault| fault.replace(false)) {
                return SealRoundReviewResult::error(SealNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return SealRoundReviewResult::error(SealNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            let binding = *snapshot.review_binding().as_bytes();
            let lifetime_kind = snapshot.lifetime_kind();
            let remaining_ms = snapshot.remaining_ms();
            drop(snapshot);
            SealRoundReviewResult {
                status: SealNativeStatus::Ok,
                review,
                review_binding: binding,
                review_json: crate::into_buffer(copied),
                lifetime_kind,
                remaining_ms,
            }
        },
        || SealRoundReviewResult::error(SealNativeStatus::Internal),
    )
}

/// # Safety
/// `observed_binding` must identify a valid, readable region that remains
/// unchanged for `observed_len` bytes during this call, with no concurrent
/// mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_round_approve(
    review: SealNativeToken,
    observed_binding: *const u8,
    observed_len: usize,
) -> SealRoundLeaseResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if observed_binding.is_null() || observed_len != 32 {
                return SealRoundLeaseResult::error(SealNativeStatus::InvalidInput);
            }
            // SAFETY: Exact bounds were checked, and the caller contract keeps
            // this region valid and unchanged without concurrent mutation.
            let observed = unsafe { std::slice::from_raw_parts(observed_binding, observed_len) };
            let Ok(observed) = <&[u8; 32]>::try_from(observed) else {
                return SealRoundLeaseResult::error(SealNativeStatus::InvalidInput);
            };
            match round_api::approve_observed(RoundReviewHandle::from_bytes(review.bytes), observed)
            {
                Ok(approved) => SealRoundLeaseResult {
                    status: SealNativeStatus::Ok,
                    lease: token(*approved.lease.as_bytes()),
                    lifetime_kind: approved.lifetime_kind,
                    remaining_ms: approved.remaining_ms,
                },
                Err(status) => SealRoundLeaseResult::error(status),
            }
        },
        || SealRoundLeaseResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_rollback(lease: SealNativeToken) -> SealNativeRollbackResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::rollback_authorization(RoundLease::from_bytes(lease.bytes)) {
            Ok((lifetime_kind, remaining_ms)) => SealNativeRollbackResult {
                status: SealNativeStatus::Ok,
                lifetime_kind,
                remaining_ms,
            },
            Err(status) => SealNativeRollbackResult::failure(status),
        },
        || SealNativeRollbackResult::failure(SealNativeStatus::Internal),
    )
}

/// # Safety
/// `protected_record` must identify a valid, readable region that remains
/// unchanged for `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_round_finish(
    lease: SealNativeToken,
    protected_record: *const u8,
    len: usize,
) -> SealRoundResponseResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if protected_record.is_null() || len != seal_core::native_vault::PAYLOAD_BYTES {
                return SealRoundResponseResult::error(SealNativeStatus::InvalidInput);
            }
            // SAFETY: Exact bounds were checked, and the caller contract keeps
            // this region valid and unchanged without concurrent mutation.
            let protected_record = unsafe { std::slice::from_raw_parts(protected_record, len) };
            match round_api::finish(RoundLease::from_bytes(lease.bytes), protected_record) {
                Ok(finished) => {
                    let (display, acknowledgement) = finished.response.parts();
                    SealRoundResponseResult {
                        status: SealNativeStatus::Ok,
                        response: SealRoundResponseHandle {
                            display: token(display),
                            acknowledgement: token(acknowledgement),
                        },
                        lifetime_kind: finished.lifetime_kind,
                        remaining_ms: finished.remaining_ms,
                    }
                }
                Err(status) => SealRoundResponseResult::error(status),
            }
        },
        || SealRoundResponseResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_redisplay(
    response: SealRoundResponseHandle,
) -> SealRoundDisplayResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let snapshot = match round_api::redisplay(response.into_typed()) {
                Ok(value) => value,
                Err(status) => return SealRoundDisplayResult::error(status),
            };
            let source = snapshot.display();
            let lifetime_kind = snapshot.lifetime_kind();
            let remaining_ms = snapshot.remaining_ms();
            if source.is_empty() || source.len() > MAX_OUTPUT_BYTES {
                return SealRoundDisplayResult::error(SealNativeStatus::ResponseLimit);
            }
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_RESPONSE_COPY.with(|fault| fault.replace(false)) {
                return SealRoundDisplayResult::error(SealNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return SealRoundDisplayResult::error(SealNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            drop(snapshot);
            SealRoundDisplayResult {
                status: SealNativeStatus::Ok,
                response_json: crate::into_buffer(copied),
                lifetime_kind,
                remaining_ms,
            }
        },
        || SealRoundDisplayResult::error(SealNativeStatus::Internal),
    )
}

fn delivery_state(value: RoundDeliveryState) -> u32 {
    match value {
        RoundDeliveryState::AwaitingExplicitAcknowledgement => 1,
        RoundDeliveryState::ContinuationEligible => 2,
        RoundDeliveryState::Completed => 3,
        RoundDeliveryState::DeliveryLost => 4,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_mark_delivery_lost(
    response: SealRoundResponseHandle,
) -> SealRoundDeliveryResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::mark_delivery_lost(response.into_typed()) {
            Ok(value) => SealRoundDeliveryResult {
                status: SealNativeStatus::Ok,
                delivery_state: delivery_state(value),
            },
            Err(status) => SealRoundDeliveryResult::error(status),
        },
        || SealRoundDeliveryResult::error(SealNativeStatus::Internal),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::qr_lifetime;
    use std::mem::{align_of, offset_of, size_of};

    #[test]
    fn closed_round_factory_uses_compiled_policy_and_finite_current_caps() {
        assert_eq!(CLOSED_ROUND_MEMBERS, 4);
        assert_eq!(closed_round_facts(), Some(512));
        assert_eq!(CLOSED_ROUND_SIGNATURES, 64);
        assert_eq!(CLOSED_ROUND_PREFIX_BYTES, 70 * 1024);
        assert_eq!(closed_round_member_review_bytes(), Some(328_656));
        assert_eq!(closed_round_aggregate_review_bytes(512), Some(343_651));
        assert_eq!(closed_round_review_bytes(512), Some(343_651));
        assert_eq!(CLOSED_ROUND_RESPONSE_ITEMS, 4);
        assert!(closed_round_limits().is_ok());

        let _guard = crate::global_c_abi_test_guard();
        let unavailable = seal_vault_round_scan_begin();
        assert_eq!(unavailable.status, SealNativeStatus::ViewingUnavailable);
        assert_eq!(unavailable.scan.bytes, [0; 32]);
        assert_eq!(unavailable.unique_fragments, 0);
        assert_eq!(unavailable.expected_fragments, 0);
        assert_eq!(unavailable.lifetime_kind, 0);
        assert_eq!(unavailable.remaining_ms, 0);
        assert_eq!(unavailable.frame_state, 0);

        let (existing, _) = round_api::intake_tests::abi_begin_and_fragments();
        assert_eq!(
            seal_round_cancel_intake(token_from_scan(existing.scan)),
            SealNativeStatus::Ok
        );
        let begun = seal_vault_round_scan_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_ne!(begun.scan.bytes, [0; 32]);
        assert_eq!(begun.unique_fragments, 0);
        assert_eq!(begun.expected_fragments, 0);
        assert_eq!(begun.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(begun.remaining_ms, 0);
        assert_eq!(begun.frame_state, 0);
        assert_eq!(seal_round_cancel_intake(begun.scan), SealNativeStatus::Ok);
    }

    #[test]
    fn result_layouts_are_fixed_and_failure_payloads_are_zero() {
        assert_eq!(align_of::<SealRoundScanResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundScanResult, status), 0);
        assert_eq!(offset_of!(SealRoundScanResult, scan), 4);
        assert_eq!(offset_of!(SealRoundScanResult, unique_fragments), 36);
        assert_eq!(offset_of!(SealRoundScanResult, expected_fragments), 40);
        assert_eq!(offset_of!(SealRoundScanResult, lifetime_kind), 44);
        assert_eq!(offset_of!(SealRoundScanResult, remaining_ms), 48);
        assert_eq!(offset_of!(SealRoundScanResult, frame_state), 52);
        assert_eq!(size_of::<SealRoundScanResult>(), 56);

        assert_eq!(align_of::<SealRoundScanStatusResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundScanStatusResult, status), 0);
        assert_eq!(offset_of!(SealRoundScanStatusResult, phase), 4);
        assert_eq!(offset_of!(SealRoundScanStatusResult, unique_fragments), 8);
        assert_eq!(
            offset_of!(SealRoundScanStatusResult, expected_fragments),
            12
        );
        assert_eq!(offset_of!(SealRoundScanStatusResult, lifetime_kind), 16);
        assert_eq!(offset_of!(SealRoundScanStatusResult, remaining_ms), 20);
        assert_eq!(size_of::<SealRoundScanStatusResult>(), 24);

        assert_eq!(align_of::<SealRoundHiddenResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundHiddenResult, status), 0);
        assert_eq!(offset_of!(SealRoundHiddenResult, hidden), 4);
        assert_eq!(offset_of!(SealRoundHiddenResult, lifetime_kind), 36);
        assert_eq!(offset_of!(SealRoundHiddenResult, remaining_ms), 40);
        assert_eq!(size_of::<SealRoundHiddenResult>(), 44);

        assert_eq!(
            align_of::<SealRoundHiddenAcknowledgeResult>(),
            align_of::<u32>()
        );
        assert_eq!(offset_of!(SealRoundHiddenAcknowledgeResult, status), 0);
        assert_eq!(offset_of!(SealRoundHiddenAcknowledgeResult, outcome), 4);
        assert_eq!(offset_of!(SealRoundHiddenAcknowledgeResult, review), 8);
        assert_eq!(
            offset_of!(SealRoundHiddenAcknowledgeResult, request_retire),
            40
        );
        assert_eq!(
            offset_of!(SealRoundHiddenAcknowledgeResult, terminal_cancel),
            72
        );
        assert_eq!(offset_of!(SealRoundHiddenAcknowledgeResult, response), 104);
        assert_eq!(
            offset_of!(SealRoundHiddenAcknowledgeResult, lifetime_kind),
            168
        );
        assert_eq!(
            offset_of!(SealRoundHiddenAcknowledgeResult, remaining_ms),
            172
        );
        assert_eq!(size_of::<SealRoundHiddenAcknowledgeResult>(), 176);

        assert_eq!(align_of::<SealRoundReviewResult>(), align_of::<usize>());
        assert_eq!(offset_of!(SealRoundReviewResult, status), 0);
        assert_eq!(offset_of!(SealRoundReviewResult, review), 4);
        assert_eq!(offset_of!(SealRoundReviewResult, review_binding), 36);
        assert_eq!(size_of::<SealRoundReviewResult>(), 96);
        assert_eq!(offset_of!(SealRoundReviewResult, review_json), 72);
        assert_eq!(offset_of!(SealRoundReviewResult, lifetime_kind), 88);
        assert_eq!(offset_of!(SealRoundReviewResult, remaining_ms), 92);

        assert_eq!(align_of::<SealRoundLeaseResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundLeaseResult, status), 0);
        assert_eq!(offset_of!(SealRoundLeaseResult, lease), 4);
        assert_eq!(offset_of!(SealRoundLeaseResult, lifetime_kind), 36);
        assert_eq!(offset_of!(SealRoundLeaseResult, remaining_ms), 40);
        assert_eq!(size_of::<SealRoundLeaseResult>(), 44);
        assert_eq!(align_of::<SealRoundResponseHandle>(), 1);
        assert_eq!(offset_of!(SealRoundResponseHandle, display), 0);
        assert_eq!(offset_of!(SealRoundResponseHandle, acknowledgement), 32);
        assert_eq!(size_of::<SealRoundResponseHandle>(), 64);
        assert_eq!(align_of::<SealRoundResponseResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundResponseResult, status), 0);
        assert_eq!(offset_of!(SealRoundResponseResult, response), 4);
        assert_eq!(offset_of!(SealRoundResponseResult, lifetime_kind), 68);
        assert_eq!(offset_of!(SealRoundResponseResult, remaining_ms), 72);
        assert_eq!(size_of::<SealRoundResponseResult>(), 76);
        assert_eq!(align_of::<SealRoundDisplayResult>(), align_of::<usize>());
        assert_eq!(offset_of!(SealRoundDisplayResult, status), 0);
        assert_eq!(offset_of!(SealRoundDisplayResult, response_json), 8);
        assert_eq!(offset_of!(SealRoundDisplayResult, lifetime_kind), 24);
        assert_eq!(offset_of!(SealRoundDisplayResult, remaining_ms), 28);
        assert_eq!(size_of::<SealRoundDisplayResult>(), 32);
        assert_eq!(align_of::<SealRoundDeliveryResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundDeliveryResult, status), 0);
        assert_eq!(offset_of!(SealRoundDeliveryResult, delivery_state), 4);
        assert_eq!(size_of::<SealRoundDeliveryResult>(), 8);

        let scan = SealRoundScanResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(scan.scan.bytes, [0; 32]);
        assert_eq!(scan.unique_fragments, 0);
        assert_eq!(scan.expected_fragments, 0);
        assert_eq!(scan.lifetime_kind, 0);
        assert_eq!(scan.remaining_ms, 0);
        assert_eq!(scan.frame_state, 0);
        let status = SealRoundScanStatusResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(status.phase, 0);
        assert_eq!(status.unique_fragments, 0);
        assert_eq!(status.expected_fragments, 0);
        assert_eq!(status.lifetime_kind, 0);
        assert_eq!(status.remaining_ms, 0);
        let hidden = SealRoundHiddenResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(hidden.hidden.bytes, [0; 32]);
        assert_eq!(hidden.lifetime_kind, 0);
        assert_eq!(hidden.remaining_ms, 0);
        let begin = SealRoundHiddenAcknowledgeResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(begin.outcome, 0);
        assert_eq!(begin.review.bytes, [0; 32]);
        assert_eq!(begin.request_retire.bytes, [0; 32]);
        assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
        assert_eq!(begin.response.display.bytes, [0; 32]);
        assert_eq!(begin.response.acknowledgement.bytes, [0; 32]);
        assert_eq!(begin.lifetime_kind, 0);
        assert_eq!(begin.remaining_ms, 0);
        let review = SealRoundReviewResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(review.review.bytes, [0; 32]);
        assert_eq!(review.review_binding, [0; 32]);
        assert!(review.review_json.data.is_null());
        assert_eq!(review.review_json.len, 0);
        assert_eq!(review.lifetime_kind, 0);
        assert_eq!(review.remaining_ms, 0);
        let lease = SealRoundLeaseResult::error(SealNativeStatus::InvalidInput);
        assert_eq!(lease.lease.bytes, [0; 32]);
        assert_eq!(lease.lifetime_kind, 0);
        assert_eq!(lease.remaining_ms, 0);
        let response = SealRoundResponseResult::error(SealNativeStatus::InvalidInput);
        assert_eq!(response.response.display.bytes, [0; 32]);
        assert_eq!(response.response.acknowledgement.bytes, [0; 32]);
        assert_eq!(response.lifetime_kind, 0);
        assert_eq!(response.remaining_ms, 0);
        let display = SealRoundDisplayResult::error(SealNativeStatus::InvalidInput);
        assert!(display.response_json.data.is_null());
        assert_eq!(display.response_json.len, 0);
        assert_eq!(display.lifetime_kind, 0);
        assert_eq!(display.remaining_ms, 0);
        let delivery = SealRoundDeliveryResult::error(SealNativeStatus::InvalidInput);
        assert_eq!(delivery.delivery_state, 0);
    }

    #[test]
    fn public_header_matches_all_round_result_fields_and_prototypes() {
        let compact = include_str!("../include/seal_mobile.h")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        for declaration in [
            "typedef struct SealRoundScanResult { uint32_t status; SealNativeToken scan; uint32_t unique_fragments; uint32_t expected_fragments; uint32_t lifetime_kind; uint32_t remaining_ms; uint32_t frame_state; /* 0 ordinary begin, 1 incomplete, 2 duplicate, 3 request ready, 4 final replay-or-replacement begin */ } SealRoundScanResult;",
            "typedef struct SealRoundScanStatusResult { uint32_t status; uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */ uint32_t unique_fragments; uint32_t expected_fragments; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundScanStatusResult;",
            "typedef struct SealRoundHiddenResult { uint32_t status; SealNativeToken hidden; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundHiddenResult;",
            "typedef struct SealRoundHiddenAcknowledgeResult { uint32_t status; uint32_t outcome; /* 1 reviewed, 2 replay, 3 reviewed replacement */ SealNativeToken review; SealNativeToken request_retire; SealNativeToken terminal_cancel; SealRoundResponseHandle response; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundHiddenAcknowledgeResult;",
            "typedef struct SealRoundReviewResult { uint32_t status; SealNativeToken review; uint8_t review_binding[32]; SealMobileBuffer review_json; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundReviewResult;",
            "typedef struct SealRoundLeaseResult { uint32_t status; SealNativeToken lease; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundLeaseResult;",
            "typedef struct SealRoundResponseHandle { SealNativeToken display; SealNativeToken acknowledgement; } SealRoundResponseHandle;",
            "typedef struct SealRoundResponseResult { uint32_t status; SealRoundResponseHandle response; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundResponseResult;",
            "typedef struct SealRoundDisplayResult { uint32_t status; SealMobileBuffer response_json; uint32_t lifetime_kind; uint32_t remaining_ms; } SealRoundDisplayResult;",
            "typedef struct SealRoundDeliveryResult { uint32_t status; uint32_t delivery_state; /* 4 lost */ } SealRoundDeliveryResult;",
            "SealRoundScanResult seal_vault_round_scan_begin(void);",
            "SealRoundScanResult seal_round_scan_frame(SealNativeToken scan, const uint8_t *fragment, size_t len);",
            "SealRoundScanStatusResult seal_round_scan_status(SealNativeToken scan);",
            "SealRoundHiddenResult seal_round_camera_stopped(SealNativeToken scan);",
            "SealRoundHiddenAcknowledgeResult seal_round_acknowledge_hidden(SealNativeToken hidden);",
            "uint32_t seal_round_cancel_intake(SealNativeToken scan);",
            "SealRoundReviewResult seal_vault_round_review(SealNativeToken review);",
            "SealRoundLeaseResult seal_round_approve(SealNativeToken review, const uint8_t *observed_binding, size_t observed_len);",
            "SealRoundResponseResult seal_vault_round_finish(SealNativeToken lease, const uint8_t *protected_record, size_t len);",
            "SealRoundDisplayResult seal_round_redisplay(SealRoundResponseHandle response);",
            "SealRoundDeliveryResult seal_round_mark_delivery_lost(SealRoundResponseHandle response);",
            "uint32_t seal_round_conceal_request(SealNativeToken request_retire);",
            "uint32_t seal_round_terminal_cancel(SealNativeToken terminal_cancel);",
        ] {
            assert!(
                compact.contains(declaration),
                "missing header declaration: {declaration}"
            );
        }
    }

    fn token_from_scan(scan: round_api::RoundScanHandle) -> SealNativeToken {
        token(scan.bytes())
    }

    fn c_begin_to_review(nonfinal: bool) -> (SealRoundHiddenAcknowledgeResult, Vec<u8>) {
        let (begun, fragments, record) = if nonfinal {
            round_api::intake_tests::abi_begin_nonfinal_fragments_and_record()
        } else {
            round_api::intake_tests::abi_begin_fragments_and_record()
        };
        let scan = token_from_scan(begun.scan);
        for fragment in fragments {
            // SAFETY: the owned string is readable for this call.
            let _ = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
        }
        let hidden = seal_round_camera_stopped(scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        let begun = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_eq!(begun.outcome, 1);
        (begun, record)
    }

    #[test]
    fn c_round_intake_copies_review_and_keeps_retirement_capabilities_distinct() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        let collecting = seal_round_scan_status(scan);
        assert_eq!(collecting.status, SealNativeStatus::Ok);
        assert_eq!(collecting.phase, 1);
        assert_eq!(
            (collecting.unique_fragments, collecting.expected_fragments),
            (0, 0)
        );
        let wrong_phase = seal_round_acknowledge_hidden(scan);
        assert_eq!(wrong_phase.status, SealNativeStatus::Pending);
        assert_eq!(wrong_phase.review.bytes, [0; 32]);
        for (index, fragment) in fragments.iter().enumerate() {
            // SAFETY: the string remains readable for this call.
            let result = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
            if index + 1 == fragments.len() {
                assert_eq!(result.status, SealNativeStatus::Ok);
                assert_eq!(result.frame_state, FRAME_READY);
            } else {
                assert_eq!(result.status, SealNativeStatus::Pending);
                assert_eq!(result.frame_state, FRAME_INCOMPLETE);
            }
            assert!(result.unique_fragments > 0);
            assert!(result.expected_fragments > 0);
            if index == 0 && fragments.len() > 1 {
                // SAFETY: the string remains readable for this call.
                let duplicate =
                    unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
                assert_eq!(duplicate.status, SealNativeStatus::Pending);
                assert_eq!(duplicate.frame_state, FRAME_DUPLICATE);
                assert_eq!(duplicate.unique_fragments, result.unique_fragments);
            }
        }
        let decoded = seal_round_scan_status(scan);
        assert_eq!(decoded.status, SealNativeStatus::Ok);
        assert_eq!(decoded.phase, 3);
        let hidden = seal_round_camera_stopped(scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        assert_eq!(hidden.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(hidden.remaining_ms, 0);
        let begun = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_ne!(begun.request_retire.bytes, begun.terminal_cancel.bytes);
        assert_eq!(begun.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(begun.remaining_ms, 0);

        let copied = seal_vault_round_review(begun.review);
        assert_eq!(copied.status, SealNativeStatus::Ok);
        assert!(!copied.review_json.data.is_null());
        assert!(copied.review_json.len > 0);
        assert_ne!(copied.review_binding, [0; 32]);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(copied.review_json) };

        assert_eq!(
            seal_round_terminal_cancel(begun.request_retire),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_round_conceal_request(begun.terminal_cancel),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_round_terminal_cancel(begun.terminal_cancel),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_review_copy_failure_is_empty_and_retryable() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        for fragment in &fragments {
            // SAFETY: the string remains readable for this call.
            let _ = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
        }
        let hidden = seal_round_camera_stopped(scan);
        let begun = seal_round_acknowledge_hidden(hidden.hidden);
        FAIL_REVIEW_COPY.with(|fault| fault.set(true));
        let failed = seal_vault_round_review(begun.review);
        assert_eq!(failed.status, SealNativeStatus::ResourceLimit);
        assert!(failed.review_json.data.is_null());
        assert_eq!(failed.review_json.len, 0);
        assert_eq!(failed.review_binding, [0; 32]);

        let retried = seal_vault_round_review(begun.review);
        assert_eq!(retried.status, SealNativeStatus::Ok);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(retried.review_json) };
        assert_eq!(
            seal_round_conceal_request(begun.request_retire),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_frame_rejects_pointer_length_and_utf8_before_codec_with_zero_payload() {
        let bad = [0xff];
        for result in [
            // SAFETY: null is rejected before dereference.
            unsafe { seal_round_scan_frame(empty_token(), std::ptr::null(), 1) },
            // SAFETY: non-null region is readable and zero is rejected before slicing.
            unsafe { seal_round_scan_frame(empty_token(), bad.as_ptr(), 0) },
            // SAFETY: the length cap is rejected before dereference.
            unsafe {
                seal_round_scan_frame(empty_token(), bad.as_ptr(), MAX_UR_FRAGMENT_BYTES + 1)
            },
            // SAFETY: the one-byte region is readable; UTF-8 validation rejects it.
            unsafe { seal_round_scan_frame(empty_token(), bad.as_ptr(), 1) },
        ] {
            assert_eq!(result.status, SealNativeStatus::InvalidInput);
            assert_eq!(result.scan.bytes, [0; 32]);
            assert_eq!(result.unique_fragments, 0);
            assert_eq!(result.expected_fragments, 0);
            assert_eq!(result.remaining_ms, 0);
            assert_eq!(result.frame_state, 0);
        }
    }

    #[test]
    fn c_round_status_expiry_retires_exact_intake_and_zeros_payload() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
        round_api::intake_tests::abi_expire_collecting(begun.scan);
        let expired = seal_round_scan_status(token_from_scan(begun.scan));
        assert_eq!(expired.status, SealNativeStatus::Expired);
        assert_eq!(expired.phase, 0);
        assert_eq!(expired.unique_fragments, 0);
        assert_eq!(expired.expected_fragments, 0);
        assert_eq!(expired.remaining_ms, 0);
    }

    #[test]
    fn c_round_cancel_is_exact_and_stale_status_outputs_are_zero() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        let mut foreign = scan;
        foreign.bytes[0] ^= 1;
        assert_eq!(
            seal_round_cancel_intake(foreign),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(seal_round_scan_status(scan).status, SealNativeStatus::Ok);
        assert_eq!(seal_round_cancel_intake(scan), SealNativeStatus::Ok);

        let stale = seal_round_scan_status(scan);
        assert_eq!(stale.status, SealNativeStatus::InvalidHandle);
        assert_eq!(stale.phase, 0);
        assert_eq!(stale.unique_fragments, 0);
        assert_eq!(stale.expected_fragments, 0);
        assert_eq!(stale.remaining_ms, 0);
    }

    #[test]
    fn c_failed_hidden_and_begin_exports_zero_every_payload_field() {
        let _guard = crate::global_c_abi_test_guard();
        let hidden = seal_round_camera_stopped(empty_token());
        assert_eq!(hidden.status, SealNativeStatus::InvalidHandle);
        assert_eq!(hidden.hidden.bytes, [0; 32]);
        assert_eq!(hidden.remaining_ms, 0);

        let begin = seal_round_acknowledge_hidden(empty_token());
        assert_eq!(begin.status, SealNativeStatus::ViewingUnavailable);
        assert_eq!(begin.review.bytes, [0; 32]);
        assert_eq!(begin.request_retire.bytes, [0; 32]);
        assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
        assert_eq!(begin.remaining_ms, 0);
    }

    #[test]
    fn c_scan_status_maps_all_five_native_phases_with_committed_progress() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        assert!(fragments.len() > 1);
        let scan = token_from_scan(begun.scan);
        let collecting = seal_round_scan_status(scan);
        assert_eq!(collecting.phase, 1);
        assert_eq!(
            (collecting.unique_fragments, collecting.expected_fragments),
            (0, 0)
        );

        round_api::intake_tests::abi_arm_receive_pause();
        let first = fragments[0].clone();
        let receiving_worker = std::thread::spawn(move || {
            // SAFETY: the thread-owned string remains readable for this call.
            unsafe { seal_round_scan_frame(scan, first.as_ptr(), first.len()) }
        });
        round_api::intake_tests::abi_wait_receive_pause();
        let receiving = seal_round_scan_status(scan);
        assert_eq!(receiving.phase, 2);
        assert_eq!(
            (receiving.unique_fragments, receiving.expected_fragments),
            (0, 0)
        );
        round_api::intake_tests::abi_release_receive_pause();
        let first = receiving_worker.join().unwrap();
        assert_eq!(first.status, SealNativeStatus::Pending);

        for fragment in &fragments[1..] {
            // SAFETY: the borrowed string remains readable for this call.
            let _ = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
        }
        let decoded = seal_round_scan_status(scan);
        assert_eq!(decoded.phase, 3);
        assert!(decoded.unique_fragments > 1);
        assert!(decoded.expected_fragments > 1);

        let hidden = seal_round_camera_stopped(scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        let awaiting_ack = seal_round_scan_status(scan);
        assert_eq!(awaiting_ack.phase, 4);
        assert_eq!(awaiting_ack.unique_fragments, decoded.unique_fragments);
        assert_eq!(awaiting_ack.expected_fragments, decoded.expected_fragments);

        round_api::intake_tests::abi_arm_prepare_pause();
        let hidden_token = hidden.hidden;
        let preparing_worker =
            std::thread::spawn(move || seal_round_acknowledge_hidden(hidden_token));
        round_api::intake_tests::abi_wait_prepare_pause();
        let preparing = seal_round_scan_status(scan);
        assert_eq!(preparing.phase, 5);
        assert_eq!(preparing.unique_fragments, decoded.unique_fragments);
        assert_eq!(preparing.expected_fragments, decoded.expected_fragments);
        round_api::intake_tests::abi_release_prepare_pause();
        let begin = preparing_worker.join().unwrap();
        assert_eq!(begin.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_round_terminal_cancel(begin.terminal_cancel),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_approval_finish_redisplay_and_final_ack_are_exact_and_retryable() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, record) = c_begin_to_review(false);
        let reviewed = seal_vault_round_review(begun.review);
        assert_eq!(reviewed.status, SealNativeStatus::Ok);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(reviewed.review_json) };

        let null = unsafe { seal_round_approve(begun.review, std::ptr::null(), 32) };
        assert_eq!(null.status, SealNativeStatus::InvalidInput);
        assert_eq!(null.lease.bytes, [0; 32]);
        assert_eq!(null.remaining_ms, 0);
        let short =
            unsafe { seal_round_approve(begun.review, reviewed.review_binding.as_ptr(), 31) };
        assert_eq!(short.status, SealNativeStatus::InvalidInput);
        assert_eq!(short.remaining_ms, 0);
        let long =
            unsafe { seal_round_approve(begun.review, reviewed.review_binding.as_ptr(), 33) };
        assert_eq!(long.status, SealNativeStatus::InvalidInput);
        assert_eq!(long.remaining_ms, 0);
        let mut wrong_binding = reviewed.review_binding;
        wrong_binding[0] ^= 1;
        let wrong = unsafe { seal_round_approve(begun.review, wrong_binding.as_ptr(), 32) };
        assert_eq!(wrong.status, SealNativeStatus::BindingMismatch);
        assert_eq!(wrong.lease.bytes, [0; 32]);
        assert_eq!(wrong.remaining_ms, 0);
        let approved =
            unsafe { seal_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32) };
        assert_eq!(approved.status, SealNativeStatus::Ok);
        assert_ne!(approved.lease.bytes, [0; 32]);
        assert_eq!(reviewed.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(reviewed.remaining_ms, 0);
        assert_eq!(approved.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
        assert!(approved.remaining_ms > 0);

        let invalid_record =
            unsafe { seal_vault_round_finish(approved.lease, record.as_ptr(), record.len() - 1) };
        assert_eq!(invalid_record.status, SealNativeStatus::InvalidInput);
        assert_eq!(invalid_record.response.display.bytes, [0; 32]);
        assert_eq!(invalid_record.remaining_ms, 0);
        let null_record = unsafe {
            seal_vault_round_finish(
                approved.lease,
                std::ptr::null(),
                seal_core::native_vault::PAYLOAD_BYTES,
            )
        };
        assert_eq!(null_record.status, SealNativeStatus::InvalidInput);
        assert_eq!(null_record.remaining_ms, 0);
        let oversized = [0u8; seal_core::native_vault::PAYLOAD_BYTES + 1];
        let long_record =
            unsafe { seal_vault_round_finish(approved.lease, oversized.as_ptr(), oversized.len()) };
        assert_eq!(long_record.status, SealNativeStatus::InvalidInput);
        assert_eq!(long_record.remaining_ms, 0);
        let finished =
            unsafe { seal_vault_round_finish(approved.lease, record.as_ptr(), record.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        assert_ne!(finished.response.display.bytes, [0; 32]);
        assert_ne!(finished.response.acknowledgement.bytes, [0; 32]);
        assert_eq!(finished.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(finished.remaining_ms, 0);
        assert_ne!(
            finished.response.display.bytes,
            finished.response.acknowledgement.bytes
        );

        let swapped = SealRoundResponseHandle {
            display: finished.response.acknowledgement,
            acknowledgement: finished.response.display,
        };
        let swapped_display = seal_round_redisplay(swapped);
        assert_eq!(swapped_display.status, SealNativeStatus::InvalidHandle);
        assert!(swapped_display.response_json.data.is_null());
        assert_eq!(swapped_display.response_json.len, 0);
        assert_eq!(swapped_display.remaining_ms, 0);
        let swapped_lost = seal_round_mark_delivery_lost(swapped);
        assert_eq!(swapped_lost.status, SealNativeStatus::InvalidHandle);
        assert_eq!(swapped_lost.delivery_state, 0);

        FAIL_RESPONSE_COPY.with(|fault| fault.set(true));
        let failed_copy = seal_round_redisplay(finished.response);
        assert_eq!(failed_copy.status, SealNativeStatus::ResourceLimit);
        assert!(failed_copy.response_json.data.is_null());
        assert_eq!(failed_copy.remaining_ms, 0);
        let displayed = seal_round_redisplay(finished.response);
        assert_eq!(displayed.status, SealNativeStatus::Ok);
        assert!(!displayed.response_json.data.is_null());
        assert!(displayed.response_json.len > 0);
        assert_eq!(displayed.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(displayed.remaining_ms, 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(displayed.response_json) };
    }

    #[test]
    fn c_round_product_done_retains_the_exact_response_for_replay_intake() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments, record) =
            round_api::intake_tests::abi_begin_app_fragments_and_record();
        assert_eq!(fragments.len(), 9);
        let scan = token_from_scan(begun.scan);
        feed_next_request(scan, &fragments);
        let hidden = seal_round_camera_stopped(scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        let reviewed = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(reviewed.status, SealNativeStatus::Ok);
        assert_eq!(reviewed.outcome, 1);
        let projected = seal_vault_round_review(reviewed.review);
        assert_eq!(projected.status, SealNativeStatus::Ok);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(projected.review_json) };
        let approved =
            unsafe { seal_round_approve(reviewed.review, projected.review_binding.as_ptr(), 32) };
        assert_eq!(approved.status, SealNativeStatus::Ok);
        let finished =
            unsafe { seal_vault_round_finish(approved.lease, record.as_ptr(), record.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        let displayed = seal_round_redisplay(finished.response);
        assert_eq!(displayed.status, SealNativeStatus::Ok);
        // Product Done hides its copied display bytes without changing native
        // delivery state; the exact request must remain replayable.
        unsafe { crate::seal_mobile_free(displayed.response_json) };

        let replay = seal_vault_round_scan_begin();
        assert_eq!(replay.status, SealNativeStatus::Ok);
        assert_eq!(replay.frame_state, 4);
        let replay_scan = replay.scan;
        for (index, fragment) in fragments.iter().enumerate() {
            // SAFETY: each borrowed string remains readable for this call.
            let result =
                unsafe { seal_round_scan_frame(replay_scan, fragment.as_ptr(), fragment.len()) };
            assert_eq!(
                result.status,
                if index + 1 == fragments.len() {
                    SealNativeStatus::Ok
                } else {
                    SealNativeStatus::Pending
                },
                "replay fragment {} of {}",
                index + 1,
                fragments.len(),
            );
        }
        let hidden = seal_round_camera_stopped(replay_scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        let replayed = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(replayed.status, SealNativeStatus::Ok);
        assert_eq!(replayed.outcome, 2);
        assert_eq!(
            replayed.response.display.bytes,
            finished.response.display.bytes
        );
        assert_eq!(
            replayed.response.acknowledgement.bytes,
            finished.response.acknowledgement.bytes,
        );
        assert_eq!(
            seal_round_terminal_cancel(reviewed.terminal_cancel),
            SealNativeStatus::Ok,
        );
    }

    #[test]
    fn c_round_owned_transparent_continuation_finishes_both_app_rounds() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, [first_fragments, second_fragments], record) =
            round_api::intake_tests::abi_begin_app_owned_transparent_rounds_and_record();
        assert_eq!((first_fragments.len(), second_fragments.len()), (10, 3));

        let first_scan = token_from_scan(begun.scan);
        feed_next_request(first_scan, &first_fragments);
        let first_hidden = seal_round_camera_stopped(first_scan);
        assert_eq!(first_hidden.status, SealNativeStatus::Ok);
        let first = seal_round_acknowledge_hidden(first_hidden.hidden);
        assert_eq!(first.status, SealNativeStatus::Ok);
        assert_eq!(first.outcome, 1);
        let first_review = seal_vault_round_review(first.review);
        assert_eq!(first_review.status, SealNativeStatus::Ok);
        assert!(!first_review.review_json.data.is_null());
        assert!(first_review.review_json.len > 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(first_review.review_json) };
        let first_approved =
            unsafe { seal_round_approve(first.review, first_review.review_binding.as_ptr(), 32) };
        assert_eq!(first_approved.status, SealNativeStatus::Ok);
        let first_finished =
            unsafe { seal_vault_round_finish(first_approved.lease, record.as_ptr(), record.len()) };
        assert_eq!(first_finished.status, SealNativeStatus::Ok);
        let first_display = seal_round_redisplay(first_finished.response);
        assert_eq!(first_display.status, SealNativeStatus::Ok);
        // Product Done releases only the copied display bytes.
        unsafe { crate::seal_mobile_free(first_display.response_json) };

        let second_begin = seal_vault_round_scan_begin();
        assert_eq!(second_begin.status, SealNativeStatus::Ok);
        assert_eq!(second_begin.frame_state, 0);
        let second_scan = second_begin.scan;
        feed_next_request(second_scan, &second_fragments);
        let second_hidden = seal_round_camera_stopped(second_scan);
        assert_eq!(second_hidden.status, SealNativeStatus::Ok);
        let second = seal_round_acknowledge_hidden(second_hidden.hidden);
        assert_eq!(second.status, SealNativeStatus::Ok);
        assert_eq!(second.outcome, 1);
        assert_eq!(second.terminal_cancel.bytes, first.terminal_cancel.bytes);
        let second_review = seal_vault_round_review(second.review);
        assert_eq!(second_review.status, SealNativeStatus::Ok);
        assert!(!second_review.review_json.data.is_null());
        assert!(second_review.review_json.len > 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(second_review.review_json) };
        let second_approved =
            unsafe { seal_round_approve(second.review, second_review.review_binding.as_ptr(), 32) };
        assert_eq!(second_approved.status, SealNativeStatus::Ok);
        let second_finished = unsafe {
            seal_vault_round_finish(second_approved.lease, record.as_ptr(), record.len())
        };
        assert_eq!(second_finished.status, SealNativeStatus::Ok);
        let second_display = seal_round_redisplay(second_finished.response);
        assert_eq!(second_display.status, SealNativeStatus::Ok);
        assert!(!second_display.response_json.data.is_null());
        assert!(second_display.response_json.len > 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(second_display.response_json) };
        assert_eq!(
            seal_round_terminal_cancel(second.terminal_cancel),
            SealNativeStatus::Ok,
        );
    }

    #[test]
    fn c_round_redisplay_worker_blocks_loss_retirement_until_exact_drain() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, record) = c_begin_to_review(false);
        let reviewed = seal_vault_round_review(begun.review);
        unsafe { crate::seal_mobile_free(reviewed.review_json) };
        let approved =
            unsafe { seal_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32) };
        let finished =
            unsafe { seal_vault_round_finish(approved.lease, record.as_ptr(), record.len()) };
        round_api::intake_tests::abi_arm_redisplay_pause();
        let response = finished.response;
        let redisplay = std::thread::spawn(move || {
            let value = seal_round_redisplay(response);
            let result = (
                value.status,
                value.response_json.data.is_null(),
                value.response_json.len,
            );
            if !value.response_json.data.is_null() {
                // SAFETY: this thread owns the exact returned allocation.
                unsafe { crate::seal_mobile_free(value.response_json) };
            }
            result
        });
        round_api::intake_tests::abi_wait_redisplay_pause();
        let pending = seal_round_mark_delivery_lost(finished.response);
        assert_eq!(pending.status, SealNativeStatus::Pending);
        assert_eq!(pending.delivery_state, 0);
        round_api::intake_tests::abi_release_redisplay_pause();
        let (stale_status, stale_null, stale_len) = redisplay.join().unwrap();
        assert_ne!(stale_status, SealNativeStatus::Ok);
        assert!(stale_null);
        assert_eq!(stale_len, 0);
        let lost = seal_round_mark_delivery_lost(finished.response);
        assert_eq!(lost.status, SealNativeStatus::Ok);
        assert_eq!(lost.delivery_state, 4);
        assert_eq!(
            seal_round_terminal_cancel(begun.terminal_cancel),
            SealNativeStatus::Ok
        );
    }
    fn feed_next_request(scan: SealNativeToken, fragments: &[String]) {
        for fragment in fragments {
            // SAFETY: each owned string is readable for this call.
            let result = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
            assert!(matches!(
                result.status,
                SealNativeStatus::Ok | SealNativeStatus::Pending
            ));
        }
    }

    #[test]
    fn next_request_c_hidden_result_discriminates_replay_and_promotion() {
        let _guard = crate::global_c_abi_test_guard();
        let (staged, fragments, old_response, old_terminal) =
            round_api::intake_tests::abi_next_request_successor();
        let scan = token_from_scan(staged.scan);
        feed_next_request(scan, &fragments);
        let hidden = seal_round_camera_stopped(scan);
        let promoted = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(promoted.status, SealNativeStatus::Ok);
        assert_eq!(promoted.outcome, 1);
        assert_ne!(promoted.review.bytes, [0; 32]);
        assert_ne!(promoted.request_retire.bytes, [0; 32]);
        assert_ne!(promoted.terminal_cancel.bytes, [0; 32]);
        assert_eq!(promoted.terminal_cancel.bytes, old_terminal.bytes());
        assert_eq!(promoted.response.display.bytes, [0; 32]);
        assert_eq!(promoted.response.acknowledgement.bytes, [0; 32]);
        assert_eq!(promoted.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(promoted.remaining_ms, 0);
        assert_ne!(
            seal_round_redisplay(SealRoundResponseHandle {
                display: token(old_response.parts().0),
                acknowledgement: token(old_response.parts().1),
            })
            .status,
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_round_terminal_cancel(promoted.terminal_cancel),
            SealNativeStatus::Ok
        );

        let (staged, fragments, old_response, old_terminal) =
            round_api::intake_tests::abi_next_request_replacement();
        let scan = token_from_scan(staged.scan);
        feed_next_request(scan, &fragments);
        let hidden = seal_round_camera_stopped(scan);
        let replacement = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(replacement.status, SealNativeStatus::Ok);
        assert_eq!(replacement.outcome, 3);
        assert_ne!(replacement.terminal_cancel.bytes, old_terminal.bytes());
        assert_ne!(
            seal_round_redisplay(SealRoundResponseHandle {
                display: token(old_response.parts().0),
                acknowledgement: token(old_response.parts().1),
            })
            .status,
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_round_terminal_cancel(replacement.terminal_cancel),
            SealNativeStatus::Ok
        );

        let (staged, fragments, response, terminal) =
            round_api::intake_tests::abi_next_request_replay();
        let scan = token_from_scan(staged.scan);
        feed_next_request(scan, &fragments);
        let hidden = seal_round_camera_stopped(scan);
        let replayed = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(replayed.status, SealNativeStatus::Ok);
        assert_eq!(replayed.outcome, 2);
        assert_eq!(replayed.review.bytes, [0; 32]);
        assert_eq!(replayed.request_retire.bytes, [0; 32]);
        assert_eq!(replayed.terminal_cancel.bytes, [0; 32]);
        let (display, acknowledgement) = response.parts();
        assert_eq!(replayed.response.display.bytes, display);
        assert_eq!(replayed.response.acknowledgement.bytes, acknowledgement);
        assert_eq!(replayed.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(replayed.remaining_ms, 0);
        assert_eq!(
            seal_round_terminal_cancel(token(terminal.bytes())),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn next_request_c_errors_zero_replay_and_review_payloads() {
        let _guard = crate::global_c_abi_test_guard();
        let result = seal_round_acknowledge_hidden(empty_token());
        assert_ne!(result.status, SealNativeStatus::Ok);
        assert_eq!(result.outcome, 0);
        assert_eq!(result.review.bytes, [0; 32]);
        assert_eq!(result.request_retire.bytes, [0; 32]);
        assert_eq!(result.terminal_cancel.bytes, [0; 32]);
        assert_eq!(result.response.display.bytes, [0; 32]);
        assert_eq!(result.response.acknowledgement.bytes, [0; 32]);
        assert_eq!(result.remaining_ms, 0);
    }
}
