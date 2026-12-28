//! Closed C adapter for the native signing-round owner.

use std::panic::{AssertUnwindSafe, catch_unwind};

#[cfg(test)]
use std::cell::Cell;

use vizor_vault_core::signing_round_verification::SigningRoundLimits;
use vizor_vault_protocol::MAX_QR_FRAME_BYTES;
use zeroize::Zeroizing;

use crate::{
    MAX_OUTPUT_BYTES, OWNER, VaultMobileBuffer,
    native_api::{VaultNativeStatus, VaultNativeToken},
    round_api::{self, RoundHiddenHandle, RoundResponseHandle},
    viewing_api,
};

mod intake;
mod response;
mod review;

pub use intake::{
    vault_custody_round_scan_begin, vault_round_acknowledge_hidden, vault_round_cancel_intake,
    vault_round_scan_frame, vault_round_scan_status, vault_unified_scan_adopt_round,
};
pub use response::{
    vault_round_mark_delivery_lost, vault_round_redisplay, vault_round_response_frame,
};
pub use review::{
    vault_custody_round_finish, vault_custody_round_review, vault_round_abort_prepared,
    vault_round_approve, vault_round_commit_prepared, vault_round_conceal_request,
    vault_round_prepare_hidden, vault_round_prepared_review, vault_round_prepared_state,
    vault_round_rollback, vault_round_terminal_cancel,
};

const FRAME_INCOMPLETE: u32 = 1;
const FRAME_DUPLICATE: u32 = 2;
const FRAME_READY: u32 = 3;

#[cfg(test)]
#[path = "round_abi/prepared_tests.rs"]
mod prepared_tests;

#[cfg(any(target_os = "android", test))]
pub(super) mod prepared_packets;

#[cfg(test)]
pub(crate) use intake::adopt_unified_round_ticket;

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
    pub frame_reply: u32,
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

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_phase() -> u32 {
    catch_result(round_api::flow::phase, || {
        round_api::flow::ROUND_PHASE_CLOSING
    })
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
            frame_reply: 0,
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
    #[cfg(test)]
    pub(crate) fn error(status: VaultNativeStatus) -> Self {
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

#[cfg(test)]
mod tests;
