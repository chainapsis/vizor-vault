//! Public round handles and snapshots with worker-bound payload lifetimes.

use super::*;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundReviewHandle(pub(super) VaultNativeToken);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundTerminalCancelToken(pub(super) VaultNativeToken);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundRequestRetireToken(pub(super) VaultNativeToken);

#[derive(Debug)]
pub struct RoundLease(pub(super) VaultNativeToken);

pub struct RoundApproveResult {
    pub lease: RoundLease,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundResponseHandle {
    pub(super) handle: VaultNativeToken,
    pub(super) acknowledgement: VaultNativeToken,
}

pub struct RoundFinishResult {
    pub response: RoundResponseHandle,
}

pub struct RoundBegin {
    pub(super) review: RoundReviewHandle,
    pub(super) request_retire: RoundRequestRetireToken,
    pub(super) terminal_cancel: RoundTerminalCancelToken,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundScanHandle(pub(super) VaultNativeToken);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundHiddenHandle(pub(super) VaultNativeToken);

pub struct RoundScanBegin {
    pub scan: RoundScanHandle,
    pub replacement_candidate: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundScanFrameStatus {
    Refused {
        reply: u32,
    },
    Incomplete {
        unique_fragments: u32,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: u32,
        expected_fragments: u32,
    },
    RequestReady {
        unique_fragments: u32,
        expected_fragments: u32,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundScanFrameResult {
    pub status: RoundScanFrameStatus,
    pub reply: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundScanPhase {
    Collecting,
    Receiving,
    AwaitingCameraStop,
    AwaitingHiddenAcknowledgement,
    Preparing,
}

pub struct RoundScanStatus {
    pub phase: RoundScanPhase,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
}

pub struct RoundHiddenResult {
    pub hidden: RoundHiddenHandle,
}

pub struct RoundReplayResult {
    pub response: RoundResponseHandle,
}

pub enum RoundHiddenOutcome {
    Reviewed(RoundBegin),
    ReviewedReplacement(RoundBegin),
    Replay(RoundReplayResult),
}

impl RoundBegin {
    pub(crate) fn into_tokens(self) -> (VaultNativeToken, VaultNativeToken, VaultNativeToken) {
        (
            self.review.into_token(),
            self.request_retire.into_token(),
            self.terminal_cancel.into_token(),
        )
    }

    pub fn review(&self) -> &RoundReviewHandle {
        &self.review
    }

    pub fn terminal_cancel(&self) -> &RoundTerminalCancelToken {
        &self.terminal_cancel
    }

    pub fn request_retire(&self) -> &RoundRequestRetireToken {
        &self.request_retire
    }
}

macro_rules! impl_round_token {
    ($type:ty) => {
        impl $type {
            pub(crate) fn from_token(token: VaultNativeToken) -> Self {
                Self(token)
            }
            pub(crate) fn into_token(self) -> VaultNativeToken {
                self.0
            }
        }
    };
}

impl_round_token!(RoundReviewHandle);
impl_round_token!(RoundTerminalCancelToken);
impl_round_token!(RoundRequestRetireToken);
impl_round_token!(RoundScanHandle);
impl RoundHiddenHandle {
    pub(crate) fn from_token(token: VaultNativeToken) -> Self {
        Self(token)
    }
    #[cfg(test)]
    pub(crate) fn into_token(self) -> VaultNativeToken {
        self.0
    }
}

impl_round_token!(RoundLease);

impl RoundLease {
    pub fn as_bytes(&self) -> &[u8; HANDLE_BYTES] {
        &self.0.bytes
    }
}

impl RoundResponseHandle {
    pub(crate) const fn from_parts(
        handle: VaultNativeToken,
        acknowledgement: VaultNativeToken,
    ) -> Self {
        Self {
            handle,
            acknowledgement,
        }
    }

    pub(crate) fn parts(self) -> (VaultNativeToken, VaultNativeToken) {
        (self.handle, self.acknowledgement)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundDeliveryState {
    AwaitingExplicitAcknowledgement,
    Completed,
    DeliveryLost,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundResponseGeometry {
    pub canonical_bytes: usize,
    pub fragment_count: usize,
    /// Pre-sign projection when returned from review; exact renderer result
    /// after signing. The pre-sign value is informational because the primary
    /// fragment CRC can change its encoded width with real signatures.
    pub max_qr_side: Option<usize>,
    /// Bytes retained by the QR module payloads and frame records. The final
    /// JSON envelope is checked separately by the real response renderer.
    pub qr_payload_bytes: Option<usize>,
}

pub struct RoundReviewSnapshot {
    pub(super) data: Option<Arc<RoundReviewData>>,
    pub(super) claim: Option<RoundWorkerClaim>,
}

pub struct RoundResponseSnapshot {
    pub(super) data: Option<Zeroizing<Vec<u8>>>,
    pub(super) claim: Option<RoundWorkerClaim>,
}

pub struct RoundResponseFrameSnapshot {
    pub(super) frame: Option<display::SigningRoundQrFrame>,
    pub(super) claim: Option<RoundWorkerClaim>,
    pub(super) index: usize,
    pub(super) frame_count: usize,
}

impl RoundResponseSnapshot {
    pub fn metadata(&self) -> &[u8] {
        self.data.as_deref().map_or(&[], Vec::as_slice)
    }
}

impl RoundResponseFrameSnapshot {
    pub fn modules(&self) -> &[u8] {
        self.frame
            .as_ref()
            .map_or(&[], |frame| frame.modules.as_slice())
    }

    pub fn side(&self) -> usize {
        self.frame.as_ref().map_or(0, |frame| frame.side)
    }

    pub const fn index(&self) -> usize {
        self.index
    }

    pub const fn frame_count(&self) -> usize {
        self.frame_count
    }
}

impl Drop for RoundResponseSnapshot {
    fn drop(&mut self) {
        drop(self.data.take());
        drop(self.claim.take());
    }
}

impl Drop for RoundResponseFrameSnapshot {
    fn drop(&mut self) {
        drop(self.frame.take());
        drop(self.claim.take());
    }
}

impl RoundReviewSnapshot {
    pub fn review_payload(&self) -> &[u8] {
        &self.data.as_ref().expect("live review snapshot").payload
    }

    pub fn review_json(&self) -> &[u8] {
        &self
            .data
            .as_ref()
            .expect("live review snapshot")
            .review_json
    }

    pub fn review_binding(&self) -> RoundReviewBinding {
        self.data.as_ref().expect("live review snapshot").binding
    }

    pub fn fee_zat(&self) -> u64 {
        self.data.as_ref().expect("live review snapshot").fee_zat
    }

    pub fn total_leaving_zat(&self) -> u64 {
        self.data
            .as_ref()
            .expect("live review snapshot")
            .total_leaving_zat
    }

    pub fn projected_response_geometry(&self) -> RoundResponseGeometry {
        self.data.as_ref().expect("live review snapshot").geometry
    }

    pub fn pools(&self) -> &[SigningRoundPoolReview] {
        &self.data.as_ref().expect("live review snapshot").pools
    }

    pub fn verified_intermediates(&self) -> &[SigningRoundVerifiedIntermediate] {
        &self
            .data
            .as_ref()
            .expect("live review snapshot")
            .verified_intermediates
    }
}

impl Drop for RoundReviewSnapshot {
    fn drop(&mut self) {
        drop(self.data.take());
        drop(self.claim.take());
    }
}

pub struct RoundCandidateHandle(pub(super) VaultNativeToken);
impl_round_token!(RoundCandidateHandle);

pub struct RoundPreparedBegin {
    pub candidate: RoundCandidateHandle,
    pub request_retire: RoundRequestRetireToken,
    pub terminal_cancel: RoundTerminalCancelToken,
    pub binding: RoundReviewBinding,
    pub review_bytes: usize,
    pub replacement: bool,
}

pub enum RoundPreparationOutcome {
    Prepared(RoundPreparedBegin),
    Replay(RoundReplayResult),
}

pub enum RoundPreparedState {
    Prepared,
    Committed(RoundBegin),
    Aborted { retained: bool },
}
