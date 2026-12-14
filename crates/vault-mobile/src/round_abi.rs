//! Closed C adapter for the native signing-round owner.

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    sync::Mutex,
};

#[cfg(test)]
use std::cell::Cell;

use vault_core::{
    signing_round_verification::SigningRoundLimits, spend::PROVISIONAL_MAX_REVIEW_CBOR_BYTES,
    spend::PROVISIONAL_MAX_REVIEW_ITEMS,
};
use vault_protocol::{
    MAX_ENVELOPE_BYTES, MAX_PCZT_BYTES, MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
    MAX_SIGNING_ROUND_MEMBERS, MAX_UR_FRAGMENT_BYTES,
};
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

const CLOSED_ROUND_MEMBERS: usize = MAX_SIGNING_ROUND_MEMBERS;
const CLOSED_ROUND_SIGNATURES: usize = MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES;
const CLOSED_ROUND_REVIEW_HEADROOM_BYTES: usize = MAX_ENVELOPE_BYTES;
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
    CLOSED_ROUND_REVIEW_HEADROOM_BYTES
        .checked_add(CLOSED_ROUND_MEMBERS.checked_mul(PROVISIONAL_MAX_REVIEW_CBOR_BYTES)?)?
        .checked_add(164usize.checked_mul(CLOSED_ROUND_MEMBERS)?)?
        .checked_add(5usize.checked_mul(CLOSED_ROUND_SIGNATURES)?)?
        .checked_add(3usize.checked_mul(49)?)?
        .checked_add(facts.checked_mul(17)?)
}

fn closed_round_review_bytes(facts: usize) -> Option<usize> {
    Some(closed_round_member_review_bytes()?.max(closed_round_aggregate_review_bytes(facts)?))
}

pub(super) fn closed_round_limits() -> Result<SigningRoundLimits, VaultNativeStatus> {
    let facts = closed_round_facts().ok_or(VaultNativeStatus::Internal)?;
    SigningRoundLimits::new(
        CLOSED_ROUND_MEMBERS,
        facts,
        CLOSED_ROUND_SIGNATURES,
        closed_round_review_bytes(facts).ok_or(VaultNativeStatus::Internal)?,
        CLOSED_ROUND_RESPONSE_ITEMS,
    )
    .map_err(|_| VaultNativeStatus::Internal)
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
                || !(1..=vault_protocol::MAX_FRAGMENT_COUNT as usize).contains(&frame_count)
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
mod tests {
    use super::*;
    use crate::SessionState;
    use std::mem::{align_of, offset_of, size_of};

    #[test]
    fn closed_round_factory_uses_compiled_policy_and_finite_current_caps() {
        assert_eq!(CLOSED_ROUND_MEMBERS, 40);
        assert_eq!(closed_round_facts(), Some(5_120));
        assert_eq!(CLOSED_ROUND_SIGNATURES, 96);
        assert_eq!(CLOSED_ROUND_REVIEW_HEADROOM_BYTES, 70 * 1024);
        assert_eq!(closed_round_member_review_bytes(), Some(2_694_016));
        assert_eq!(closed_round_aggregate_review_bytes(5_120), Some(2_787_347));
        assert_eq!(closed_round_review_bytes(5_120), Some(2_787_347));
        assert_eq!(CLOSED_ROUND_RESPONSE_ITEMS, 40);
        assert!(closed_round_limits().is_ok());

        let _guard = crate::global_c_abi_test_guard();
        let unavailable = vault_custody_round_scan_begin();
        assert_eq!(unavailable.status, VaultNativeStatus::ViewingUnavailable);
        assert_eq!(unavailable.scan.bytes, [0; 32]);
        assert_eq!(unavailable.unique_fragments, 0);
        assert_eq!(unavailable.expected_fragments, 0);

        assert_eq!(unavailable.frame_state, 0);

        let (existing, _) = round_api::intake_tests::abi_begin_and_fragments();
        assert_eq!(
            vault_round_cancel_intake(token_from_scan(existing.scan)),
            VaultNativeStatus::Ok
        );
        let begun = vault_custody_round_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_ne!(begun.scan.bytes, [0; 32]);
        assert_eq!(begun.unique_fragments, 0);
        assert_eq!(begun.expected_fragments, 0);

        assert_eq!(begun.frame_state, 0);
        assert_eq!(vault_round_cancel_intake(begun.scan), VaultNativeStatus::Ok);
    }

    #[test]
    fn result_layouts_are_fixed_and_failure_payloads_are_zero() {
        assert_eq!(align_of::<VaultRoundScanResult>(), align_of::<u32>());
        assert_eq!(offset_of!(VaultRoundScanResult, status), 0);
        assert_eq!(offset_of!(VaultRoundScanResult, scan), 4);
        assert_eq!(offset_of!(VaultRoundScanResult, unique_fragments), 36);
        assert_eq!(offset_of!(VaultRoundScanResult, expected_fragments), 40);
        assert_eq!(offset_of!(VaultRoundScanResult, frame_state), 44);
        assert_eq!(size_of::<VaultRoundScanResult>(), 48);

        assert_eq!(align_of::<VaultRoundScanStatusResult>(), align_of::<u32>());
        assert_eq!(offset_of!(VaultRoundScanStatusResult, status), 0);
        assert_eq!(offset_of!(VaultRoundScanStatusResult, phase), 4);
        assert_eq!(offset_of!(VaultRoundScanStatusResult, unique_fragments), 8);
        assert_eq!(
            offset_of!(VaultRoundScanStatusResult, expected_fragments),
            12
        );
        assert_eq!(size_of::<VaultRoundScanStatusResult>(), 16);

        assert_eq!(align_of::<VaultRoundHiddenResult>(), align_of::<u32>());
        assert_eq!(offset_of!(VaultRoundHiddenResult, status), 0);
        assert_eq!(offset_of!(VaultRoundHiddenResult, hidden), 4);
        assert_eq!(size_of::<VaultRoundHiddenResult>(), 36);

        assert_eq!(
            align_of::<VaultRoundHiddenAcknowledgeResult>(),
            align_of::<u32>()
        );
        assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, status), 0);
        assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, outcome), 4);
        assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, review), 8);
        assert_eq!(
            offset_of!(VaultRoundHiddenAcknowledgeResult, request_retire),
            40
        );
        assert_eq!(
            offset_of!(VaultRoundHiddenAcknowledgeResult, terminal_cancel),
            72
        );
        assert_eq!(offset_of!(VaultRoundHiddenAcknowledgeResult, response), 104);
        assert_eq!(size_of::<VaultRoundHiddenAcknowledgeResult>(), 168);

        assert_eq!(align_of::<VaultRoundReviewResult>(), align_of::<usize>());
        assert_eq!(offset_of!(VaultRoundReviewResult, status), 0);
        assert_eq!(offset_of!(VaultRoundReviewResult, review), 4);
        assert_eq!(offset_of!(VaultRoundReviewResult, review_binding), 36);
        assert_eq!(size_of::<VaultRoundReviewResult>(), 88);
        assert_eq!(offset_of!(VaultRoundReviewResult, review_json), 72);

        assert_eq!(align_of::<VaultRoundLeaseResult>(), align_of::<u32>());
        assert_eq!(offset_of!(VaultRoundLeaseResult, status), 0);
        assert_eq!(offset_of!(VaultRoundLeaseResult, lease), 4);

        assert_eq!(offset_of!(VaultRoundLeaseResult, action_remaining_ms), 36);
        assert_eq!(size_of::<VaultRoundLeaseResult>(), 40);
        assert_eq!(align_of::<VaultRoundResponseHandle>(), 1);
        assert_eq!(offset_of!(VaultRoundResponseHandle, display), 0);
        assert_eq!(offset_of!(VaultRoundResponseHandle, acknowledgement), 32);
        assert_eq!(size_of::<VaultRoundResponseHandle>(), 64);
        assert_eq!(align_of::<VaultRoundResponseResult>(), align_of::<u32>());
        assert_eq!(offset_of!(VaultRoundResponseResult, status), 0);
        assert_eq!(offset_of!(VaultRoundResponseResult, response), 4);
        assert_eq!(size_of::<VaultRoundResponseResult>(), 68);
        assert_eq!(align_of::<VaultRoundDisplayResult>(), align_of::<usize>());
        assert_eq!(offset_of!(VaultRoundDisplayResult, status), 0);
        assert_eq!(offset_of!(VaultRoundDisplayResult, metadata_json), 8);
        assert_eq!(size_of::<VaultRoundDisplayResult>(), 24);
        assert_eq!(align_of::<VaultRoundFrameResult>(), align_of::<usize>());
        assert_eq!(offset_of!(VaultRoundFrameResult, status), 0);
        assert_eq!(offset_of!(VaultRoundFrameResult, modules), 8);
        assert_eq!(offset_of!(VaultRoundFrameResult, index), 24);
        assert_eq!(offset_of!(VaultRoundFrameResult, frame_count), 28);
        assert_eq!(offset_of!(VaultRoundFrameResult, side), 32);
        assert_eq!(size_of::<VaultRoundFrameResult>(), 40);
        assert_eq!(align_of::<VaultRoundDeliveryResult>(), align_of::<u32>());
        assert_eq!(offset_of!(VaultRoundDeliveryResult, status), 0);
        assert_eq!(offset_of!(VaultRoundDeliveryResult, delivery_state), 4);
        assert_eq!(size_of::<VaultRoundDeliveryResult>(), 8);

        let scan = VaultRoundScanResult::error(VaultNativeStatus::InvalidHandle);
        assert_eq!(scan.scan.bytes, [0; 32]);
        assert_eq!(scan.unique_fragments, 0);
        assert_eq!(scan.expected_fragments, 0);

        assert_eq!(scan.frame_state, 0);
        let status = VaultRoundScanStatusResult::error(VaultNativeStatus::InvalidHandle);
        assert_eq!(status.phase, 0);
        assert_eq!(status.unique_fragments, 0);
        assert_eq!(status.expected_fragments, 0);

        let hidden = VaultRoundHiddenResult::error(VaultNativeStatus::InvalidHandle);
        assert_eq!(hidden.hidden.bytes, [0; 32]);

        let begin = VaultRoundHiddenAcknowledgeResult::error(VaultNativeStatus::InvalidHandle);
        assert_eq!(begin.outcome, 0);
        assert_eq!(begin.review.bytes, [0; 32]);
        assert_eq!(begin.request_retire.bytes, [0; 32]);
        assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
        assert_eq!(begin.response.display.bytes, [0; 32]);
        assert_eq!(begin.response.acknowledgement.bytes, [0; 32]);

        let review = VaultRoundReviewResult::error(VaultNativeStatus::InvalidHandle);
        assert_eq!(review.review.bytes, [0; 32]);
        assert_eq!(review.review_binding, [0; 32]);
        assert!(review.review_json.data.is_null());
        assert_eq!(review.review_json.len, 0);

        let lease = VaultRoundLeaseResult::error(VaultNativeStatus::InvalidInput);
        assert_eq!(lease.lease.bytes, [0; 32]);

        assert_eq!(lease.action_remaining_ms, 0);
        let response = VaultRoundResponseResult::error(VaultNativeStatus::InvalidInput);
        assert_eq!(response.response.display.bytes, [0; 32]);
        assert_eq!(response.response.acknowledgement.bytes, [0; 32]);

        let display = VaultRoundDisplayResult::error(VaultNativeStatus::InvalidInput);
        assert!(display.metadata_json.data.is_null());
        assert_eq!(display.metadata_json.len, 0);

        let frame = VaultRoundFrameResult::error(VaultNativeStatus::InvalidInput);
        assert!(frame.modules.data.is_null());
        assert_eq!(frame.modules.len, 0);
        assert_eq!(frame.index, 0);
        assert_eq!(frame.frame_count, 0);
        assert_eq!(frame.side, 0);

        let delivery = VaultRoundDeliveryResult::error(VaultNativeStatus::InvalidInput);
        assert_eq!(delivery.delivery_state, 0);
    }

    #[test]
    fn public_header_matches_all_round_result_fields_and_prototypes() {
        let compact = include_str!("../include/vault_mobile.h")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        for declaration in [
            "typedef struct VaultRoundScanResult { uint32_t status; VaultNativeToken scan; uint32_t unique_fragments; uint32_t expected_fragments; uint32_t frame_state; /* 0 ordinary begin, 1 incomplete, 2 duplicate, 3 request ready, 4 final replay-or-replacement begin */ } VaultRoundScanResult;",
            "typedef struct VaultRoundScanStatusResult { uint32_t status; uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */ uint32_t unique_fragments; uint32_t expected_fragments; } VaultRoundScanStatusResult;",
            "typedef struct VaultRoundHiddenResult { uint32_t status; VaultNativeToken hidden; } VaultRoundHiddenResult;",
            "typedef struct VaultRoundHiddenAcknowledgeResult { uint32_t status; uint32_t outcome; /* 1 reviewed, 2 replay, 3 reviewed replacement */ VaultNativeToken review; VaultNativeToken request_retire; VaultNativeToken terminal_cancel; VaultRoundResponseHandle response; } VaultRoundHiddenAcknowledgeResult;",
            "typedef struct VaultRoundReviewResult { uint32_t status; VaultNativeToken review; uint8_t review_binding[32]; VaultMobileBuffer review_json; } VaultRoundReviewResult;",
            "typedef struct VaultRoundLeaseResult { uint32_t status; VaultNativeToken lease; uint32_t action_remaining_ms; } VaultRoundLeaseResult;",
            "typedef struct VaultRoundResponseHandle { VaultNativeToken display; VaultNativeToken acknowledgement; } VaultRoundResponseHandle;",
            "typedef struct VaultRoundResponseResult { uint32_t status; VaultRoundResponseHandle response; } VaultRoundResponseResult;",
            "typedef struct VaultRoundDisplayResult { uint32_t status; VaultMobileBuffer metadata_json; } VaultRoundDisplayResult;",
            "typedef struct VaultRoundFrameResult { uint32_t status; VaultMobileBuffer modules; /* mutable ASCII bytes, each 0x30 or 0x31 */ uint32_t index; uint32_t frame_count; uint32_t side; } VaultRoundFrameResult;",
            "typedef struct VaultRoundDeliveryResult { uint32_t status; uint32_t delivery_state; /* 4 lost */ } VaultRoundDeliveryResult;",
            "VaultRoundScanResult vault_custody_round_scan_begin(void);",
            "VaultRoundScanResult vault_round_scan_frame(VaultNativeToken scan, const uint8_t *fragment, size_t len);",
            "VaultRoundScanStatusResult vault_round_scan_status(VaultNativeToken scan);",
            "VaultRoundHiddenResult vault_round_camera_stopped(VaultNativeToken scan);",
            "VaultRoundHiddenAcknowledgeResult vault_round_acknowledge_hidden(VaultNativeToken hidden);",
            "uint32_t vault_round_cancel_intake(VaultNativeToken scan);",
            "VaultRoundReviewResult vault_custody_round_review(VaultNativeToken review);",
            "VaultRoundLeaseResult vault_round_approve(VaultNativeToken review, const uint8_t *observed_binding, size_t observed_len);",
            "VaultRoundResponseResult vault_custody_round_finish(VaultNativeToken lease, const uint8_t *protected_record, size_t len);",
            "VaultRoundDisplayResult vault_round_redisplay(VaultRoundResponseHandle response);",
            "VaultRoundFrameResult vault_round_response_frame(VaultRoundResponseHandle response, uint32_t index);",
            "VaultRoundDeliveryResult vault_round_mark_delivery_lost(VaultRoundResponseHandle response);",
            "uint32_t vault_round_conceal_request(VaultNativeToken request_retire);",
            "uint32_t vault_round_terminal_cancel(VaultNativeToken terminal_cancel);",
            "VaultNativeLeaseResult vault_unified_scan_begin(void);",
            "VaultNativeLeaseResult vault_unified_scan_adopt_address( VaultNativeToken neutral, const uint8_t *address, size_t len);",
            "VaultRoundScanResult vault_unified_scan_adopt_round( VaultNativeToken neutral, const uint8_t *fragment, size_t len);",
        ] {
            assert!(
                compact.contains(declaration),
                "missing header declaration: {declaration}"
            );
        }
    }

    fn token_from_scan(scan: round_api::RoundScanHandle) -> VaultNativeToken {
        scan.into_token()
    }

    fn adopt_first(neutral: VaultNativeToken, fragment: &str) -> VaultRoundScanResult {
        // SAFETY: The owned string remains readable for this call.
        unsafe { vault_unified_scan_adopt_round(neutral, fragment.as_ptr(), fragment.len()) }
    }

    #[test]
    fn unified_round_adoption_replays_first_fragment_once_without_camera_ack() {
        let _guard = crate::global_c_abi_test_guard();
        let fragments = round_api::intake_tests::abi_unified_fragments(80);
        assert!(fragments.len() > 1);
        let neutral = crate::vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        let first = adopt_first(neutral.lease.clone(), &fragments[0]);
        assert_eq!(first.status, VaultNativeStatus::Pending);
        assert_eq!(first.frame_state, FRAME_INCOMPLETE);
        assert_ne!(first.scan.bytes, neutral.lease.bytes);
        assert_eq!(
            crate::vault_native_cancel_handle(neutral.lease),
            VaultNativeStatus::InvalidHandle
        );
        let status = vault_round_scan_status(first.scan.clone());
        assert_eq!(status.status, VaultNativeStatus::Ok);
        assert_eq!(status.phase, 1);
        let duplicate = unsafe {
            vault_round_scan_frame(
                first.scan.clone(),
                fragments[0].as_ptr(),
                fragments[0].len(),
            )
        };
        assert_eq!(duplicate.status, VaultNativeStatus::Pending);
        assert_eq!(duplicate.frame_state, FRAME_DUPLICATE);
        assert_eq!(duplicate.unique_fragments, first.unique_fragments);
        for fragment in &fragments[1..] {
            // SAFETY: Each owned string remains readable for this call.
            let _ = unsafe {
                vault_round_scan_frame(first.scan.clone(), fragment.as_ptr(), fragment.len())
            };
        }
        let ready = vault_round_scan_status(first.scan.clone());
        assert_eq!(ready.status, VaultNativeStatus::Ok);
        assert_eq!(ready.phase, 3);
        assert_eq!(vault_round_cancel_intake(first.scan), VaultNativeStatus::Ok);
    }

    #[test]
    fn unified_one_frame_adoption_returns_ready_without_fabricating_stop_receipts() {
        let _guard = crate::global_c_abi_test_guard();
        let fragment = round_api::intake_tests::abi_unified_single_fragment();
        let neutral = crate::vault_unified_scan_begin();
        let adopted = adopt_first(neutral.lease, &fragment);
        assert_eq!(adopted.status, VaultNativeStatus::Ok);
        assert_eq!(adopted.frame_state, FRAME_READY);
        assert_eq!(
            (adopted.unique_fragments, adopted.expected_fragments),
            (1, 1)
        );
        let status = vault_round_scan_status(adopted.scan.clone());
        assert_eq!(status.status, VaultNativeStatus::Ok);
        assert_eq!(status.phase, 3);
        assert_eq!(
            vault_round_cancel_intake(adopted.scan),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn unified_round_replay_failures_retire_hidden_fresh_token_before_return() {
        use vault_protocol::{Message, UrFragmentEncoder};

        let _guard = crate::global_c_abi_test_guard();
        let valid = round_api::intake_tests::abi_unified_fragments(80);

        let malformed_neutral = crate::vault_unified_scan_begin();
        let malformed = "ur:unknown/example";
        let malformed_result = adopt_first(malformed_neutral.lease.clone(), malformed);
        assert_eq!(
            malformed_result.status,
            VaultNativeStatus::UnsupportedRequest
        );
        assert_eq!(malformed_result.scan.bytes, [0; 32]);
        assert_eq!(
            crate::vault_native_cancel_handle(malformed_neutral.lease),
            VaultNativeStatus::Ok
        );
        let retry = crate::vault_unified_scan_begin();
        assert_eq!(retry.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(retry.lease),
            VaultNativeStatus::Ok
        );

        let account = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &crate::current_account::encoded(include_bytes!(
                "../../../fixtures/native-vault/account-export.cbor"
            )),
        )
        .unwrap();
        let mut encoder = UrFragmentEncoder::new(&account, 400).unwrap();
        assert_eq!(encoder.fragment_count(), 1);
        let account_fragment = encoder.next_fragment().unwrap();
        let account_neutral = crate::vault_unified_scan_begin();
        let account_result = adopt_first(account_neutral.lease.clone(), &account_fragment);
        assert_eq!(account_result.status, VaultNativeStatus::UnsupportedRequest);
        assert_eq!(account_result.scan.bytes, [0; 32]);
        assert_eq!(
            crate::vault_native_cancel_handle(account_neutral.lease),
            VaultNativeStatus::Ok
        );
        let retry = crate::vault_unified_scan_begin();
        assert_eq!(retry.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(retry.lease),
            VaultNativeStatus::Ok
        );

        let body = valid[0].split('/').next_back().unwrap();
        let resource_fragment = format!(
            "ur:vv-round-request/1-{}/{body}",
            vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS + 1
        );
        let resource_neutral = crate::vault_unified_scan_begin();
        let resource_result = adopt_first(resource_neutral.lease, &resource_fragment);
        assert_eq!(resource_result.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(resource_result.scan.bytes, [0; 32]);
        let retry = crate::vault_unified_scan_begin();
        assert_eq!(retry.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(retry.lease),
            VaultNativeStatus::Ok
        );
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.closing.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
        assert!(!viewing.round.worker_faulted());
    }

    #[test]
    fn unified_round_pretransfer_rejections_preserve_neutral_and_cancellation_retires_it() {
        let _guard = crate::global_c_abi_test_guard();
        let valid = round_api::intake_tests::abi_unified_fragments(80);
        let neutral = crate::vault_unified_scan_begin();
        for rejected in ["not-a-ur", "UR:BYTES/TEST"] {
            let result = adopt_first(neutral.lease.clone(), rejected);
            assert_eq!(result.status, VaultNativeStatus::UnsupportedRequest);
            assert_eq!(result.scan.bytes, [0; 32]);
        }
        // SAFETY: Pointer validation rejects these shapes before reading bytes.
        let null =
            unsafe { vault_unified_scan_adopt_round(neutral.lease.clone(), std::ptr::null(), 1) };
        assert_eq!(null.status, VaultNativeStatus::InvalidInput);
        let oversized = unsafe {
            vault_unified_scan_adopt_round(
                neutral.lease.clone(),
                valid[0].as_ptr(),
                MAX_UR_FRAGMENT_BYTES + 1,
            )
        };
        assert_eq!(oversized.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(
            crate::vault_native_cancel_handle(neutral.lease),
            VaultNativeStatus::Ok
        );
        let expired = crate::vault_unified_scan_begin();
        assert_eq!(
            crate::vault_native_cancel_handle(expired.lease.clone()),
            VaultNativeStatus::Ok
        );

        let result = adopt_first(expired.lease, &valid[0]);
        assert_eq!(result.status, VaultNativeStatus::InvalidHandle);
        assert_eq!(result.scan.bytes, [0; 32]);
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let retry = crate::vault_unified_scan_begin();
        assert_eq!(retry.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(retry.lease),
            VaultNativeStatus::Ok
        );
    }

    fn c_begin_to_review(nonfinal: bool) -> (VaultRoundHiddenAcknowledgeResult, Vec<u8>) {
        let (begun, fragments, record) = if nonfinal {
            round_api::intake_tests::abi_begin_nonfinal_fragments_and_record()
        } else {
            round_api::intake_tests::abi_begin_fragments_and_record()
        };
        let scan = token_from_scan(begun.scan);
        for fragment in fragments {
            // SAFETY: the owned string is readable for this call.
            let _ =
                unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
        }
        let hidden = vault_round_camera_stopped(scan);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let begun = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(begun.outcome, 1);
        (begun, record)
    }

    #[test]
    fn c_round_intake_copies_review_and_keeps_retirement_capabilities_distinct() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        let collecting = vault_round_scan_status(scan.clone());
        assert_eq!(collecting.status, VaultNativeStatus::Ok);
        assert_eq!(collecting.phase, 1);
        assert_eq!(
            (collecting.unique_fragments, collecting.expected_fragments),
            (0, 0)
        );
        let wrong_phase = vault_round_acknowledge_hidden(scan.clone());
        assert_eq!(wrong_phase.status, VaultNativeStatus::Pending);
        assert_eq!(wrong_phase.review.bytes, [0; 32]);
        for (index, fragment) in fragments.iter().enumerate() {
            // SAFETY: the string remains readable for this call.
            let result =
                unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
            if index + 1 == fragments.len() {
                assert_eq!(result.status, VaultNativeStatus::Ok);
                assert_eq!(result.frame_state, FRAME_READY);
            } else {
                assert_eq!(result.status, VaultNativeStatus::Pending);
                assert_eq!(result.frame_state, FRAME_INCOMPLETE);
            }
            assert!(result.unique_fragments > 0);
            assert!(result.expected_fragments > 0);
            if index == 0 && fragments.len() > 1 {
                // SAFETY: the string remains readable for this call.
                let duplicate = unsafe {
                    vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len())
                };
                assert_eq!(duplicate.status, VaultNativeStatus::Pending);
                assert_eq!(duplicate.frame_state, FRAME_DUPLICATE);
                assert_eq!(duplicate.unique_fragments, result.unique_fragments);
            }
        }
        let decoded = vault_round_scan_status(scan.clone());
        assert_eq!(decoded.status, VaultNativeStatus::Ok);
        assert_eq!(decoded.phase, 3);
        let hidden = vault_round_camera_stopped(scan);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);

        let begun = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_ne!(begun.request_retire.bytes, begun.terminal_cancel.bytes);

        let copied = vault_custody_round_review(begun.review);
        assert_eq!(copied.status, VaultNativeStatus::Ok);
        assert!(!copied.review_json.data.is_null());
        assert!(copied.review_json.len > 0);
        assert_ne!(copied.review_binding, [0; 32]);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(copied.review_json) };

        assert_eq!(
            vault_round_terminal_cancel(begun.request_retire),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_round_conceal_request(begun.terminal_cancel.clone()),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_round_terminal_cancel(begun.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_review_copy_failure_is_empty_and_retryable() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        for fragment in &fragments {
            // SAFETY: the string remains readable for this call.
            let _ =
                unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
        }
        let hidden = vault_round_camera_stopped(scan);
        let begun = vault_round_acknowledge_hidden(hidden.hidden);
        FAIL_REVIEW_COPY.with(|fault| fault.set(true));
        let failed = vault_custody_round_review(begun.review.clone());
        assert_eq!(failed.status, VaultNativeStatus::ResourceLimit);
        assert!(failed.review_json.data.is_null());
        assert_eq!(failed.review_json.len, 0);
        assert_eq!(failed.review_binding, [0; 32]);

        let retried = vault_custody_round_review(begun.review);
        assert_eq!(retried.status, VaultNativeStatus::Ok);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(retried.review_json) };
        assert_eq!(
            vault_round_conceal_request(begun.request_retire),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_frame_rejects_pointer_length_and_utf8_before_codec_with_zero_payload() {
        let bad = [0xff];
        for (result, expected_status) in [
            // SAFETY: null is rejected before dereference.
            (
                unsafe { vault_round_scan_frame(empty_token(), std::ptr::null(), 1) },
                VaultNativeStatus::InvalidInput,
            ),
            // SAFETY: non-null region is readable and zero is rejected before slicing.
            (
                unsafe { vault_round_scan_frame(empty_token(), bad.as_ptr(), 0) },
                VaultNativeStatus::InvalidInput,
            ),
            // SAFETY: the length cap is rejected before dereference.
            (
                unsafe {
                    vault_round_scan_frame(empty_token(), bad.as_ptr(), MAX_UR_FRAGMENT_BYTES + 1)
                },
                VaultNativeStatus::ResourceLimit,
            ),
            // SAFETY: the one-byte region is readable; UTF-8 validation rejects it.
            (
                unsafe { vault_round_scan_frame(empty_token(), bad.as_ptr(), 1) },
                VaultNativeStatus::InvalidInput,
            ),
        ] {
            assert_eq!(result.status, expected_status);
            assert_eq!(result.scan.bytes, [0; 32]);
            assert_eq!(result.unique_fragments, 0);
            assert_eq!(result.expected_fragments, 0);

            assert_eq!(result.frame_state, 0);
        }
    }

    #[test]
    fn c_round_status_after_cancellation_rejects_exact_intake_and_zeros_payload() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
        round_api::intake_tests::abi_cancel_collecting(begun.scan.clone());
        let expired = vault_round_scan_status(token_from_scan(begun.scan));
        assert_eq!(expired.status, VaultNativeStatus::InvalidHandle);
        assert_eq!(expired.phase, 0);
        assert_eq!(expired.unique_fragments, 0);
        assert_eq!(expired.expected_fragments, 0);
    }

    #[test]
    fn c_round_cancel_is_exact_and_stale_status_outputs_are_zero() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        let mut foreign = scan.clone();
        foreign.bytes[0] ^= 1;
        assert_eq!(
            vault_round_cancel_intake(foreign),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_round_scan_status(scan.clone()).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_round_cancel_intake(scan.clone()),
            VaultNativeStatus::Ok
        );

        let stale = vault_round_scan_status(scan);
        assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
        assert_eq!(stale.phase, 0);
        assert_eq!(stale.unique_fragments, 0);
        assert_eq!(stale.expected_fragments, 0);
    }

    #[test]
    fn c_failed_hidden_and_begin_exports_zero_every_payload_field() {
        let _guard = crate::global_c_abi_test_guard();
        let hidden = vault_round_camera_stopped(empty_token());
        assert_eq!(hidden.status, VaultNativeStatus::InvalidHandle);
        assert_eq!(hidden.hidden.bytes, [0; 32]);

        let begin = vault_round_acknowledge_hidden(empty_token());
        assert_eq!(begin.status, VaultNativeStatus::ViewingUnavailable);
        assert_eq!(begin.review.bytes, [0; 32]);
        assert_eq!(begin.request_retire.bytes, [0; 32]);
        assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
    }

    #[test]
    fn c_scan_status_maps_all_five_native_phases_with_committed_progress() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        assert!(fragments.len() > 1);
        let scan = token_from_scan(begun.scan);
        let collecting = vault_round_scan_status(scan.clone());
        assert_eq!(collecting.phase, 1);
        assert_eq!(
            (collecting.unique_fragments, collecting.expected_fragments),
            (0, 0)
        );

        round_api::intake_tests::abi_arm_receive_pause();
        let first = fragments[0].clone();
        let worker_scan = scan.clone();
        let receiving_worker = std::thread::spawn(move || {
            // SAFETY: the thread-owned string remains readable for this call.
            unsafe { vault_round_scan_frame(worker_scan, first.as_ptr(), first.len()) }
        });
        round_api::intake_tests::abi_wait_receive_pause();
        let receiving = vault_round_scan_status(scan.clone());
        assert_eq!(receiving.phase, 2);
        assert_eq!(
            (receiving.unique_fragments, receiving.expected_fragments),
            (0, 0)
        );
        round_api::intake_tests::abi_release_receive_pause();
        let first = receiving_worker.join().unwrap();
        assert_eq!(first.status, VaultNativeStatus::Pending);

        for fragment in &fragments[1..] {
            // SAFETY: the borrowed string remains readable for this call.
            let _ =
                unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
        }
        let decoded = vault_round_scan_status(scan.clone());
        assert_eq!(decoded.phase, 3);
        assert!(decoded.unique_fragments > 1);
        assert!(decoded.expected_fragments > 1);

        let hidden = vault_round_camera_stopped(scan.clone());
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let awaiting_ack = vault_round_scan_status(scan.clone());
        assert_eq!(awaiting_ack.phase, 4);
        assert_eq!(awaiting_ack.unique_fragments, decoded.unique_fragments);
        assert_eq!(awaiting_ack.expected_fragments, decoded.expected_fragments);

        round_api::intake_tests::abi_arm_prepare_pause();
        let hidden_token = hidden.hidden;
        let preparing_worker =
            std::thread::spawn(move || vault_round_acknowledge_hidden(hidden_token));
        round_api::intake_tests::abi_wait_prepare_pause();
        let preparing = vault_round_scan_status(scan);
        assert_eq!(preparing.phase, 5);
        assert_eq!(preparing.unique_fragments, decoded.unique_fragments);
        assert_eq!(preparing.expected_fragments, decoded.expected_fragments);
        round_api::intake_tests::abi_release_prepare_pause();
        let begin = preparing_worker.join().unwrap();
        assert_eq!(begin.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_round_terminal_cancel(begin.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_approval_finish_redisplay_and_final_ack_are_exact_and_retryable() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, record) = c_begin_to_review(false);
        let reviewed = vault_custody_round_review(begun.review.clone());
        assert_eq!(reviewed.status, VaultNativeStatus::Ok);
        // SAFETY: this review owns a readable allocation until it is freed below.
        let review: serde_json::Value = serde_json::from_slice(unsafe {
            std::slice::from_raw_parts(reviewed.review_json.data, reviewed.review_json.len)
        })
        .unwrap();
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(reviewed.review_json) };

        let null = unsafe { vault_round_approve(begun.review.clone(), std::ptr::null(), 32) };
        assert_eq!(null.status, VaultNativeStatus::InvalidInput);
        assert_eq!(null.lease.bytes, [0; 32]);
        let short = unsafe {
            vault_round_approve(begun.review.clone(), reviewed.review_binding.as_ptr(), 31)
        };
        assert_eq!(short.status, VaultNativeStatus::InvalidInput);
        let long = unsafe {
            vault_round_approve(begun.review.clone(), reviewed.review_binding.as_ptr(), 33)
        };
        assert_eq!(long.status, VaultNativeStatus::InvalidInput);

        let mut wrong_binding = reviewed.review_binding;
        wrong_binding[0] ^= 1;
        let wrong =
            unsafe { vault_round_approve(begun.review.clone(), wrong_binding.as_ptr(), 32) };
        assert_eq!(wrong.status, VaultNativeStatus::BindingMismatch);
        assert_eq!(wrong.lease.bytes, [0; 32]);

        let approved =
            unsafe { vault_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32) };
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        assert_ne!(approved.lease.bytes, [0; 32]);

        assert!(approved.action_remaining_ms > 0);

        let invalid_record = unsafe {
            vault_custody_round_finish(approved.lease.clone(), record.as_ptr(), record.len() - 1)
        };
        assert_eq!(invalid_record.status, VaultNativeStatus::InvalidInput);
        assert_eq!(invalid_record.response.display.bytes, [0; 32]);

        let null_record = unsafe {
            vault_custody_round_finish(
                approved.lease.clone(),
                std::ptr::null(),
                vault_store::native_vault::PAYLOAD_BYTES,
            )
        };
        assert_eq!(null_record.status, VaultNativeStatus::InvalidInput);

        let oversized = [0u8; vault_store::native_vault::PAYLOAD_BYTES + 1];
        let long_record = unsafe {
            vault_custody_round_finish(approved.lease.clone(), oversized.as_ptr(), oversized.len())
        };
        assert_eq!(long_record.status, VaultNativeStatus::InvalidInput);

        let finished =
            unsafe { vault_custody_round_finish(approved.lease, record.as_ptr(), record.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        assert_ne!(finished.response.display.bytes, [0; 32]);
        assert_ne!(finished.response.acknowledgement.bytes, [0; 32]);

        assert_ne!(
            finished.response.display.bytes,
            finished.response.acknowledgement.bytes
        );

        let swapped = VaultRoundResponseHandle {
            display: finished.response.acknowledgement.clone(),
            acknowledgement: finished.response.display.clone(),
        };
        let swapped_display = vault_round_redisplay(swapped.clone());
        assert_eq!(swapped_display.status, VaultNativeStatus::InvalidHandle);
        assert!(swapped_display.metadata_json.data.is_null());
        assert_eq!(swapped_display.metadata_json.len, 0);

        let swapped_lost = vault_round_mark_delivery_lost(swapped);
        assert_eq!(swapped_lost.status, VaultNativeStatus::InvalidHandle);
        assert_eq!(swapped_lost.delivery_state, 0);

        FAIL_RESPONSE_COPY.with(|fault| fault.set(true));
        let failed_copy = vault_round_redisplay(finished.response.clone());
        assert_eq!(failed_copy.status, VaultNativeStatus::ResourceLimit);
        assert!(failed_copy.metadata_json.data.is_null());
        let displayed = vault_round_redisplay(finished.response.clone());
        assert_eq!(displayed.status, VaultNativeStatus::Ok);
        assert!(!displayed.metadata_json.data.is_null());
        assert!(displayed.metadata_json.len > 0);

        // SAFETY: this result owns a readable allocation until it is freed below.
        let metadata: serde_json::Value = serde_json::from_slice(unsafe {
            std::slice::from_raw_parts(displayed.metadata_json.data, displayed.metadata_json.len)
        })
        .unwrap();
        assert_eq!(
            metadata
                .as_object()
                .unwrap()
                .keys()
                .cloned()
                .collect::<std::collections::BTreeSet<_>>(),
            [
                "aggregateReviewHash",
                "canonicalBytes",
                "coarserFrameCounts",
                "frameCount",
                "itemCount",
                "kind",
                "maxSide",
                "ok",
                "operationId",
                "protocolVersion",
                "repairFrameCount",
                "requestDigest",
            ]
            .into_iter()
            .map(str::to_owned)
            .collect()
        );
        assert_eq!(metadata["operationId"], review["operation_id"]);
        assert_eq!(metadata["requestDigest"], review["request_digest"]);
        assert_eq!(metadata["aggregateReviewHash"], review["review_binding"]);
        assert_eq!(
            metadata["aggregateReviewHash"],
            hex::encode(reviewed.review_binding)
        );
        assert_eq!(metadata["itemCount"], review["member_count"]);
        assert_eq!(
            metadata["canonicalBytes"],
            review["projected_response_geometry"]["canonical_bytes"]
        );
        assert_eq!(
            metadata["frameCount"],
            review["projected_response_geometry"]["fragment_count"]
        );
        assert!(metadata.get("frames").is_none());
        let frame_count = u32::try_from(metadata["frameCount"].as_u64().unwrap()).unwrap();
        assert!((1..=12).contains(&frame_count));
        assert!(
            metadata["maxSide"]
                .as_u64()
                .is_some_and(|side| side <= crate::display::MAX_SIDE as u64)
        );

        // Every slot of the schedule Rust sends: the coarser cycles, then the primary
        // cycle's repair tail. The slot after it is refused.
        let count_of = |value: &serde_json::Value| u32::try_from(value.as_u64().unwrap()).unwrap();
        let coarser: Vec<u32> = metadata["coarserFrameCounts"]
            .as_array()
            .unwrap()
            .iter()
            .map(count_of)
            .collect();
        let repair = count_of(&metadata["repairFrameCount"]);
        let cycles = coarser
            .iter()
            .flat_map(|&cycle| std::iter::repeat_n(cycle, cycle as usize));
        let mut slot = frame_count;
        for count in cycles.chain(std::iter::repeat_n(frame_count, repair as usize)) {
            let frame = vault_round_response_frame(finished.response.clone(), slot);
            assert_eq!(frame.status, VaultNativeStatus::Ok, "slot {slot}");
            assert_eq!(frame.index, slot);
            assert_eq!(frame.frame_count, count);
            assert_eq!(frame.side as usize * frame.side as usize, frame.modules.len);
            // SAFETY: This result owns the exact Rust allocation.
            unsafe { crate::vault_mobile_free(frame.modules) };
            slot += 1;
        }
        assert!(slot > frame_count);

        let invalid = vault_round_response_frame(finished.response.clone(), slot);
        assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
        assert!(invalid.modules.data.is_null());
        assert_eq!(invalid.modules.len, 0);
        assert_eq!(invalid.index, 0);
        assert_eq!(invalid.frame_count, 0);
        assert_eq!(invalid.side, 0);

        FAIL_RESPONSE_COPY.with(|fault| fault.set(true));
        let failed_frame = vault_round_response_frame(finished.response.clone(), 0);
        assert_eq!(failed_frame.status, VaultNativeStatus::ResourceLimit);
        assert!(failed_frame.modules.data.is_null());
        let first = vault_round_response_frame(finished.response.clone(), 0);
        assert_eq!(first.status, VaultNativeStatus::Ok);
        assert_eq!(first.index, 0);
        assert_eq!(first.frame_count, frame_count);
        assert_eq!(first.side as usize * first.side as usize, first.modules.len);
        // SAFETY: this result owns a readable allocation until it is freed below.
        let first_modules =
            unsafe { std::slice::from_raw_parts(first.modules.data, first.modules.len).to_vec() };
        assert!(
            first_modules
                .iter()
                .all(|module| *module == b'0' || *module == b'1')
        );
        unsafe { crate::vault_mobile_free(first.modules) };

        let last = vault_round_response_frame(finished.response.clone(), frame_count - 1);
        assert_eq!(last.status, VaultNativeStatus::Ok);
        assert_eq!(last.index, frame_count - 1);
        assert_eq!(last.frame_count, frame_count);
        assert_eq!(last.side as usize * last.side as usize, last.modules.len);
        assert!(last.side <= metadata["maxSide"].as_u64().unwrap() as u32);
        // SAFETY: this result owns a readable allocation until it is freed below.
        let last_modules =
            unsafe { std::slice::from_raw_parts(last.modules.data, last.modules.len).to_vec() };
        assert!(
            last_modules
                .iter()
                .all(|module| *module == b'0' || *module == b'1')
        );
        unsafe { crate::vault_mobile_free(last.modules) };

        let repeated = vault_round_response_frame(finished.response, frame_count - 1);
        assert_eq!(repeated.status, VaultNativeStatus::Ok);
        // SAFETY: this result owns a readable allocation until it is freed below.
        assert_eq!(
            unsafe { std::slice::from_raw_parts(repeated.modules.data, repeated.modules.len) },
            last_modules
        );
        unsafe { crate::vault_mobile_free(repeated.modules) };
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(displayed.metadata_json) };
    }

    #[test]
    fn c_round_product_done_retains_the_exact_response_for_replay_intake() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments, record) =
            round_api::intake_tests::abi_begin_app_fragments_and_record();
        assert_eq!(fragments.len(), 9);
        let scan = token_from_scan(begun.scan);
        feed_next_request(scan.clone(), &fragments);
        let hidden = vault_round_camera_stopped(scan);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let reviewed = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(reviewed.status, VaultNativeStatus::Ok);
        assert_eq!(reviewed.outcome, 1);
        let projected = vault_custody_round_review(reviewed.review.clone());
        assert_eq!(projected.status, VaultNativeStatus::Ok);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(projected.review_json) };
        let approved =
            unsafe { vault_round_approve(reviewed.review, projected.review_binding.as_ptr(), 32) };
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        let finished =
            unsafe { vault_custody_round_finish(approved.lease, record.as_ptr(), record.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        let displayed = vault_round_redisplay(finished.response.clone());
        assert_eq!(displayed.status, VaultNativeStatus::Ok);
        // Product Done hides its copied display bytes without changing native
        // delivery state; the exact request must remain replayable.
        unsafe { crate::vault_mobile_free(displayed.metadata_json) };

        let replay = vault_custody_round_scan_begin();
        assert_eq!(replay.status, VaultNativeStatus::Ok);
        assert_eq!(replay.frame_state, 4);
        let replay_scan = replay.scan;
        for (index, fragment) in fragments.iter().enumerate() {
            // SAFETY: each borrowed string remains readable for this call.
            let result = unsafe {
                vault_round_scan_frame(replay_scan.clone(), fragment.as_ptr(), fragment.len())
            };
            assert_eq!(
                result.status,
                if index + 1 == fragments.len() {
                    VaultNativeStatus::Ok
                } else {
                    VaultNativeStatus::Pending
                },
                "replay fragment {} of {}",
                index + 1,
                fragments.len(),
            );
        }
        let hidden = vault_round_camera_stopped(replay_scan);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let replayed = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(replayed.status, VaultNativeStatus::Ok);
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
            vault_round_terminal_cancel(reviewed.terminal_cancel),
            VaultNativeStatus::Ok,
        );
    }

    #[test]
    fn c_round_owned_transparent_continuation_finishes_both_app_rounds() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, [first_fragments, second_fragments], record) =
            round_api::intake_tests::abi_begin_app_owned_transparent_rounds_and_record();
        assert_eq!((first_fragments.len(), second_fragments.len()), (10, 3));

        let first_scan = token_from_scan(begun.scan);
        feed_next_request(first_scan.clone(), &first_fragments);
        let first_hidden = vault_round_camera_stopped(first_scan);
        assert_eq!(first_hidden.status, VaultNativeStatus::Ok);
        let first = vault_round_acknowledge_hidden(first_hidden.hidden);
        assert_eq!(first.status, VaultNativeStatus::Ok);
        assert_eq!(first.outcome, 1);
        let first_review = vault_custody_round_review(first.review.clone());
        assert_eq!(first_review.status, VaultNativeStatus::Ok);
        assert!(!first_review.review_json.data.is_null());
        assert!(first_review.review_json.len > 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(first_review.review_json) };
        let first_approved =
            unsafe { vault_round_approve(first.review, first_review.review_binding.as_ptr(), 32) };
        assert_eq!(first_approved.status, VaultNativeStatus::Ok);
        let first_finished = unsafe {
            vault_custody_round_finish(first_approved.lease, record.as_ptr(), record.len())
        };
        assert_eq!(first_finished.status, VaultNativeStatus::Ok);
        let first_display = vault_round_redisplay(first_finished.response);
        assert_eq!(first_display.status, VaultNativeStatus::Ok);
        // Product Done releases only the copied display bytes.
        unsafe { crate::vault_mobile_free(first_display.metadata_json) };

        let second_begin = vault_custody_round_scan_begin();
        assert_eq!(second_begin.status, VaultNativeStatus::Ok);
        assert_eq!(second_begin.frame_state, 0);
        let second_scan = second_begin.scan;
        feed_next_request(second_scan.clone(), &second_fragments);
        let second_hidden = vault_round_camera_stopped(second_scan);
        assert_eq!(second_hidden.status, VaultNativeStatus::Ok);
        let second = vault_round_acknowledge_hidden(second_hidden.hidden);
        assert_eq!(second.status, VaultNativeStatus::Ok);
        assert_eq!(second.outcome, 1);
        assert_eq!(second.terminal_cancel.bytes, first.terminal_cancel.bytes);
        let second_review = vault_custody_round_review(second.review.clone());
        assert_eq!(second_review.status, VaultNativeStatus::Ok);
        assert!(!second_review.review_json.data.is_null());
        assert!(second_review.review_json.len > 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(second_review.review_json) };
        let second_approved = unsafe {
            vault_round_approve(second.review, second_review.review_binding.as_ptr(), 32)
        };
        assert_eq!(second_approved.status, VaultNativeStatus::Ok);
        let second_finished = unsafe {
            vault_custody_round_finish(second_approved.lease, record.as_ptr(), record.len())
        };
        assert_eq!(second_finished.status, VaultNativeStatus::Ok);
        let second_display = vault_round_redisplay(second_finished.response);
        assert_eq!(second_display.status, VaultNativeStatus::Ok);
        assert!(!second_display.metadata_json.data.is_null());
        assert!(second_display.metadata_json.len > 0);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::vault_mobile_free(second_display.metadata_json) };
        assert_eq!(
            vault_round_terminal_cancel(second.terminal_cancel),
            VaultNativeStatus::Ok,
        );
    }

    #[test]
    fn c_round_redisplay_worker_blocks_loss_retirement_until_exact_drain() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, record) = c_begin_to_review(false);
        let reviewed = vault_custody_round_review(begun.review.clone());
        unsafe { crate::vault_mobile_free(reviewed.review_json) };
        let approved =
            unsafe { vault_round_approve(begun.review, reviewed.review_binding.as_ptr(), 32) };
        let finished =
            unsafe { vault_custody_round_finish(approved.lease, record.as_ptr(), record.len()) };
        round_api::intake_tests::abi_arm_redisplay_pause();
        let response = finished.response.clone();
        let redisplay = std::thread::spawn(move || {
            let value = vault_round_redisplay(response);
            let result = (
                value.status,
                value.metadata_json.data.is_null(),
                value.metadata_json.len,
            );
            if !value.metadata_json.data.is_null() {
                // SAFETY: this thread owns the exact returned allocation.
                unsafe { crate::vault_mobile_free(value.metadata_json) };
            }
            result
        });
        round_api::intake_tests::abi_wait_redisplay_pause();
        let pending = vault_round_mark_delivery_lost(finished.response.clone());
        assert_eq!(pending.status, VaultNativeStatus::Pending);
        assert_eq!(pending.delivery_state, 0);
        round_api::intake_tests::abi_release_redisplay_pause();
        let (stale_status, stale_null, stale_len) = redisplay.join().unwrap();
        assert_ne!(stale_status, VaultNativeStatus::Ok);
        assert!(stale_null);
        assert_eq!(stale_len, 0);
        let lost = vault_round_mark_delivery_lost(finished.response);
        assert_eq!(lost.status, VaultNativeStatus::Ok);
        assert_eq!(lost.delivery_state, 4);
        assert_eq!(
            vault_round_terminal_cancel(begun.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }
    fn feed_next_request(scan: VaultNativeToken, fragments: &[String]) {
        for fragment in fragments {
            // SAFETY: each owned string is readable for this call.
            let result =
                unsafe { vault_round_scan_frame(scan.clone(), fragment.as_ptr(), fragment.len()) };
            assert!(matches!(
                result.status,
                VaultNativeStatus::Ok | VaultNativeStatus::Pending
            ));
        }
    }

    #[test]
    fn next_request_c_hidden_result_discriminates_replay_and_promotion() {
        let _guard = crate::global_c_abi_test_guard();
        let (staged, fragments, old_response, old_terminal) =
            round_api::intake_tests::abi_next_request_successor();
        let scan = token_from_scan(staged.scan);
        feed_next_request(scan.clone(), &fragments);
        let hidden = vault_round_camera_stopped(scan);
        let promoted = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(promoted.status, VaultNativeStatus::Ok);
        assert_eq!(promoted.outcome, 1);
        assert_ne!(promoted.review.bytes, [0; 32]);
        assert_ne!(promoted.request_retire.bytes, [0; 32]);
        assert_ne!(promoted.terminal_cancel.bytes, [0; 32]);
        assert_eq!(
            promoted.terminal_cancel.bytes,
            old_terminal.into_token().bytes
        );
        assert_eq!(promoted.response.display.bytes, [0; 32]);
        assert_eq!(promoted.response.acknowledgement.bytes, [0; 32]);

        assert_ne!(
            vault_round_redisplay(old_response.into()).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_round_terminal_cancel(promoted.terminal_cancel),
            VaultNativeStatus::Ok
        );

        let (staged, fragments, old_response, old_terminal) =
            round_api::intake_tests::abi_next_request_replacement();
        let scan = token_from_scan(staged.scan);
        feed_next_request(scan.clone(), &fragments);
        let hidden = vault_round_camera_stopped(scan);
        let replacement = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_eq!(replacement.outcome, 3);
        assert_ne!(
            replacement.terminal_cancel.bytes,
            old_terminal.into_token().bytes
        );
        assert_ne!(
            vault_round_redisplay(old_response.into()).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_round_terminal_cancel(replacement.terminal_cancel),
            VaultNativeStatus::Ok
        );

        let (staged, fragments, response, terminal) =
            round_api::intake_tests::abi_next_request_replay();
        let scan = token_from_scan(staged.scan);
        feed_next_request(scan.clone(), &fragments);
        let hidden = vault_round_camera_stopped(scan);
        let replayed = vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(replayed.status, VaultNativeStatus::Ok);
        assert_eq!(replayed.outcome, 2);
        assert_eq!(replayed.review.bytes, [0; 32]);
        assert_eq!(replayed.request_retire.bytes, [0; 32]);
        assert_eq!(replayed.terminal_cancel.bytes, [0; 32]);
        let (display, acknowledgement) = response.parts();
        assert_eq!(replayed.response.display, display);
        assert_eq!(replayed.response.acknowledgement, acknowledgement);
        assert_eq!(
            vault_round_terminal_cancel(terminal.into_token()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn next_request_c_errors_zero_replay_and_review_payloads() {
        let _guard = crate::global_c_abi_test_guard();
        let result = vault_round_acknowledge_hidden(empty_token());
        assert_ne!(result.status, VaultNativeStatus::Ok);
        assert_eq!(result.outcome, 0);
        assert_eq!(result.review.bytes, [0; 32]);
        assert_eq!(result.request_retire.bytes, [0; 32]);
        assert_eq!(result.terminal_cancel.bytes, [0; 32]);
        assert_eq!(result.response.display.bytes, [0; 32]);
        assert_eq!(result.response.acknowledgement.bytes, [0; 32]);
    }
}
