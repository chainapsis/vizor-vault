//! Rust-only owner for one native signing operation across ordered rounds.
//!
//! This module deliberately has no C ABI or global-message admission. Platform
//! activation remains separate later work.

use super::*;
use std::sync::{Arc, Weak};
use vault_core::{
    signing_round_verification::SigningRoundLimits,
    signing_round_verification::SigningRoundPoolReview,
    signing_round_verification::SigningRoundReviewBinding,
    signing_round_verification::SigningRoundVerifiedIntermediate, spend::SpendPolicy,
};
use vault_protocol::{
    AccountCommitment, NetworkId,
    logical_manifest::{LogicalManifestDigest, LogicalOperationId},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundDigest, SigningRoundRequest,
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};
use vault_store::{
    native_operation::CompletedSigningRoundResponse, native_operation::ComputedSigningPrefix,
    native_operation::NativeSigningRoundOperation, native_operation::PreparedSigningRound,
    native_vault::VaultProcessViewingIdentity,
};
use zeroize::Zeroizing;

#[cfg(test)]
use vault_protocol::signing_round::SigningRoundResponse;

mod carrier;
mod intake;
mod response;
mod retirement;
mod signing;

pub use carrier::RoundReviewBinding;
use carrier::{
    RoundOperation, RoundPrefix, RoundPrepared, RoundReassembler, RoundReceived, RoundRequest,
    RoundResponse,
};
pub(crate) use intake::scan_begin_supported;
pub use intake::{
    acknowledge_hidden, camera_stopped, cancel_intake, scan_begin, scan_frame, scan_status,
};
pub(super) use intake::{adopt_unified_supported_locked, replay_unified_first_fragment};
pub use response::{
    conceal_request, mark_delivery_lost, redisplay, response_frame, terminal_cancel,
};
#[cfg(test)]
pub(super) use retirement::closing_identity;
pub(super) use retirement::{
    begin_lifecycle_retirement, preflight_lifecycle_retirement, retire_for_lifecycle,
};
pub(crate) use signing::approve_observed;
pub use signing::{
    approve, finish, prepare_continuation, prepare_round_zero, review, rollback_authorization,
};

#[cfg(test)]
use intake::classify_staged_request;
use retirement::{finish_exact_retirement, retire_for_request_loss};
use signing::{PreparationWork, complete_preparation, complete_staged_preparation};

#[cfg(test)]
#[derive(Default)]
struct SigningPauseState {
    armed: bool,
    reached: bool,
    released: bool,
}

#[cfg(test)]
static SIGNING_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> = OnceLock::new();

#[cfg(test)]
static REDISPLAY_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> = OnceLock::new();

#[cfg(test)]
static RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static RETIREMENT_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static DELIVERY_LOSS_RETIREMENT_DROP_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

#[cfg(test)]
static PUBLICATION_RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static FINISH_AUTHORIZATION_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static FINISH_PUBLICATION_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static EXACT_GUARD_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static PREPARE_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static PREPARE_REPLY_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static ROUND_PROJECTION_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
thread_local! {
    static PROJECTED_RESPONSE_GEOMETRY_OVERRIDE: std::cell::RefCell<Option<(usize, usize)>> =
        const { std::cell::RefCell::new(None) };
    static COMPLETED_RESPONSE_OVERRIDE: std::cell::RefCell<Option<SigningRoundResponse>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
static APPROVE_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static LIFECYCLE_RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static INTAKE_RECEIVE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static INTAKE_FRAME_REPLY_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static INTAKE_FRAME_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static STAGE_ROLLBACK_DRAIN_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static STAGE_DETACHED_PAYLOAD_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static REPLAY_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static REPLAY_BUDGET_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
std::thread_local! {
    static WORKER_PAYLOAD_PROBES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
    static WORKER_DRAIN_VIOLATIONS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
struct WorkerPayloadProbe;

#[cfg(not(test))]
struct WorkerPayloadProbe;

#[cfg(test)]
impl WorkerPayloadProbe {
    fn new() -> Self {
        WORKER_PAYLOAD_PROBES.with(|count| count.set(count.get() + 1));
        Self
    }
}

#[cfg(not(test))]
impl WorkerPayloadProbe {
    fn new() -> Self {
        Self
    }
}

#[cfg(test)]
impl Drop for WorkerPayloadProbe {
    fn drop(&mut self) {
        WORKER_PAYLOAD_PROBES.with(|count| count.set(count.get().checked_sub(1).unwrap()));
    }
}

#[cfg(not(test))]
impl Drop for WorkerPayloadProbe {
    fn drop(&mut self) {}
}

#[cfg(test)]
fn pause_before_publication_for_test() {
    let (state, wake) = SIGNING_PAUSE
        .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = SigningPauseState::default();
}

#[cfg(test)]
fn pause_before_round_projection_for_test() {
    pause_cleanup_once_for_test(&ROUND_PROJECTION_PAUSE);
}

#[cfg(test)]
fn pause_before_redisplay_fence_for_test() {
    let (state, wake) = REDISPLAY_PAUSE
        .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = SigningPauseState::default();
}

#[cfg(test)]
fn pause_cleanup_once_for_test(
    pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
) {
    let (state, wake) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.armed = false;
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = SigningPauseState::default();
}

#[cfg(test)]
pub(super) fn pause_before_lifecycle_final_fence_for_test() {
    pause_cleanup_once_for_test(&RETIREMENT_FINAL_FENCE_PAUSE);
}

#[cfg(test)]
pub(super) fn pause_before_lifecycle_retirement_drop_for_test() {
    pause_cleanup_once_for_test(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundReviewHandle(VaultNativeToken);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundTerminalCancelToken(VaultNativeToken);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundRequestRetireToken(VaultNativeToken);

#[derive(Debug)]
pub struct RoundLease(VaultNativeToken);

pub struct RoundApproveResult {
    pub lease: RoundLease,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundResponseHandle {
    handle: VaultNativeToken,
    acknowledgement: VaultNativeToken,
}

pub struct RoundFinishResult {
    pub response: RoundResponseHandle,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

pub struct RoundBegin {
    review: RoundReviewHandle,
    request_retire: RoundRequestRetireToken,
    terminal_cancel: RoundTerminalCancelToken,
    lifetime_kind: u32,
    remaining_ms: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundScanHandle(VaultNativeToken);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoundHiddenHandle(VaultNativeToken);

pub struct RoundScanBegin {
    pub scan: RoundScanHandle,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
    pub staged_final_candidate: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundScanFrameStatus {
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

pub struct RoundScanFrameResult {
    pub status: RoundScanFrameStatus,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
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
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

pub struct RoundHiddenResult {
    pub hidden: RoundHiddenHandle,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

pub struct RoundReplayResult {
    pub response: RoundResponseHandle,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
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

    pub const fn remaining_ms(&self) -> u32 {
        self.remaining_ms
    }

    pub const fn lifetime_kind(&self) -> u32 {
        self.lifetime_kind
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
impl_round_token!(RoundHiddenHandle);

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
    ContinuationEligible,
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
    data: Option<Arc<RoundReviewData>>,
    claim: Option<RoundWorkerClaim>,
    lifetime_kind: u32,
    remaining_ms: u32,
}

pub struct RoundResponseSnapshot {
    data: Option<Zeroizing<Vec<u8>>>,
    claim: Option<RoundWorkerClaim>,
    lifetime_kind: u32,
    remaining_ms: u32,
}

pub struct RoundResponseFrameSnapshot {
    frame: Option<display::SigningRoundQrFrame>,
    claim: Option<RoundWorkerClaim>,
    index: usize,
    frame_count: usize,
    lifetime_kind: u32,
    remaining_ms: u32,
}

impl RoundResponseSnapshot {
    pub fn metadata(&self) -> &[u8] {
        self.data.as_deref().map_or(&[], Vec::as_slice)
    }

    pub const fn remaining_ms(&self) -> u32 {
        self.remaining_ms
    }

    pub const fn lifetime_kind(&self) -> u32 {
        self.lifetime_kind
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

    pub const fn remaining_ms(&self) -> u32 {
        self.remaining_ms
    }

    pub const fn lifetime_kind(&self) -> u32 {
        self.lifetime_kind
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
    pub const fn lifetime_kind(&self) -> u32 {
        self.lifetime_kind
    }
    pub const fn remaining_ms(&self) -> u32 {
        self.remaining_ms
    }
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

struct RoundReviewData {
    payload: Zeroizing<Vec<u8>>,
    review_json: Zeroizing<Vec<u8>>,
    binding: RoundReviewBinding,
    fee_zat: u64,
    total_leaving_zat: u64,
    pools: Vec<SigningRoundPoolReview>,
    verified_intermediates: Vec<SigningRoundVerifiedIntermediate>,
    geometry: RoundResponseGeometry,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct RoundRequestIdentity {
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    round_index: u32,
    expected_prefix: Option<AcceptedPrefixDigest>,
    round_digest: SigningRoundDigest,
    first_ordinal: u32,
    end_ordinal: u32,
}

impl RoundRequestIdentity {
    fn from_request(request: &SigningRoundRequest) -> Result<Self, VaultNativeStatus> {
        let first_ordinal = request
            .children()
            .first()
            .ok_or(VaultNativeStatus::BindingMismatch)?
            .global_ordinal();
        let end_ordinal = request
            .children()
            .last()
            .ok_or(VaultNativeStatus::BindingMismatch)?
            .global_ordinal()
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        Ok(Self {
            operation_id: request.operation_id(),
            network: request.network(),
            account_commitment: request.account_commitment(),
            manifest_digest: request.manifest_digest(),
            round_index: request.round_index(),
            expected_prefix: request.expected_prefix_digest(),
            round_digest: request.round_digest(),
            first_ordinal,
            end_ordinal,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct RoundOwnerBinding {
    experimental: crate::experimental_policy::Claim,
    request: RoundRequestIdentity,
    review: RoundReviewBinding,
    prefix: AcceptedPrefixDigest,
    final_round: bool,
}

pub(super) enum RoundSession {
    Intake(Box<RoundIntakeSession>),
    Staging(Box<RoundStagingSession>),
    Active(ActiveRoundSession),
    Responded(RoundRespondedSession),
}

pub(super) struct RoundStagingSession {
    predecessor: RoundRespondedSession,
    fresh_lifetime: qr_lifetime::QrLifetime,
    phase: RoundStagePhase,
}

enum RoundStagePhase {
    Intake(Box<RoundIntakePhase>),
    Preparing(RoundPreparing),
    Closing(RoundStageClosing),
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RoundStageClosing {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    generation: u64,
    predecessor_handle: VaultNativeToken,
    predecessor_acknowledgement: VaultNativeToken,
    predecessor_request_retire: VaultNativeToken,
    predecessor_terminal_cancel: VaultNativeToken,
    predecessor_deadline: Instant,
    predecessor_lifetime: qr_lifetime::QrLifetime,
}

pub(super) struct RoundIntakeSession {
    phase: RoundIntakePhase,
}

enum RoundIntakePhase {
    Collecting(RoundIntakeCollecting),
    Receiving(RoundIntakeReceiving),
    AwaitingCameraStop(RoundIntakeDecoded),
    AwaitingHiddenAcknowledgement(RoundIntakeDecoded),
}

impl RoundIntakePhase {
    fn retained_context(&self) -> Option<&RoundIntakeContext> {
        match self {
            Self::Collecting(value) => Some(&value.context),
            Self::Receiving(_) => None,
            Self::AwaitingCameraStop(value) | Self::AwaitingHiddenAcknowledgement(value) => {
                Some(&value.context)
            }
        }
    }
}

fn stage_phase_scan(phase: &RoundStagePhase) -> Option<&VaultNativeToken> {
    match phase {
        RoundStagePhase::Intake(phase) => Some(match phase.as_ref() {
            RoundIntakePhase::Collecting(value) => &value.context.scan,
            RoundIntakePhase::Receiving(value) => &value.scan,
            RoundIntakePhase::AwaitingCameraStop(value)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => &value.context.scan,
        }),
        RoundStagePhase::Preparing(value) => value.intake_scan.as_ref(),
        RoundStagePhase::Closing(value) => Some(&value.scan),
    }
}

fn stage_phase_request_retire(phase: &RoundStagePhase) -> &VaultNativeToken {
    match phase {
        RoundStagePhase::Intake(phase) => match phase.as_ref() {
            RoundIntakePhase::Collecting(value) => &value.context.request_retire,
            RoundIntakePhase::Receiving(value) => &value.request_retire,
            RoundIntakePhase::AwaitingCameraStop(value)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                &value.context.request_retire
            }
        },
        RoundStagePhase::Preparing(value) => &value.request_retire,
        RoundStagePhase::Closing(value) => &value.request_retire,
    }
}

fn stage_phase_lifetime(phase: &RoundStagePhase) -> qr_lifetime::QrLifetime {
    match phase {
        RoundStagePhase::Intake(phase) => match phase.as_ref() {
            RoundIntakePhase::Collecting(value) => value.context.lifetime,
            RoundIntakePhase::Receiving(value) => value.lifetime,
            RoundIntakePhase::AwaitingCameraStop(value)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.lifetime,
        },
        RoundStagePhase::Preparing(value) => value.lifetime,
        RoundStagePhase::Closing(value) => value.predecessor_lifetime,
    }
}

fn staging_lifetime(staging: &RoundStagingSession) -> qr_lifetime::QrLifetime {
    match &staging.phase {
        RoundStagePhase::Intake(phase) => match phase.as_ref() {
            RoundIntakePhase::AwaitingCameraStop(decoded)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) => {
                match decoded.classification {
                    RoundRequestClassification::Replay | RoundRequestClassification::Successor => {
                        staging.predecessor.value.lifetime
                    }
                    RoundRequestClassification::Replacement => staging.fresh_lifetime,
                    RoundRequestClassification::Ordinary => decoded.context.lifetime,
                }
            }
            _ => stage_phase_lifetime(&staging.phase),
        },
        RoundStagePhase::Preparing(_) if staging.predecessor.value.binding.final_round => {
            staging.fresh_lifetime
        }
        _ => stage_phase_lifetime(&staging.phase),
    }
}

fn stage_requires_live_predecessor(staging: &RoundStagingSession) -> bool {
    if !staging.predecessor.value.binding.final_round {
        return true;
    }
    match &staging.phase {
        RoundStagePhase::Intake(phase) => matches!(
            phase.as_ref(),
            RoundIntakePhase::AwaitingCameraStop(decoded)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded)
                if decoded.classification == RoundRequestClassification::Replay
        ),
        RoundStagePhase::Preparing(_) => false,
        RoundStagePhase::Closing(_) => true,
    }
}

struct RoundIntakeContext {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Arc<VaultProcessViewingIdentity>,
    lineage: ActiveLineage,
    policy: crate::branch_admission::RoundAdmission,
    limits: SigningRoundLimits,
    progress: RoundScanProgress,
}

struct RoundFramePredecessorAnchor {
    published: Weak<AcceptedLogicalPrefix>,
    response: Weak<RoundResponsePayload>,
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    acknowledgement: VaultNativeToken,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
}

impl RoundFramePredecessorAnchor {
    fn new(predecessor: &RoundRespondedSession) -> Self {
        Self {
            published: Arc::downgrade(&predecessor.published),
            response: Arc::downgrade(&predecessor.value.response),
            handle: predecessor.value.handle.clone(),
            request_retire: predecessor.value.request_retire.clone(),
            terminal_cancel: predecessor.value.terminal_cancel.clone(),
            acknowledgement: predecessor.value.acknowledgement.clone(),
            deadline: predecessor.value.deadline,
            lifetime: predecessor.value.lifetime,
            generation: predecessor.value.generation,
            binding: predecessor.value.binding,
        }
    }

    fn matches(&self, predecessor: &RoundRespondedSession) -> bool {
        self.published
            .ptr_eq(&Arc::downgrade(&predecessor.published))
            && self
                .response
                .ptr_eq(&Arc::downgrade(&predecessor.value.response))
            && self.handle == predecessor.value.handle
            && self.request_retire == predecessor.value.request_retire
            && self.terminal_cancel == predecessor.value.terminal_cancel
            && self.acknowledgement == predecessor.value.acknowledgement
            && self.deadline == predecessor.value.deadline
            && self.lifetime == predecessor.value.lifetime
            && self.generation == predecessor.value.generation
            && self.binding == predecessor.value.binding
    }
}

struct RoundFramePublicationAnchor {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Weak<VaultProcessViewingIdentity>,
    predecessor: Option<RoundFramePredecessorAnchor>,
}

impl RoundFramePublicationAnchor {
    fn new(context: &RoundIntakeContext, predecessor: Option<&RoundRespondedSession>) -> Self {
        Self {
            scan: context.scan.clone(),
            request_retire: context.request_retire.clone(),
            terminal_cancel: context.terminal_cancel.clone(),
            deadline: context.deadline,
            lifetime: context.lifetime,
            generation: context.generation,
            origin: context.origin,
            identity: Arc::downgrade(&context.identity),
            predecessor: predecessor.map(RoundFramePredecessorAnchor::new),
        }
    }

    fn matches_context(
        &self,
        viewing: &viewing_api::ViewingOwner,
        context: &RoundIntakeContext,
    ) -> bool {
        self.scan == context.scan
            && self.request_retire == context.request_retire
            && self.terminal_cancel == context.terminal_cancel
            && self.deadline == context.deadline
            && self.lifetime == context.lifetime
            && self.generation == context.generation
            && self.origin == context.origin
            && self.identity.ptr_eq(&Arc::downgrade(&context.identity))
            && context.is_current(viewing)
    }

    fn matches_session(&self, viewing: &viewing_api::ViewingOwner, session: &SessionOwner) -> bool {
        let SessionState::Round(round) = &session.state else {
            return false;
        };
        let (phase, predecessor) = match round.as_ref() {
            RoundSession::Intake(intake) => (&intake.phase, None),
            RoundSession::Staging(staging) => match &staging.phase {
                RoundStagePhase::Intake(phase) => (phase.as_ref(), Some(&staging.predecessor)),
                RoundStagePhase::Preparing(_) | RoundStagePhase::Closing(_) => return false,
            },
            _ => return false,
        };
        let Some(context) = phase.retained_context() else {
            return false;
        };
        self.matches_context(viewing, context)
            && match (&self.predecessor, predecessor) {
                (None, None) => true,
                (Some(expected), Some(current)) => expected.matches(current),
                _ => false,
            }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct RoundScanProgress {
    unique: u32,
    expected: u32,
}

fn completed_progress(previous: RoundScanProgress) -> Result<RoundScanProgress, VaultNativeStatus> {
    if previous.expected == 0 {
        Ok(RoundScanProgress {
            unique: 1,
            expected: 1,
        })
    } else {
        Ok(RoundScanProgress {
            unique: previous
                .unique
                .checked_add(1)
                .ok_or(VaultNativeStatus::ResourceLimit)?,
            expected: previous.expected,
        })
    }
}

struct RoundIntakeCollecting {
    context: RoundIntakeContext,
    reassembler: RoundReassembler,
}

struct RoundIntakeReceiving {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    preserves_eligible_prior: bool,
    progress: RoundScanProgress,
}

struct RoundIntakeDecoded {
    context: RoundIntakeContext,
    request: RoundRequest,
    request_identity: RoundRequestIdentity,
    classification: RoundRequestClassification,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum RoundRequestClassification {
    Ordinary,
    Replay,
    Successor,
    Replacement,
}

pub(super) struct ActiveRoundSession {
    lineage: ActiveLineage,
    phase: ActiveRoundPhase,
}

#[derive(Clone)]
enum ActiveLineage {
    RoundZero,
    Continuation(ContinuationAnchor),
}

#[derive(Clone)]
struct ContinuationAnchor {
    accepted: Arc<AcceptedLogicalPrefix>,
    selected_identity: Arc<VaultProcessViewingIdentity>,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    terminal_cancel: VaultNativeToken,
}

enum ActiveRoundPhase {
    Preparing(RoundPreparing),
    Reviewing(Box<RoundReviewing>),
    Approving(RoundApproving),
    Authorizing(Box<RoundAuthorizing>),
    Signing(RoundSigning),
}

pub(super) struct RoundRespondedSession {
    published: Arc<AcceptedLogicalPrefix>,
    value: RoundResponded,
}

struct RoundPreparing {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    request: RoundRequestIdentity,
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    intake_scan: Option<VaultNativeToken>,
    intake_progress: RoundScanProgress,
}

struct RoundReviewing {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    prepared: RoundPrepared,
    review: Arc<RoundReviewData>,
}

struct RoundApproving {
    reservation: VaultNativeToken,
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
}

struct RoundAuthorizing {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    operation: RoundOperation,
    review: Arc<RoundReviewData>,
    lease: VaultNativeToken,
    expected_geometry: RoundResponseGeometry,
}

struct RoundSigning {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    lease: VaultNativeToken,
    expected_geometry: RoundResponseGeometry,
}

struct RoundResponded {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    acknowledgement: VaultNativeToken,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    response: Arc<RoundResponsePayload>,
}

struct RoundResponsePayload {
    response: RoundResponse,
    metadata: Zeroizing<Vec<u8>>,
    geometry: RoundResponseGeometry,
}

pub(super) struct AcceptedLogicalPrefix {
    prefix: Arc<RoundPrefix>,
    binding: RoundOwnerBinding,
}

pub(super) struct AcceptedPrefixOwner {
    accepted: Arc<AcceptedLogicalPrefix>,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    delivery: RoundDeliveryState,
    lifetime: qr_lifetime::QrLifetime,
}

#[derive(Default)]
struct RoundWorkLedger {
    active: usize,
    faulted: bool,
}

impl RoundWorkLedger {
    fn preflight(&self) -> Result<(), VaultNativeStatus> {
        if self.faulted {
            return Err(VaultNativeStatus::Internal);
        }
        self.active
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        Ok(())
    }

    fn acquire(&mut self) -> Result<(), VaultNativeStatus> {
        self.preflight()?;
        self.acquire_preflighted();
        Ok(())
    }

    fn acquire_preflighted(&mut self) {
        self.active = self
            .active
            .checked_add(1)
            .expect("round work capacity was checked under the owner lock");
    }

    fn release(&mut self) {
        match self.active.checked_sub(1) {
            Some(active) => self.active = active,
            None => self.faulted = true,
        }
    }

    fn is_drained(&self) -> bool {
        self.active == 0 && !self.faulted
    }
}

/// Viewing-bound round state that outlives an individual request phase.
///
/// The live [`RoundSession`] remains in the process-wide [`SessionOwner`] so it
/// stays mutually exclusive with phrase, address, export and unified-scan
/// sessions. Accepted continuation authority, terminal retirement and work
/// drain accounting instead follow the selected viewing generation and are
/// therefore owned here as one runtime.
#[derive(Default)]
pub(super) struct RoundRuntime {
    // Retirement moves this owner out of process-wide storage.
    pub(super) accepted: Option<Box<AcceptedPrefixOwner>>,
    pub(super) closing: Option<ClosingRoundMarker>,
    work: RoundWorkLedger,
}

impl RoundRuntime {
    pub(super) fn worker_count(&self) -> usize {
        self.work.active
    }

    pub(super) fn worker_faulted(&self) -> bool {
        self.work.faulted
    }

    pub(super) fn workers_pending(&self) -> bool {
        self.work.active != 0
    }

    pub(super) fn workers_drained(&self) -> bool {
        self.work.is_drained()
    }

    pub(super) fn preserve_work_from(&mut self, retired: &mut Self) {
        self.work = std::mem::take(&mut retired.work);
    }

    #[cfg(test)]
    pub(super) fn set_worker_count_for_test(&mut self, active: usize) {
        self.work.active = active;
    }

    #[cfg(test)]
    pub(super) fn set_worker_fault_for_test(&mut self, faulted: bool) {
        self.work.faulted = faulted;
    }
}

impl AcceptedPrefixOwner {
    fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.generation == viewing.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && self.selected_identity.as_ref().is_some_and(|expected| {
                viewing_api::selected_identity(viewing)
                    .is_some_and(|current| Arc::ptr_eq(&current, expected))
            })
    }
}

pub(super) struct ClosingRoundMarker {
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    generation: u64,
    owner: ClosingRoundOwner,
    intent: ClosingIntent,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ClosingIntent {
    RequestLoss,
    Terminal,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct ClosingRoundIdentity {
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    generation: u64,
    owner: ClosingRoundOwner,
    intent: ClosingIntent,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) enum ClosingRoundOwner {
    Intake(VaultNativeToken),
    Operation(LogicalOperationId),
}

impl From<&ClosingRoundMarker> for ClosingRoundIdentity {
    fn from(value: &ClosingRoundMarker) -> Self {
        Self {
            request_retire: value.request_retire.clone(),
            terminal_cancel: value.terminal_cancel.clone(),
            generation: value.generation,
            owner: value.owner.clone(),
            intent: value.intent,
        }
    }
}

pub(super) struct RoundWorkerClaim {
    authorization: Option<viewing_api::SelectedAuthorizationClaim>,
    identity: Option<Arc<VaultProcessViewingIdentity>>,
    drain: Option<RoundDrainClaim>,
}

struct RoundDrainClaim;

impl RoundDrainClaim {
    fn acquire(viewing: &mut viewing_api::ViewingOwner) -> Result<Self, VaultNativeStatus> {
        viewing.round.work.acquire()?;
        Ok(Self)
    }

    fn acquire_preflighted(runtime: &mut RoundRuntime) -> Self {
        runtime.work.acquire_preflighted();
        Self
    }
}

impl Drop for RoundDrainClaim {
    fn drop(&mut self) {
        viewing_api::cleanup_lock().round.work.release();
        viewing_api::pay_retirement_owed();
    }
}

struct RedisplayWorker {
    response: Option<Arc<RoundResponsePayload>>,
    payload_probe: Option<WorkerPayloadProbe>,
    claim: Option<RoundWorkerClaim>,
}

impl RedisplayWorker {
    fn new(response: Arc<RoundResponsePayload>, claim: RoundWorkerClaim) -> Self {
        Self {
            response: Some(response),
            payload_probe: Some(WorkerPayloadProbe::new()),
            claim: Some(claim),
        }
    }

    fn response(&self) -> &Arc<RoundResponsePayload> {
        self.response.as_ref().expect("redisplay retains response")
    }

    fn into_claim(mut self) -> RoundWorkerClaim {
        drop(self.response.take());
        drop(self.payload_probe.take());
        self.claim.take().expect("redisplay retains worker claim")
    }
}

impl Drop for RedisplayWorker {
    fn drop(&mut self) {
        drop(self.response.take());
        drop(self.payload_probe.take());
        drop(self.claim.take());
    }
}

impl Drop for RoundWorkerClaim {
    fn drop(&mut self) {
        drop(self.authorization.take());
        drop(self.identity.take());
        #[cfg(test)]
        WORKER_PAYLOAD_PROBES.with(|payloads| {
            if payloads.get() != 0 {
                WORKER_DRAIN_VIOLATIONS.with(|violations| {
                    violations.set(violations.get() + 1);
                });
            }
        });
        drop(self.drain.take());
    }
}

fn arm_worker(
    viewing: &mut viewing_api::ViewingOwner,
    identity: Arc<VaultProcessViewingIdentity>,
    authorization: Option<viewing_api::SelectedAuthorizationClaim>,
) -> Result<RoundWorkerClaim, VaultNativeStatus> {
    let drain = RoundDrainClaim::acquire(viewing)?;
    Ok(RoundWorkerClaim {
        authorization,
        identity: Some(identity),
        drain: Some(drain),
    })
}

#[cfg(test)]
pub(super) fn arm_worker_for_test(
    viewing: &mut viewing_api::ViewingOwner,
    identity: Arc<VaultProcessViewingIdentity>,
    authorization: Option<viewing_api::SelectedAuthorizationClaim>,
) -> RoundWorkerClaim {
    arm_worker(viewing, identity, authorization).unwrap()
}

impl RoundWorkerClaim {
    fn identity(&self) -> &Arc<VaultProcessViewingIdentity> {
        self.identity
            .as_ref()
            .expect("worker retains selected identity")
    }

    fn authorization(&self) -> &viewing_api::SelectedAuthorizationClaim {
        self.authorization
            .as_ref()
            .expect("signing worker retains selected authorization")
    }
}

fn map_geometry(value: display::SigningRoundResponseGeometry) -> RoundResponseGeometry {
    RoundResponseGeometry {
        canonical_bytes: value.canonical_bytes,
        fragment_count: value.fragment_count,
        max_qr_side: Some(value.max_side),
        qr_payload_bytes: Some(value.qr_payload_bytes),
    }
}

fn deadline(opened_at: Instant) -> Result<Instant, VaultNativeStatus> {
    opened_at
        .checked_add(SESSION_TIMEOUT)
        .ok_or(VaultNativeStatus::ResourceLimit)
}

fn not_expired(value: Instant) -> Result<(), VaultNativeStatus> {
    if Instant::now() >= value {
        Err(VaultNativeStatus::Expired)
    } else {
        Ok(())
    }
}

fn not_expired_lifetime(value: qr_lifetime::QrLifetime) -> Result<(), VaultNativeStatus> {
    if value.is_expired() {
        Err(VaultNativeStatus::Expired)
    } else {
        Ok(())
    }
}

fn expire_round_if_needed() -> Result<bool, VaultNativeStatus> {
    let staged_expiry = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let stage_action = match &session.state {
            SessionState::Round(round) => match round.as_ref() {
                RoundSession::Staging(staging) => {
                    let replacement =
                        accepted_owner_replaced(&viewing, &staging.predecessor.published);
                    let predecessor_expired = staging.predecessor.value.lifetime.is_expired();
                    let stage_expired = staging_lifetime(staging).is_expired();
                    match &staging.phase {
                        RoundStagePhase::Closing(expected)
                            if replacement && predecessor_expired =>
                        {
                            Some((None, Some(expected.clone())))
                        }
                        phase
                            if replacement && predecessor_expired
                                || !predecessor_expired && stage_expired =>
                        {
                            stage_phase_scan(phase)
                                .cloned()
                                .map(|scan| (Some(scan), None))
                        }
                        _ => None,
                    }
                }
                _ => None,
            },
            _ => None,
        };
        match stage_action {
            Some((Some(scan), None)) => Some(begin_stage_rollback_locked(
                &mut viewing,
                &mut session,
                scan,
            )?),
            Some((None, Some(expected))) => Some(StageRollbackCleanup::Finalizer { expected }),
            _ => None,
        }
    };
    if let Some(cleanup) = staged_expiry {
        finish_stage_cleanup(cleanup);
        return Ok(true);
    }
    let (retirement, expected) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let expired = match &session.state {
            SessionState::Round(round) => round.is_expired(Instant::now()),
            _ => false,
        };
        if !expired {
            return Ok(false);
        }
        let retirement = retire_for_request_loss(&mut viewing, &mut session)?;
        let expected = viewing
            .round
            .closing
            .as_ref()
            .map(ClosingRoundIdentity::from);
        (retirement, expected)
    };
    drop(retirement);
    if let Some(expected) = expected
        && matches!(expected.owner, ClosingRoundOwner::Intake(_))
    {
        let mut viewing = viewing_api::healthy_lock()?;
        if viewing.round.worker_count() == 0 && !viewing.round.worker_faulted() {
            let _ = finish_exact_retirement(&mut viewing, expected)?;
        }
    }
    Ok(true)
}

fn map_prepare(
    error: vault_core::signing_round_verification::SigningRoundPrepareError,
) -> VaultNativeStatus {
    use vault_core::signing_round_verification::SigningRoundPrepareError;
    match error {
        SigningRoundPrepareError::Binding => VaultNativeStatus::BindingMismatch,
        SigningRoundPrepareError::MixedPurpose => VaultNativeStatus::MixedPurpose,
        SigningRoundPrepareError::NotRoundZero => VaultNativeStatus::RoundContinuationUnavailable,
        SigningRoundPrepareError::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
        SigningRoundPrepareError::UnsupportedSapling => VaultNativeStatus::UnsupportedSapling,
        SigningRoundPrepareError::ExternalSaplingRecipient => {
            VaultNativeStatus::ExternalSaplingRecipient
        }
        SigningRoundPrepareError::OrchardInflow => VaultNativeStatus::OrchardInflow,
        SigningRoundPrepareError::SaplingNewFunds => VaultNativeStatus::SaplingNewFunds,
        SigningRoundPrepareError::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        SigningRoundPrepareError::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
        SigningRoundPrepareError::ResourceLimit | SigningRoundPrepareError::Arithmetic => {
            VaultNativeStatus::ResourceLimit
        }
        _ => VaultNativeStatus::InvalidInput,
    }
}

fn map_projection(
    error: vault_core::signing_round_verification::SigningRoundProjectionError,
) -> VaultNativeStatus {
    use vault_core::signing_round_verification::SigningRoundProjectionError;
    match error {
        SigningRoundProjectionError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        SigningRoundProjectionError::Protocol => VaultNativeStatus::ResponseLimit,
    }
}

fn validate_projected_response_fragment_count(
    fragment_count: usize,
    limit: display::ResponseLimit,
) -> Result<(), VaultNativeStatus> {
    if fragment_count > limit.frames {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    Ok(())
}

fn validate_projected_response_geometry(
    bytes: usize,
    fragments: usize,
    limit: display::ResponseLimit,
) -> Result<(), VaultNativeStatus> {
    if bytes == 0
        || bytes > limit.bytes
        || fragments != bytes.div_ceil(display::SPEND_RESPONSE_FRAGMENT_BYTES)
    {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    validate_projected_response_fragment_count(fragments, limit)
}

fn projected_response_geometry(canonical_bytes: usize, fragment_count: usize) -> (usize, usize) {
    #[cfg(test)]
    if let Some(overridden) = PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.take()) {
        return overridden;
    }
    (canonical_bytes, fragment_count)
}

fn map_finish(error: vault_store::native_operation::SigningRoundFinishError) -> VaultNativeStatus {
    use vault_store::native_operation::SigningRoundFinishError;
    match error {
        SigningRoundFinishError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        SigningRoundFinishError::LeaseMismatch => VaultNativeStatus::InvalidLease,
        SigningRoundFinishError::IdentityMismatch
        | SigningRoundFinishError::Revalidation
        | SigningRoundFinishError::BindingMismatch => VaultNativeStatus::BindingMismatch,
        SigningRoundFinishError::Signing | SigningRoundFinishError::Protocol => {
            VaultNativeStatus::SigningFailed
        }
    }
}

enum StageRollbackCleanup {
    Stage {
        payload: Box<CountedStageRollbackPayload>,
        expected: RoundStageClosing,
    },
    Finalizer {
        expected: RoundStageClosing,
    },
    DetachedReplacement(CountedDetachedStaging),
    Retirement {
        retirement: Box<RoundRetirement>,
        expected: ClosingRoundIdentity,
    },
}

struct CountedStageRollbackPayload {
    detached: Option<RoundStagePhase>,
    probe: Option<WorkerPayloadProbe>,
    claim: Option<RoundWorkerClaim>,
}

impl CountedStageRollbackPayload {
    fn new(detached: RoundStagePhase, claim: RoundWorkerClaim) -> Self {
        Self {
            detached: Some(detached),
            probe: Some(WorkerPayloadProbe::new()),
            claim: Some(claim),
        }
    }
}

impl Drop for CountedStageRollbackPayload {
    fn drop(&mut self) {
        drop(self.detached.take());
        drop(self.probe.take());
        drop(self.claim.take());
    }
}

fn begin_stage_rollback_locked(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    expected_scan: VaultNativeToken,
) -> Result<StageRollbackCleanup, VaultNativeStatus> {
    let SessionState::Round(round) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    let RoundSession::Staging(staging) = round.as_ref() else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if stage_phase_scan(&staging.phase) != Some(&expected_scan) {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    if matches!(staging.phase, RoundStagePhase::Closing(_)) {
        return Err(VaultNativeStatus::Pending);
    }
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let accepted_current = viewing.round.accepted.as_ref().is_some_and(|accepted| {
        accepted.is_current(viewing)
            && accepted.request_retire == staging.predecessor.value.request_retire
            && accepted.terminal_cancel == staging.predecessor.value.terminal_cancel
            && Arc::ptr_eq(&accepted.accepted, &staging.predecessor.published)
    });
    if accepted_owner_replaced(viewing, &staging.predecessor.published) {
        let cleanup_identity =
            viewing_api::selected_identity(viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let cleanup_claim = arm_worker(viewing, cleanup_identity, None)?;
        let staging = detach_exact_staging_session(session);
        return Ok(StageRollbackCleanup::DetachedReplacement(
            CountedDetachedStaging::new(staging, cleanup_claim),
        ));
    }
    if !accepted_current || staging.predecessor.value.lifetime.is_expired() {
        let retirement =
            retire_for_lifecycle(viewing, session)?.ok_or(VaultNativeStatus::Internal)?;
        let expected = viewing
            .round
            .closing
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(VaultNativeStatus::Internal)?;
        return Ok(StageRollbackCleanup::Retirement {
            retirement: Box::new(retirement),
            expected,
        });
    }
    let cleanup_identity =
        viewing_api::selected_identity(viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let cleanup_claim = arm_worker(viewing, cleanup_identity, None)?;
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::Round(round) = state else {
        unreachable!("validated staged round")
    };
    let RoundSession::Staging(staging) = *round else {
        unreachable!("validated staged round")
    };
    let RoundStagingSession {
        predecessor,
        fresh_lifetime,
        phase,
    } = *staging;
    let expected = RoundStageClosing {
        scan: expected_scan,
        request_retire: stage_phase_request_retire(&phase).clone(),
        generation: predecessor.value.generation,
        predecessor_handle: predecessor.value.handle.clone(),
        predecessor_acknowledgement: predecessor.value.acknowledgement.clone(),
        predecessor_request_retire: predecessor.value.request_retire.clone(),
        predecessor_terminal_cancel: predecessor.value.terminal_cancel.clone(),
        predecessor_deadline: predecessor.value.deadline,
        predecessor_lifetime: predecessor.value.lifetime,
    };
    session.state = SessionState::Round(Box::new(RoundSession::Staging(Box::new(
        RoundStagingSession {
            predecessor,
            fresh_lifetime,
            phase: RoundStagePhase::Closing(expected.clone()),
        },
    ))));
    Ok(StageRollbackCleanup::Stage {
        payload: Box::new(CountedStageRollbackPayload::new(phase, cleanup_claim)),
        expected,
    })
}

struct CountedDetachedStaging {
    staging: Option<Box<RoundStagingSession>>,
    probe: Option<WorkerPayloadProbe>,
    claim: Option<RoundWorkerClaim>,
}

impl CountedDetachedStaging {
    fn new(staging: Box<RoundStagingSession>, claim: RoundWorkerClaim) -> Self {
        Self {
            staging: Some(staging),
            probe: Some(WorkerPayloadProbe::new()),
            claim: Some(claim),
        }
    }
}

impl Drop for CountedDetachedStaging {
    fn drop(&mut self) {
        drop(self.staging.take());
        drop(self.probe.take());
        drop(self.claim.take());
    }
}

enum StageRollbackFinish {
    Restored,
    Pending,
    DetachedReplacement(CountedDetachedStaging),
}

fn accepted_owner_replaced(
    viewing: &viewing_api::ViewingOwner,
    published: &Arc<AcceptedLogicalPrefix>,
) -> bool {
    viewing.round.closing.is_none()
        && viewing
            .round
            .accepted
            .as_ref()
            .is_some_and(|accepted| !Arc::ptr_eq(&accepted.accepted, published))
}

fn finish_stage_rollback(
    expected: &RoundStageClosing,
) -> Result<StageRollbackFinish, VaultNativeStatus> {
    let mut viewing = viewing_api::healthy_lock()?;
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if viewing.round.worker_count() != 0 {
        return Ok(StageRollbackFinish::Pending);
    }
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let SessionState::Round(round) = &session.state else {
        return Ok(StageRollbackFinish::Pending);
    };
    let RoundSession::Staging(staging) = round.as_ref() else {
        return Ok(StageRollbackFinish::Pending);
    };
    if !matches!(&staging.phase, RoundStagePhase::Closing(current) if current == expected)
        || staging.predecessor.value.handle != expected.predecessor_handle
        || staging.predecessor.value.acknowledgement != expected.predecessor_acknowledgement
        || staging.predecessor.value.request_retire != expected.predecessor_request_retire
        || staging.predecessor.value.terminal_cancel != expected.predecessor_terminal_cancel
        || staging.predecessor.value.deadline != expected.predecessor_deadline
        || staging.predecessor.value.lifetime != expected.predecessor_lifetime
        || staging.predecessor.value.generation != expected.generation
    {
        return Ok(StageRollbackFinish::Pending);
    }
    if accepted_owner_replaced(&viewing, &staging.predecessor.published) {
        let cleanup_identity = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let cleanup_claim = arm_worker(&mut viewing, cleanup_identity, None)?;
        let staging = detach_exact_staging_session(&mut session);
        return Ok(StageRollbackFinish::DetachedReplacement(
            CountedDetachedStaging::new(staging, cleanup_claim),
        ));
    }
    let current = viewing.round.accepted.as_ref().is_some_and(|accepted| {
        accepted.is_current(&viewing)
            && accepted.request_retire == staging.predecessor.value.request_retire
            && accepted.terminal_cancel == staging.predecessor.value.terminal_cancel
            && Arc::ptr_eq(&accepted.accepted, &staging.predecessor.published)
    });
    if !current || staging.predecessor.value.lifetime.is_expired() {
        let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
        let marker = viewing
            .round
            .closing
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(VaultNativeStatus::Internal)?;
        drop(session);
        drop(viewing);
        drop(retirement);
        let mut viewing = viewing_api::healthy_lock()?;
        let _ = finish_exact_retirement(&mut viewing, marker)?;
        return Ok(StageRollbackFinish::Pending);
    }
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::Round(round) = state else {
        unreachable!()
    };
    let RoundSession::Staging(staging) = *round else {
        unreachable!()
    };
    session.state = SessionState::Round(Box::new(RoundSession::Responded(staging.predecessor)));
    Ok(StageRollbackFinish::Restored)
}

fn finish_stage_escalation(expected: RoundStageClosing) -> Result<bool, VaultNativeStatus> {
    let mut viewing = viewing_api::healthy_lock()?;
    let Some(current) = viewing.round.closing.as_ref() else {
        return Ok(false);
    };
    if current.generation != expected.generation
        || current.request_retire != expected.request_retire
        || current.terminal_cancel != expected.predecessor_terminal_cancel
    {
        return Ok(false);
    }
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    Ok(viewing.round.clear_matched_marker_if_drained())
}

fn finalize_stage_cleanup(expected: RoundStageClosing) -> Result<bool, VaultNativeStatus> {
    match finish_stage_rollback(&expected)? {
        StageRollbackFinish::Restored => Ok(true),
        StageRollbackFinish::DetachedReplacement(detached) => {
            drop(detached);
            Ok(false)
        }
        StageRollbackFinish::Pending => {
            let _ = finish_stage_escalation(expected)?;
            Ok(false)
        }
    }
}

fn finish_stage_cleanup(cleanup: StageRollbackCleanup) {
    match cleanup {
        StageRollbackCleanup::Stage { payload, expected } => {
            drop(payload);
            let _ = finalize_stage_cleanup(expected);
        }
        StageRollbackCleanup::Finalizer { expected } => {
            let _ = finalize_stage_cleanup(expected);
        }
        StageRollbackCleanup::DetachedReplacement(staging) => drop(staging),
        StageRollbackCleanup::Retirement {
            retirement,
            expected,
        } => {
            drop(retirement);
            if let Ok(mut viewing) = viewing_api::healthy_lock() {
                let _ = finish_exact_retirement(&mut viewing, expected);
            }
        }
    }
}

struct ExactStageGuard {
    scan: VaultNativeToken,
    handle: VaultNativeToken,
    request: RoundRequestIdentity,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    deadline: Instant,
    generation: u64,
    predecessor_handle: VaultNativeToken,
    predecessor_acknowledgement: VaultNativeToken,
    predecessor_request_retire: VaultNativeToken,
    predecessor_terminal_cancel: VaultNativeToken,
    predecessor_deadline: Instant,
    predecessor_generation: u64,
    predecessor_published: Option<Arc<AcceptedLogicalPrefix>>,
    predecessor_response: Option<Arc<RoundResponsePayload>>,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    origin: viewing_api::SelectedOrigin,
    claim: Option<RoundWorkerClaim>,
    armed: bool,
}

enum ExactStageGuardCleanup {
    Shared(Box<StageRollbackCleanup>),
    DetachedStaleStage(Box<RoundStagingSession>),
}

fn detach_exact_staging_session(session: &mut SessionOwner) -> Box<RoundStagingSession> {
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::Round(round) = state else {
        unreachable!("validated staged round")
    };
    let RoundSession::Staging(staging) = *round else {
        unreachable!("validated staged round")
    };
    staging
}

impl ExactStageGuard {
    fn new(
        scan: VaultNativeToken,
        handle: VaultNativeToken,
        claim: RoundWorkerClaim,
    ) -> Result<Self, VaultNativeStatus> {
        let viewing = viewing_api::healthy_lock()?;
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundStagePhase::Preparing(preparing) = &staging.phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if preparing.handle != handle || preparing.intake_scan.as_ref() != Some(&scan) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        let selected_identity = accepted
            .selected_identity
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        Ok(Self {
            scan,
            handle,
            request: preparing.request,
            request_retire: preparing.request_retire.clone(),
            terminal_cancel: preparing.terminal_cancel.clone(),
            opened_at: preparing.opened_at,
            deadline: preparing.deadline,
            generation: preparing.generation,
            predecessor_handle: staging.predecessor.value.handle.clone(),
            predecessor_acknowledgement: staging.predecessor.value.acknowledgement.clone(),
            predecessor_request_retire: staging.predecessor.value.request_retire.clone(),
            predecessor_terminal_cancel: staging.predecessor.value.terminal_cancel.clone(),
            predecessor_deadline: staging.predecessor.value.deadline,
            predecessor_generation: staging.predecessor.value.generation,
            predecessor_published: Some(Arc::clone(&staging.predecessor.published)),
            predecessor_response: Some(Arc::clone(&staging.predecessor.value.response)),
            selected_identity: Some(Arc::clone(selected_identity)),
            origin: accepted.origin,
            claim: Some(claim),
            armed: true,
        })
    }

    fn claim(&self) -> &RoundWorkerClaim {
        self.claim.as_ref().expect("stage guard retains claim")
    }

    fn disarm(mut self) -> RoundWorkerClaim {
        self.armed = false;
        drop(self.predecessor_published.take());
        drop(self.predecessor_response.take());
        drop(self.selected_identity.take());
        self.claim.take().expect("stage guard retains claim")
    }
}

impl Drop for ExactStageGuard {
    fn drop(&mut self) {
        if !self.armed {
            return;
        }
        let cleanup = (|| {
            let mut viewing = viewing_api::healthy_lock().ok()?;
            let mut session = OWNER
                .get_or_init(|| Mutex::new(SessionOwner::default()))
                .lock()
                .ok()?;
            let SessionState::Round(round) = &session.state else {
                return None;
            };
            let RoundSession::Staging(staging) = round.as_ref() else {
                return None;
            };
            let exact_preparing = matches!(&staging.phase, RoundStagePhase::Preparing(preparing)
                if preparing.handle == self.handle
                    && preparing.intake_scan.as_ref() == Some(&self.scan)
                    && preparing.request == self.request
                    && preparing.request_retire == self.request_retire
                    && preparing.terminal_cancel == self.terminal_cancel
                    && preparing.opened_at == self.opened_at
                    && preparing.deadline == self.deadline
                    && preparing.generation == self.generation);
            let exact_closing = matches!(&staging.phase, RoundStagePhase::Closing(closing)
                if closing.scan == self.scan
                    && closing.request_retire == self.request_retire
                    && closing.predecessor_handle == self.predecessor_handle
                    && closing.predecessor_acknowledgement == self.predecessor_acknowledgement);
            if (!exact_preparing && !exact_closing)
                || staging.predecessor.value.handle != self.predecessor_handle
                || staging.predecessor.value.acknowledgement != self.predecessor_acknowledgement
                || staging.predecessor.value.request_retire != self.predecessor_request_retire
                || staging.predecessor.value.terminal_cancel != self.predecessor_terminal_cancel
                || staging.predecessor.value.deadline != self.predecessor_deadline
                || staging.predecessor.value.generation != self.predecessor_generation
                || !self
                    .predecessor_published
                    .as_ref()
                    .is_some_and(|published| Arc::ptr_eq(&staging.predecessor.published, published))
                || !Arc::ptr_eq(
                    &staging.predecessor.value.response,
                    self.predecessor_response.as_ref()?,
                )
            {
                return None;
            }
            let selected = viewing_api::selected_identity(&viewing);
            let origin = viewing_api::selected_origin(&viewing);
            let accepted_owner_replaced = self
                .predecessor_published
                .as_ref()
                .is_some_and(|published| accepted_owner_replaced(&viewing, published));
            if accepted_owner_replaced {
                return Some(ExactStageGuardCleanup::DetachedStaleStage(
                    detach_exact_staging_session(&mut session),
                ));
            }
            let current = viewing.round.closing.is_none()
                && self.generation == viewing.generation
                && staging.predecessor.value.generation == viewing.generation
                && viewing.round.accepted.as_ref().is_some_and(|accepted| {
                    accepted.generation == viewing.generation
                        && accepted.origin == self.origin
                        && Some(accepted.origin) == origin
                        && accepted.request_retire == staging.predecessor.value.request_retire
                        && accepted.terminal_cancel == staging.predecessor.value.terminal_cancel
                        && Arc::ptr_eq(&accepted.accepted, &staging.predecessor.published)
                        && accepted.selected_identity.as_ref().is_some_and(|identity| {
                            self.selected_identity
                                .as_ref()
                                .is_some_and(|expected| Arc::ptr_eq(identity, expected))
                                && selected
                                    .as_ref()
                                    .is_some_and(|selected| Arc::ptr_eq(selected, identity))
                        })
                });
            if !current || staging.predecessor.value.lifetime.is_expired() {
                let retirement = retire_for_lifecycle(&mut viewing, &mut session)
                    .ok()
                    .flatten()?;
                let expected = viewing
                    .round
                    .closing
                    .as_ref()
                    .map(ClosingRoundIdentity::from)?;
                return Some(ExactStageGuardCleanup::Shared(Box::new(
                    StageRollbackCleanup::Retirement {
                        retirement: Box::new(retirement),
                        expected,
                    },
                )));
            }
            if exact_closing {
                let RoundStagePhase::Closing(expected) = &staging.phase else {
                    unreachable!()
                };
                return Some(ExactStageGuardCleanup::Shared(Box::new(
                    StageRollbackCleanup::Finalizer {
                        expected: expected.clone(),
                    },
                )));
            }
            begin_stage_rollback_locked(&mut viewing, &mut session, self.scan.clone())
                .ok()
                .map(Box::new)
                .map(ExactStageGuardCleanup::Shared)
        })();
        let (stage_expected, retirement_expected) = match cleanup {
            Some(ExactStageGuardCleanup::Shared(cleanup)) => match *cleanup {
                StageRollbackCleanup::Stage { payload, expected } => {
                    drop(payload);
                    (Some(expected), None)
                }
                StageRollbackCleanup::Finalizer { expected } => (Some(expected), None),
                StageRollbackCleanup::DetachedReplacement(staging) => {
                    drop(staging);
                    (None, None)
                }
                StageRollbackCleanup::Retirement {
                    retirement,
                    expected,
                } => {
                    drop(retirement);
                    (None, Some(expected))
                }
            },
            Some(ExactStageGuardCleanup::DetachedStaleStage(staging)) => {
                drop(staging);
                (None, None)
            }
            None => (None, None),
        };
        drop(self.predecessor_published.take());
        drop(self.predecessor_response.take());
        drop(self.selected_identity.take());
        #[cfg(test)]
        pause_cleanup_once_for_test(&STAGE_ROLLBACK_DRAIN_PAUSE);
        drop(self.claim.take());
        if let Some(expected) = stage_expected {
            let _ = finalize_stage_cleanup(expected);
        }
        if let Some(expected) = retirement_expected
            && let Ok(mut viewing) = viewing_api::healthy_lock()
        {
            let _ = finish_exact_retirement(&mut viewing, expected);
        }
    }
}

enum PrepareMode {
    RoundZero,
    Continuation,
}

impl ActiveLineage {
    fn terminal_cancel(&self, fresh: VaultNativeToken) -> VaultNativeToken {
        match self {
            Self::RoundZero => fresh,
            Self::Continuation(anchor) => anchor.terminal_cancel.clone(),
        }
    }

    fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        match self {
            Self::RoundZero => {
                (viewing.round.accepted.is_none()
                    || viewing.round.accepted.as_ref().is_some_and(|accepted| {
                        accepted.delivery == RoundDeliveryState::AwaitingExplicitAcknowledgement
                            && accepted.is_current(viewing)
                    }))
                    && viewing.round.closing.is_none()
                    && !viewing_api::selection_mutation_pending(viewing)
            }
            Self::Continuation(anchor) => {
                viewing.generation == anchor.generation
                    && viewing.round.closing.is_none()
                    && !viewing_api::selection_mutation_pending(viewing)
                    && viewing_api::selected_origin(viewing) == Some(anchor.origin)
                    && viewing_api::selected_identity(viewing)
                        .is_some_and(|current| Arc::ptr_eq(&current, &anchor.selected_identity))
                    && viewing.round.accepted.as_ref().is_some_and(|current| {
                        current.generation == anchor.generation
                            && current.origin == anchor.origin
                            && matches!(
                                current.delivery,
                                RoundDeliveryState::ContinuationEligible
                                    | RoundDeliveryState::AwaitingExplicitAcknowledgement
                            )
                            && current.terminal_cancel == anchor.terminal_cancel
                            && Arc::ptr_eq(&current.accepted, &anchor.accepted)
                            && current.selected_identity.as_ref().is_some_and(|identity| {
                                Arc::ptr_eq(identity, &anchor.selected_identity)
                            })
                    })
            }
        }
    }
}

fn remaining_ms(deadline: Instant) -> u32 {
    u32::try_from(
        deadline
            .saturating_duration_since(Instant::now())
            .as_millis()
            .min(u128::from(u32::MAX)),
    )
    .unwrap_or(u32::MAX)
}

fn positive_remaining_ms(deadline: Instant) -> Result<u32, VaultNativeStatus> {
    let remaining = remaining_ms(deadline);
    if remaining == 0 {
        Err(VaultNativeStatus::Expired)
    } else {
        Ok(remaining)
    }
}

impl ActiveRoundSession {
    fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.lineage.is_current(viewing)
    }
}

impl RoundSession {
    fn is_expired(&self, now: Instant) -> bool {
        match self {
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Approving(value) => value.deadline <= now,
                ActiveRoundPhase::Authorizing(value) => value.deadline <= now,
                ActiveRoundPhase::Signing(value) => value.deadline <= now,
                ActiveRoundPhase::Preparing(value) => value.lifetime.is_expired(),
                ActiveRoundPhase::Reviewing(value) => value.lifetime.is_expired(),
            },
            Self::Staging(staging) => {
                (stage_requires_live_predecessor(staging)
                    && staging.predecessor.value.lifetime.is_expired())
                    || staging_lifetime(staging).is_expired()
            }
            _ => self.lifetime().is_expired(),
        }
    }

    fn request_retire(&self) -> &VaultNativeToken {
        match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => &value.context.request_retire,
                RoundIntakePhase::Receiving(value) => &value.request_retire,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    &value.context.request_retire
                }
            },
            Self::Staging(staging) => match &staging.phase {
                RoundStagePhase::Intake(phase) => match phase.as_ref() {
                    RoundIntakePhase::Collecting(value) => &value.context.request_retire,
                    RoundIntakePhase::Receiving(value) => &value.request_retire,
                    RoundIntakePhase::AwaitingCameraStop(value)
                    | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                        &value.context.request_retire
                    }
                },
                RoundStagePhase::Preparing(value) => &value.request_retire,
                RoundStagePhase::Closing(value) => &value.request_retire,
            },
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => &value.request_retire,
                ActiveRoundPhase::Reviewing(value) => &value.request_retire,
                ActiveRoundPhase::Approving(value) => &value.request_retire,
                ActiveRoundPhase::Authorizing(value) => &value.request_retire,
                ActiveRoundPhase::Signing(value) => &value.request_retire,
            },
            Self::Responded(value) => &value.value.request_retire,
        }
    }

    fn terminal_cancel(&self) -> Option<&VaultNativeToken> {
        Some(match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => &value.context.terminal_cancel,
                RoundIntakePhase::Receiving(value) => &value.terminal_cancel,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    &value.context.terminal_cancel
                }
            },
            Self::Staging(staging) => &staging.predecessor.value.terminal_cancel,
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => &value.terminal_cancel,
                ActiveRoundPhase::Reviewing(value) => &value.terminal_cancel,
                ActiveRoundPhase::Approving(value) => &value.terminal_cancel,
                ActiveRoundPhase::Authorizing(value) => &value.terminal_cancel,
                ActiveRoundPhase::Signing(value) => &value.terminal_cancel,
            },
            Self::Responded(value) => &value.value.terminal_cancel,
        })
    }

    fn owner_key(&self) -> ClosingRoundOwner {
        match self {
            Self::Intake(intake) => ClosingRoundOwner::Intake(match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.scan.clone(),
                RoundIntakePhase::Receiving(value) => value.scan.clone(),
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    value.context.scan.clone()
                }
            }),
            Self::Staging(staging) => {
                ClosingRoundOwner::Operation(staging.predecessor.value.binding.request.operation_id)
            }
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.intake_scan.clone().map_or_else(
                    || ClosingRoundOwner::Operation(value.request.operation_id),
                    ClosingRoundOwner::Intake,
                ),
                ActiveRoundPhase::Reviewing(value) => {
                    ClosingRoundOwner::Operation(value.binding.request.operation_id)
                }
                ActiveRoundPhase::Approving(value) => {
                    ClosingRoundOwner::Operation(value.binding.request.operation_id)
                }
                ActiveRoundPhase::Authorizing(value) => {
                    ClosingRoundOwner::Operation(value.binding.request.operation_id)
                }
                ActiveRoundPhase::Signing(value) => {
                    ClosingRoundOwner::Operation(value.binding.request.operation_id)
                }
            },
            Self::Responded(value) => {
                ClosingRoundOwner::Operation(value.value.binding.request.operation_id)
            }
        }
    }

    fn preserves_eligible_prior(&self) -> bool {
        match self {
            Self::Intake(intake) => matches!(
                &intake.phase,
                RoundIntakePhase::Collecting(RoundIntakeCollecting {
                    context: RoundIntakeContext {
                        lineage: ActiveLineage::Continuation(_),
                        ..
                    },
                    ..
                }) | RoundIntakePhase::AwaitingCameraStop(RoundIntakeDecoded {
                    context: RoundIntakeContext {
                        lineage: ActiveLineage::Continuation(_),
                        ..
                    },
                    ..
                }) | RoundIntakePhase::AwaitingHiddenAcknowledgement(RoundIntakeDecoded {
                    context: RoundIntakeContext {
                        lineage: ActiveLineage::Continuation(_),
                        ..
                    },
                    ..
                }) | RoundIntakePhase::Receiving(RoundIntakeReceiving {
                    preserves_eligible_prior: true,
                    ..
                })
            ),
            Self::Active(active) => {
                matches!(active.lineage, ActiveLineage::Continuation(_))
            }
            Self::Staging(_) => false,
            Self::Responded(_) => false,
        }
    }

    fn lifetime(&self) -> qr_lifetime::QrLifetime {
        match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.lifetime,
                RoundIntakePhase::Receiving(value) => value.lifetime,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.lifetime,
            },
            Self::Staging(staging) => staging_lifetime(staging),
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.lifetime,
                ActiveRoundPhase::Reviewing(value) => value.lifetime,
                ActiveRoundPhase::Approving(value) => value.lifetime,
                ActiveRoundPhase::Authorizing(value) => value.lifetime,
                ActiveRoundPhase::Signing(value) => value.lifetime,
            },
            Self::Responded(value) => value.value.lifetime,
        }
    }
}

pub(super) struct RoundRetirement {
    session: Option<SessionState>,
    accepted: Option<Box<AcceptedPrefixOwner>>,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    payload_probe: Option<WorkerPayloadProbe>,
    drain: Option<RoundDrainClaim>,
}

/// One retirement transition captured while Viewing and Session are locked.
///
/// The detached payload must be released after both locks are dropped.  Only
/// the resulting receipt may complete the exact closing marker, which keeps
/// payload destruction ahead of the final drain fence at every caller.
pub(super) struct RoundRetirementTransaction {
    detached: Option<RoundRetirement>,
    expected: Option<ClosingRoundIdentity>,
}

pub(super) struct RoundRetirementReceipt {
    expected: Option<ClosingRoundIdentity>,
    detached_payload: bool,
}

#[cfg(test)]
mod fixture_tests;
#[cfg(test)]
mod nu7_tests;
#[cfg(test)]
mod nu8_tests;
#[cfg(test)]
mod pq_account_tests;
#[cfg(test)]
mod pq_address_tests;
#[cfg(test)]
mod pq_tests;

#[cfg(test)]
pub(crate) mod intake_tests;

#[cfg(test)]
mod tests;
