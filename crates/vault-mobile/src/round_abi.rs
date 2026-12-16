//! Closed C adapter for the native signing-round owner.

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    sync::Mutex,
};

#[cfg(test)]
use std::cell::Cell;

use vault_core::signing_round_verification::SigningRoundLimits;
use vault_protocol::MAX_UR_FRAGMENT_BYTES;
use zeroize::Zeroizing;

use crate::{
    MAX_OUTPUT_BYTES, OWNER, SessionOwner, VaultMobileBuffer,
    native_api::{VaultNativeStatus, VaultNativeToken},
    round_api::{
        self, RoundDeliveryState, RoundHiddenHandle, RoundHiddenOutcome, RoundLease,
        RoundRequestRetireToken, RoundResponseHandle, RoundReviewHandle, RoundScanFrameResult,
        RoundScanFrameStatus, RoundScanHandle, RoundScanPhase, RoundTerminalCancelToken,
    },
    viewing_api,
};

const FRAME_INCOMPLETE: u32 = 1;
const FRAME_DUPLICATE: u32 = 2;
const FRAME_READY: u32 = 3;

#[cfg(test)]
#[path = "round_abi/prepared_tests.rs"]
mod prepared_tests;

#[cfg(any(target_os = "android", test))]
pub(super) mod prepared_packets;

pub(super) fn closed_round_limits() -> Result<SigningRoundLimits, VaultNativeStatus> {
    SigningRoundLimits::for_signing_request().map_err(|_| VaultNativeStatus::Internal)
}

#[cfg(test)]
thread_local! {
    static FAIL_REVIEW_COPY: Cell<bool> = const { Cell::new(false) };
    static FAIL_RESPONSE_COPY: Cell<bool> = const { Cell::new(false) };
}

#[repr(C)]
pub struct VaultRoundScanResult {
    pub status: VaultNativeStatus,
    pub scan: VaultNativeToken,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub frame_state: u32,
}

#[repr(C)]
pub struct VaultRoundScanStatusResult {
    pub status: VaultNativeStatus,
    pub phase: u32,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
}

#[repr(C)]
pub struct VaultRoundHiddenResult {
    pub status: VaultNativeStatus,
    pub hidden: VaultNativeToken,
}

#[repr(C)]
pub struct VaultRoundHiddenAcknowledgeResult {
    pub status: VaultNativeStatus,
    pub outcome: u32,
    pub review: VaultNativeToken,
    pub request_retire: VaultNativeToken,
    pub terminal_cancel: VaultNativeToken,
    pub response: VaultRoundResponseHandle,
}

#[repr(C)]
pub struct VaultRoundReviewResult {
    pub status: VaultNativeStatus,
    pub review: VaultNativeToken,
    pub review_binding: [u8; 32],
    pub review_json: VaultMobileBuffer,
}

#[repr(C)]
pub struct VaultRoundPreparedResult {
    pub status: VaultNativeStatus,
    pub outcome: u32,
    pub candidate: VaultNativeToken,
    pub request_retire: VaultNativeToken,
    pub terminal_cancel: VaultNativeToken,
    pub review_binding: [u8; 32],
    pub review_bytes: u32,
    pub response: VaultRoundResponseHandle,
}

#[repr(C)]
pub struct VaultRoundCommitResult {
    pub status: VaultNativeStatus,
    pub state: u32,
    pub review: VaultNativeToken,
    pub request_retire: VaultNativeToken,
    pub terminal_cancel: VaultNativeToken,
}

#[repr(C)]
pub struct VaultRoundAbortResult {
    pub status: VaultNativeStatus,
    pub retained: u32,
}

impl VaultRoundPreparedResult {
    pub(super) fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            outcome: 0,
            candidate: empty_token(),
            request_retire: empty_token(),
            terminal_cancel: empty_token(),
            review_binding: [0; 32],
            review_bytes: 0,
            response: VaultRoundResponseHandle::empty(),
        }
    }
}

impl VaultRoundCommitResult {
    pub(super) fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            state: 0,
            review: empty_token(),
            request_retire: empty_token(),
            terminal_cancel: empty_token(),
        }
    }

    fn committed(value: round_api::RoundBegin) -> Self {
        let (review, request_retire, terminal_cancel) = value.into_tokens();
        Self {
            status: VaultNativeStatus::Ok,
            state: 2,
            review,
            request_retire,
            terminal_cancel,
        }
    }
}

#[repr(C)]
pub struct VaultRoundLeaseResult {
    pub status: VaultNativeStatus,
    pub lease: VaultNativeToken,
    pub action_remaining_ms: u32,
}

#[repr(C)]
#[derive(Clone)]
pub struct VaultRoundResponseHandle {
    pub display: VaultNativeToken,
    pub acknowledgement: VaultNativeToken,
}

#[repr(C)]
pub struct VaultRoundResponseResult {
    pub status: VaultNativeStatus,
    pub response: VaultRoundResponseHandle,
}

#[repr(C)]
pub struct VaultRoundDisplayResult {
    pub status: VaultNativeStatus,
    pub metadata_json: VaultMobileBuffer,
}

#[repr(C)]
pub struct VaultRoundFrameResult {
    pub status: VaultNativeStatus,
    pub modules: VaultMobileBuffer,
    pub index: u32,
    pub frame_count: u32,
    pub side: u32,
}

#[repr(C)]
pub struct VaultRoundDeliveryResult {
    pub status: VaultNativeStatus,
    pub delivery_state: u32,
}

fn empty_token() -> VaultNativeToken {
    VaultNativeToken::default()
}

impl VaultRoundScanResult {
    pub(crate) fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            scan: empty_token(),
            unique_fragments: 0,
            expected_fragments: 0,
            frame_state: 0,
        }
    }
}
impl VaultRoundScanStatusResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            phase: 0,
            unique_fragments: 0,
            expected_fragments: 0,
        }
    }
}
impl VaultRoundHiddenResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            hidden: empty_token(),
        }
    }
}
impl VaultRoundHiddenAcknowledgeResult {
    fn reviewed(value: round_api::RoundBegin, outcome: u32) -> Self {
        let (review, request_retire, terminal_cancel) = value.into_tokens();
        Self {
            status: VaultNativeStatus::Ok,
            outcome,
            review,
            request_retire,
            terminal_cancel,
            response: VaultRoundResponseHandle::empty(),
        }
    }

    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            outcome: 0,
            review: empty_token(),
            request_retire: empty_token(),
            terminal_cancel: empty_token(),
            response: VaultRoundResponseHandle::empty(),
        }
    }
}
impl VaultRoundReviewResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            review: empty_token(),
            review_binding: [0; 32],
            review_json: VaultMobileBuffer::empty(),
        }
    }
}

impl VaultRoundLeaseResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lease: empty_token(),
            action_remaining_ms: 0,
        }
    }
}

impl From<RoundResponseHandle> for VaultRoundResponseHandle {
    fn from(value: RoundResponseHandle) -> Self {
        let (display, acknowledgement) = value.parts();
        Self {
            display,
            acknowledgement,
        }
    }
}

impl VaultRoundResponseHandle {
    fn empty() -> Self {
        Self {
            display: empty_token(),
            acknowledgement: empty_token(),
        }
    }

    fn into_typed(self) -> RoundResponseHandle {
        RoundResponseHandle::from_parts(self.display, self.acknowledgement)
    }
}

impl VaultRoundResponseResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            response: VaultRoundResponseHandle::empty(),
        }
    }
}

impl VaultRoundDisplayResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            metadata_json: VaultMobileBuffer::empty(),
        }
    }
}

impl VaultRoundFrameResult {
    fn error(status: VaultNativeStatus) -> Self {
        Self {
            status,
            modules: VaultMobileBuffer::empty(),
            index: 0,
            frame_count: 0,
            side: 0,
        }
    }
}

impl VaultRoundDeliveryResult {
    fn error(status: VaultNativeStatus) -> Self {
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
pub extern "C" fn vault_custody_round_scan_begin() -> VaultRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let limits = match closed_round_limits() {
                Ok(limits) => limits,
                Err(status) => return VaultRoundScanResult::error(status),
            };
            match round_api::scan_begin_supported(crate::selected_network(), limits) {
                Ok(value) => VaultRoundScanResult {
                    status: VaultNativeStatus::Ok,
                    scan: value.scan.into_token(),
                    unique_fragments: 0,
                    expected_fragments: 0,
                    frame_state: if value.replacement_candidate { 4 } else { 0 },
                },
                Err(status) => VaultRoundScanResult::error(status),
            }
        },
        || VaultRoundScanResult::error(VaultNativeStatus::Internal),
    )
}

fn scan_frame_result(scan: RoundScanHandle, value: RoundScanFrameResult) -> VaultRoundScanResult {
    let (status, unique_fragments, expected_fragments, frame_state) = match value.status {
        RoundScanFrameStatus::Incomplete {
            unique_fragments,
            expected_fragments,
        } => (
            VaultNativeStatus::Pending,
            unique_fragments,
            expected_fragments,
            FRAME_INCOMPLETE,
        ),
        RoundScanFrameStatus::Duplicate {
            unique_fragments,
            expected_fragments,
        } => (
            VaultNativeStatus::Pending,
            unique_fragments,
            expected_fragments,
            FRAME_DUPLICATE,
        ),
        RoundScanFrameStatus::RequestReady {
            unique_fragments,
            expected_fragments,
        } => (
            VaultNativeStatus::Ok,
            unique_fragments,
            expected_fragments,
            FRAME_READY,
        ),
    };
    VaultRoundScanResult {
        status,
        scan: scan.into_token(),
        unique_fragments,
        expected_fragments,
        frame_state,
    }
}

/// Transfers a neutral scan into round-zero intake and replays the frozen
/// first frame exactly once. Coarse invalid UR input preserves the neutral
/// owner; failures after transfer synchronously retire the fresh round owner.
/// # Safety
/// `fragment` must identify a readable, immutable `len`-byte region for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unified_scan_adopt_round(
    neutral: VaultNativeToken,
    fragment: *const u8,
    len: usize,
) -> VaultRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if fragment.is_null() || len == 0 || len > MAX_UR_FRAGMENT_BYTES {
                return VaultRoundScanResult::error(if len > MAX_UR_FRAGMENT_BYTES {
                    VaultNativeStatus::ResourceLimit
                } else {
                    VaultNativeStatus::InvalidInput
                });
            }
            // SAFETY: The caller contract and bounds above keep this region valid.
            let bytes =
                Zeroizing::new(unsafe { std::slice::from_raw_parts(fragment, len).to_vec() });
            let Ok(fragment) = std::str::from_utf8(bytes.as_slice()) else {
                return VaultRoundScanResult::error(VaultNativeStatus::InvalidInput);
            };
            if !vault_protocol::ur_message_type(fragment).is_request()
                || fragment.bytes().any(|byte| byte.is_ascii_uppercase())
            {
                return VaultRoundScanResult::error(crate::unsupported_request_status(fragment));
            }
            let limits = match closed_round_limits() {
                Ok(limits) => limits,
                Err(status) => return VaultRoundScanResult::error(status),
            };
            let adopted = {
                let mut viewing = match viewing_api::healthy_lock() {
                    Ok(value) => value,
                    Err(_) => return VaultRoundScanResult::error(VaultNativeStatus::Internal),
                };
                let mut session = match OWNER
                    .get_or_init(|| Mutex::new(SessionOwner::default()))
                    .lock()
                {
                    Ok(value) => value,
                    Err(_) => return VaultRoundScanResult::error(VaultNativeStatus::Internal),
                };
                round_api::adopt_unified_supported_locked(
                    &mut viewing,
                    &mut session,
                    neutral,
                    limits,
                )
            };
            let begun = match adopted {
                Ok(value) => value,
                Err(status) => return VaultRoundScanResult::error(status),
            };
            match round_api::replay_unified_first_fragment(&begun.scan, fragment) {
                Ok(value) => scan_frame_result(begun.scan, value),
                Err(status) => VaultRoundScanResult::error(status),
            }
        },
        || VaultRoundScanResult::error(VaultNativeStatus::Internal),
    )
}

/// # Safety
/// `fragment` must identify a valid, readable region that remains unchanged for
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_round_scan_frame(
    scan: VaultNativeToken,
    fragment: *const u8,
    len: usize,
) -> VaultRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if fragment.is_null() || len == 0 || len > MAX_UR_FRAGMENT_BYTES {
                return VaultRoundScanResult::error(if len > MAX_UR_FRAGMENT_BYTES {
                    VaultNativeStatus::ResourceLimit
                } else {
                    VaultNativeStatus::InvalidInput
                });
            }
            // SAFETY: Pointer and length bounds were checked, and the caller
            // contract keeps this region valid and unchanged without concurrent
            // mutation.
            let bytes = unsafe { std::slice::from_raw_parts(fragment, len) };
            let Ok(fragment) = std::str::from_utf8(bytes) else {
                return VaultRoundScanResult::error(VaultNativeStatus::InvalidInput);
            };
            let scan_handle = RoundScanHandle::from_token(scan);
            match round_api::scan_frame(&scan_handle, fragment) {
                Ok(value) => scan_frame_result(scan_handle, value),
                Err(status) => VaultRoundScanResult::error(status),
            }
        },
        || VaultRoundScanResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_scan_status(scan: VaultNativeToken) -> VaultRoundScanStatusResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::scan_status(&RoundScanHandle::from_token(scan)) {
            Ok(value) => VaultRoundScanStatusResult {
                status: VaultNativeStatus::Ok,
                phase: match value.phase {
                    RoundScanPhase::Collecting => 1,
                    RoundScanPhase::Receiving => 2,
                    RoundScanPhase::AwaitingCameraStop => 3,
                    RoundScanPhase::AwaitingHiddenAcknowledgement => 4,
                    RoundScanPhase::Preparing => 5,
                },
                unique_fragments: value.unique_fragments,
                expected_fragments: value.expected_fragments,
            },
            Err(status) => VaultRoundScanStatusResult::error(status),
        },
        || VaultRoundScanStatusResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_camera_stopped(scan: VaultNativeToken) -> VaultRoundHiddenResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::camera_stopped(&RoundScanHandle::from_token(scan)) {
            Ok(value) => VaultRoundHiddenResult {
                status: VaultNativeStatus::Ok,
                hidden: value.hidden.into_token(),
            },
            Err(status) => VaultRoundHiddenResult::error(status),
        },
        || VaultRoundHiddenResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_acknowledge_hidden(
    hidden: VaultNativeToken,
) -> VaultRoundHiddenAcknowledgeResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::acknowledge_hidden(&RoundHiddenHandle::from_token(hidden)) {
            Ok(RoundHiddenOutcome::Reviewed(value)) => {
                VaultRoundHiddenAcknowledgeResult::reviewed(value, 1)
            }
            Ok(RoundHiddenOutcome::ReviewedReplacement(value)) => {
                VaultRoundHiddenAcknowledgeResult::reviewed(value, 3)
            }
            Ok(RoundHiddenOutcome::Replay(value)) => VaultRoundHiddenAcknowledgeResult {
                status: VaultNativeStatus::Ok,
                outcome: 2,
                review: empty_token(),
                request_retire: empty_token(),
                terminal_cancel: empty_token(),
                response: value.response.into(),
            },
            Err(status) => VaultRoundHiddenAcknowledgeResult::error(status),
        },
        || VaultRoundHiddenAcknowledgeResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_cancel_intake(scan: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_result(
        || {
            round_api::cancel_intake(&RoundScanHandle::from_token(scan))
                .map_or_else(|e| e, |()| VaultNativeStatus::Ok)
        },
        || VaultNativeStatus::Internal,
    )
}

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
) -> VaultRoundLeaseResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if observed_binding.is_null() || observed_len != 32 {
                return VaultRoundLeaseResult::error(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: Exact bounds were checked, and the caller contract keeps
            // this region valid and unchanged without concurrent mutation.
            let observed = unsafe { std::slice::from_raw_parts(observed_binding, observed_len) };
            let Ok(observed) = <&[u8; 32]>::try_from(observed) else {
                return VaultRoundLeaseResult::error(VaultNativeStatus::InvalidInput);
            };
            match round_api::approve_observed(&RoundReviewHandle::from_token(review), observed) {
                Ok(approved) => VaultRoundLeaseResult {
                    status: VaultNativeStatus::Ok,
                    lease: approved.lease.into_token(),
                    action_remaining_ms: approved.action_remaining_ms,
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
) -> VaultRoundResponseResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if protected_record.is_null() || len != vault_store::native_vault::PAYLOAD_BYTES {
                return VaultRoundResponseResult::error(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: Exact bounds were checked, and the caller contract keeps
            // this region valid and unchanged without concurrent mutation.
            let protected_record = unsafe { std::slice::from_raw_parts(protected_record, len) };
            match round_api::finish(RoundLease::from_token(lease), protected_record) {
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

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_redisplay(
    response: VaultRoundResponseHandle,
) -> VaultRoundDisplayResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let snapshot = match round_api::redisplay(&response.into_typed()) {
                Ok(value) => value,
                Err(status) => return VaultRoundDisplayResult::error(status),
            };
            let source = snapshot.metadata();
            if source.is_empty() || source.len() > crate::display::MAX_RESPONSE_METADATA_BYTES {
                return VaultRoundDisplayResult::error(VaultNativeStatus::ResponseLimit);
            }
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_RESPONSE_COPY.with(|fault| fault.replace(false)) {
                return VaultRoundDisplayResult::error(VaultNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return VaultRoundDisplayResult::error(VaultNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            drop(snapshot);
            VaultRoundDisplayResult {
                status: VaultNativeStatus::Ok,
                metadata_json: crate::into_buffer(copied),
            }
        },
        || VaultRoundDisplayResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_response_frame(
    response: VaultRoundResponseHandle,
    index: u32,
) -> VaultRoundFrameResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let snapshot = match round_api::response_frame(&response.into_typed(), index as usize) {
                Ok(value) => value,
                Err(status) => return VaultRoundFrameResult::error(status),
            };
            let source = snapshot.modules();
            let side = snapshot.side();
            let frame_count = snapshot.frame_count();
            if source.is_empty()
                || source.len() > MAX_OUTPUT_BYTES
                || source
                    .iter()
                    .any(|module| *module != b'0' && *module != b'1')
                || !(21..=crate::display::MAX_SIDE).contains(&side)
                || side % 4 != 1
                || side.checked_mul(side) != Some(source.len())
                || snapshot.index() != index as usize
                // The snapshot already validated the absolute slot. The
                // frame count belongs to its density cycle.
                || !(1..=crate::display::MAX_PLAYBACK_FRAMES).contains(&frame_count)
            {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResponseLimit);
            }
            let Ok(frame_count) = u32::try_from(frame_count) else {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResponseLimit);
            };
            let Ok(side) = u32::try_from(side) else {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResponseLimit);
            };
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_RESPONSE_COPY.with(|fault| fault.replace(false)) {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            drop(snapshot);
            VaultRoundFrameResult {
                status: VaultNativeStatus::Ok,
                modules: crate::into_buffer(copied),
                index,
                frame_count,
                side,
            }
        },
        || VaultRoundFrameResult::error(VaultNativeStatus::Internal),
    )
}

fn delivery_state(value: RoundDeliveryState) -> u32 {
    match value {
        RoundDeliveryState::AwaitingExplicitAcknowledgement => 1,
        RoundDeliveryState::Completed => 3,
        RoundDeliveryState::DeliveryLost => 4,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_mark_delivery_lost(
    response: VaultRoundResponseHandle,
) -> VaultRoundDeliveryResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::mark_delivery_lost(&response.into_typed()) {
            Ok(value) => VaultRoundDeliveryResult {
                status: VaultNativeStatus::Ok,
                delivery_state: delivery_state(value),
            },
            Err(status) => VaultRoundDeliveryResult::error(status),
        },
        || VaultRoundDeliveryResult::error(VaultNativeStatus::Internal),
    )
}

#[cfg(test)]
mod tests;
