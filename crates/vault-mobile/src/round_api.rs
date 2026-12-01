//! Rust-only owner for one native signing operation across ordered rounds.
//!
//! This module deliberately has no C ABI or global-message admission. Platform
//! activation remains separate later work.

use super::*;
use std::sync::{Arc, Weak};
use vault_core::{
    native_operation::{
        CompletedSigningRoundResponse, ComputedSigningPrefix, NativeSigningRoundLimits,
        NativeSigningRoundOperation, PreparedSigningRound, SigningRoundPoolReview,
        SigningRoundReviewBinding, SigningRoundVerifiedIntermediate,
    },
    native_vault::VaultProcessViewingIdentity,
    spend::SpendPolicy,
};
use vault_protocol::{
    AccountCommitment, NetworkId,
    logical_manifest::{LogicalManifestDigest, LogicalOperationId},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundDigest, SigningRoundRequest,
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};
use zeroize::Zeroizing;

#[cfg(test)]
use vault_protocol::signing_round::SigningRoundResponse;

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

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundReviewHandle([u8; HANDLE_BYTES]);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundTerminalCancelToken([u8; HANDLE_BYTES]);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundRequestRetireToken([u8; HANDLE_BYTES]);

#[derive(Debug)]
pub struct RoundLease(Zeroizing<[u8; HANDLE_BYTES]>);

pub struct RoundApproveResult {
    pub lease: RoundLease,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundResponseHandle {
    handle: [u8; HANDLE_BYTES],
    acknowledgement: [u8; HANDLE_BYTES],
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

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundScanHandle([u8; HANDLE_BYTES]);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundHiddenHandle([u8; HANDLE_BYTES]);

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
    pub const fn review(&self) -> RoundReviewHandle {
        self.review
    }

    pub const fn terminal_cancel(&self) -> RoundTerminalCancelToken {
        self.terminal_cancel
    }

    pub const fn request_retire(&self) -> RoundRequestRetireToken {
        self.request_retire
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
            pub(crate) const fn from_bytes(bytes: [u8; HANDLE_BYTES]) -> Self {
                Self(bytes)
            }
            pub(crate) const fn bytes(self) -> [u8; HANDLE_BYTES] {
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

impl RoundLease {
    pub(crate) fn from_bytes(bytes: [u8; HANDLE_BYTES]) -> Self {
        Self(Zeroizing::new(bytes))
    }

    pub fn as_bytes(&self) -> &[u8; HANDLE_BYTES] {
        &self.0
    }
}

impl RoundResponseHandle {
    pub(crate) const fn from_parts(
        handle: [u8; HANDLE_BYTES],
        acknowledgement: [u8; HANDLE_BYTES],
    ) -> Self {
        Self {
            handle,
            acknowledgement,
        }
    }

    pub(crate) const fn parts(self) -> ([u8; HANDLE_BYTES], [u8; HANDLE_BYTES]) {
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

    pub fn review_binding(&self) -> SigningRoundReviewBinding {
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
    binding: SigningRoundReviewBinding,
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
    one_time: crate::one_time_policy::Claim,
    request: RoundRequestIdentity,
    review: SigningRoundReviewBinding,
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

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct RoundStageClosing {
    scan: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    generation: u64,
    predecessor_handle: [u8; HANDLE_BYTES],
    predecessor_acknowledgement: [u8; HANDLE_BYTES],
    predecessor_request_retire: [u8; HANDLE_BYTES],
    predecessor_terminal_cancel: [u8; HANDLE_BYTES],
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

fn stage_phase_scan(phase: &RoundStagePhase) -> Option<[u8; HANDLE_BYTES]> {
    match phase {
        RoundStagePhase::Intake(phase) => Some(match phase.as_ref() {
            RoundIntakePhase::Collecting(value) => value.context.scan,
            RoundIntakePhase::Receiving(value) => value.scan,
            RoundIntakePhase::AwaitingCameraStop(value)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.scan,
        }),
        RoundStagePhase::Preparing(value) => value.intake_scan,
        RoundStagePhase::Closing(value) => Some(value.scan),
    }
}

fn stage_phase_request_retire(phase: &RoundStagePhase) -> [u8; HANDLE_BYTES] {
    match phase {
        RoundStagePhase::Intake(phase) => match phase.as_ref() {
            RoundIntakePhase::Collecting(value) => value.context.request_retire,
            RoundIntakePhase::Receiving(value) => value.request_retire,
            RoundIntakePhase::AwaitingCameraStop(value)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                value.context.request_retire
            }
        },
        RoundStagePhase::Preparing(value) => value.request_retire,
        RoundStagePhase::Closing(value) => value.request_retire,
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
    scan: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Arc<VaultProcessViewingIdentity>,
    lineage: ActiveLineage,
    policy: crate::branch_admission::RoundAdmission,
    limits: NativeSigningRoundLimits,
    progress: RoundScanProgress,
}

struct RoundFramePredecessorAnchor {
    published: Weak<AcceptedLogicalPrefix>,
    response: Weak<RoundResponsePayload>,
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    acknowledgement: [u8; HANDLE_BYTES],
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
            handle: predecessor.value.handle,
            request_retire: predecessor.value.request_retire,
            terminal_cancel: predecessor.value.terminal_cancel,
            acknowledgement: predecessor.value.acknowledgement,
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
    scan: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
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
            scan: context.scan,
            request_retire: context.request_retire,
            terminal_cancel: context.terminal_cancel,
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
    reassembler: SigningRoundRequestReassembler,
}

struct RoundIntakeReceiving {
    scan: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    preserves_eligible_prior: bool,
    progress: RoundScanProgress,
}

struct RoundIntakeDecoded {
    context: RoundIntakeContext,
    request: SigningRoundRequest,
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
    terminal_cancel: [u8; HANDLE_BYTES],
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
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    request: RoundRequestIdentity,
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    intake_scan: Option<[u8; HANDLE_BYTES]>,
    intake_progress: RoundScanProgress,
}

struct RoundReviewing {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    prepared: PreparedSigningRound,
    review: Arc<RoundReviewData>,
}

struct RoundApproving {
    reservation: [u8; HANDLE_BYTES],
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
}

struct RoundAuthorizing {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    operation: NativeSigningRoundOperation,
    review: Arc<RoundReviewData>,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    expected_geometry: RoundResponseGeometry,
}

struct RoundSigning {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    expected_geometry: RoundResponseGeometry,
}

struct RoundResponded {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    acknowledgement: [u8; HANDLE_BYTES],
    deadline: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    binding: RoundOwnerBinding,
    response: Arc<RoundResponsePayload>,
}

struct RoundResponsePayload {
    response: CompletedSigningRoundResponse,
    metadata: Zeroizing<Vec<u8>>,
    geometry: RoundResponseGeometry,
}

pub(super) struct AcceptedLogicalPrefix {
    prefix: Arc<ComputedSigningPrefix>,
    binding: RoundOwnerBinding,
}

pub(super) struct AcceptedPrefixOwner {
    accepted: Arc<AcceptedLogicalPrefix>,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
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
    pub(super) accepted: Option<AcceptedPrefixOwner>,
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
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    generation: u64,
    owner: ClosingRoundOwner,
    intent: ClosingIntent,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ClosingIntent {
    RequestLoss,
    Terminal,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct ClosingRoundIdentity {
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    generation: u64,
    owner: ClosingRoundOwner,
    intent: ClosingIntent,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ClosingRoundOwner {
    Intake([u8; HANDLE_BYTES]),
    Operation(LogicalOperationId),
}

impl From<&ClosingRoundMarker> for ClosingRoundIdentity {
    fn from(value: &ClosingRoundMarker) -> Self {
        Self {
            request_retire: value.request_retire,
            terminal_cancel: value.terminal_cancel,
            generation: value.generation,
            owner: value.owner,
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
                            Some((None, Some(*expected)))
                        }
                        phase
                            if replacement && predecessor_expired
                                || !predecessor_expired && stage_expired =>
                        {
                            stage_phase_scan(phase).map(|scan| (Some(scan), None))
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

fn map_prepare(error: vault_core::native_operation::SigningRoundPrepareError) -> VaultNativeStatus {
    use vault_core::native_operation::SigningRoundPrepareError;
    match error {
        SigningRoundPrepareError::Binding => VaultNativeStatus::BindingMismatch,
        SigningRoundPrepareError::NotRoundZero => VaultNativeStatus::RoundContinuationUnavailable,
        SigningRoundPrepareError::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
        SigningRoundPrepareError::UnsupportedSapling => VaultNativeStatus::UnsupportedSapling,
        SigningRoundPrepareError::ExternalSaplingRecipient => {
            VaultNativeStatus::ExternalSaplingRecipient
        }
        SigningRoundPrepareError::OrchardInflow => VaultNativeStatus::OrchardInflow,
        SigningRoundPrepareError::SaplingNewFunds => VaultNativeStatus::SaplingNewFunds,
        SigningRoundPrepareError::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        SigningRoundPrepareError::ResourceLimit | SigningRoundPrepareError::Arithmetic => {
            VaultNativeStatus::ResourceLimit
        }
        _ => VaultNativeStatus::InvalidInput,
    }
}

fn map_projection(
    error: vault_core::native_operation::SigningRoundProjectionError,
) -> VaultNativeStatus {
    use vault_core::native_operation::SigningRoundProjectionError;
    match error {
        SigningRoundProjectionError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        SigningRoundProjectionError::Protocol => VaultNativeStatus::ResponseLimit,
    }
}

fn validate_projected_response_fragment_count(
    fragment_count: usize,
) -> Result<(), VaultNativeStatus> {
    if fragment_count > display::MAX_SIGNING_ROUND_RESPONSE_FRAMES {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    Ok(())
}

fn validate_projected_response_geometry(
    bytes: usize,
    fragments: usize,
) -> Result<(), VaultNativeStatus> {
    if bytes == 0
        || bytes > display::MAX_SIGNING_ROUND_RESPONSE_BYTES
        || fragments != bytes.div_ceil(display::SPEND_RESPONSE_FRAGMENT_BYTES)
    {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    validate_projected_response_fragment_count(fragments)
}

fn projected_response_geometry(canonical_bytes: usize, fragment_count: usize) -> (usize, usize) {
    #[cfg(test)]
    if let Some(overridden) = PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.take()) {
        return overridden;
    }
    (canonical_bytes, fragment_count)
}

fn map_finish(error: vault_core::native_operation::SigningRoundFinishError) -> VaultNativeStatus {
    use vault_core::native_operation::SigningRoundFinishError;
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

#[derive(Clone, Copy)]
enum GuardedPhase {
    Preparing([u8; HANDLE_BYTES]),
    Approving([u8; HANDLE_BYTES]),
    Signing([u8; HANDLE_BYTES]),
}

struct ExactPhaseGuard {
    phase: GuardedPhase,
    claim: Option<RoundWorkerClaim>,
    armed: bool,
}

impl ExactPhaseGuard {
    fn new(phase: GuardedPhase, claim: RoundWorkerClaim) -> Self {
        Self {
            phase,
            claim: Some(claim),
            armed: true,
        }
    }

    fn claim(&self) -> &RoundWorkerClaim {
        self.claim.as_ref().expect("guard retains worker claim")
    }

    fn disarm(&mut self) -> RoundWorkerClaim {
        self.armed = false;
        self.claim.take().expect("guard retains worker claim")
    }
}

impl Drop for ExactPhaseGuard {
    fn drop(&mut self) {
        if !self.armed {
            return;
        }
        let retirement = (|| {
            let mut viewing = viewing_api::healthy_lock().ok()?;
            let mut session = OWNER
                .get_or_init(|| Mutex::new(SessionOwner::default()))
                .lock()
                .ok()?;
            let SessionState::Round(round) = &session.state else {
                return None;
            };
            let RoundSession::Active(active) = round.as_ref() else {
                return None;
            };
            let exact = match (&active.phase, self.phase) {
                (ActiveRoundPhase::Preparing(value), GuardedPhase::Preparing(handle)) => {
                    value.handle == handle
                }
                (ActiveRoundPhase::Approving(value), GuardedPhase::Approving(reservation)) => {
                    value.reservation == reservation
                }
                (ActiveRoundPhase::Signing(value), GuardedPhase::Signing(handle)) => {
                    value.handle == handle
                }
                _ => false,
            };
            if !exact {
                return None;
            }
            let retirement = retire_for_request_loss(&mut viewing, &mut session)
                .ok()
                .flatten()?;
            let marker = ClosingRoundIdentity::from(viewing.round.closing.as_ref()?);
            Some((retirement, marker))
        })();
        let marker = retirement.as_ref().map(|(_, marker)| *marker);
        drop(retirement);
        drop(self.claim.take());
        #[cfg(test)]
        pause_cleanup_once_for_test(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        if let Some(marker) = marker
            && let Ok(mut viewing) = viewing_api::healthy_lock()
            && finish_exact_retirement(&mut viewing, marker).unwrap_or(false)
        {}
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
    expected_scan: [u8; HANDLE_BYTES],
) -> Result<StageRollbackCleanup, VaultNativeStatus> {
    let SessionState::Round(round) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    let RoundSession::Staging(staging) = round.as_ref() else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if stage_phase_scan(&staging.phase) != Some(expected_scan) {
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
        request_retire: stage_phase_request_retire(&phase),
        generation: predecessor.value.generation,
        predecessor_handle: predecessor.value.handle,
        predecessor_acknowledgement: predecessor.value.acknowledgement,
        predecessor_request_retire: predecessor.value.request_retire,
        predecessor_terminal_cancel: predecessor.value.terminal_cancel,
        predecessor_deadline: predecessor.value.deadline,
        predecessor_lifetime: predecessor.value.lifetime,
    };
    session.state = SessionState::Round(Box::new(RoundSession::Staging(Box::new(
        RoundStagingSession {
            predecessor,
            fresh_lifetime,
            phase: RoundStagePhase::Closing(expected),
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
    expected: RoundStageClosing,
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
    if !matches!(&staging.phase, RoundStagePhase::Closing(current) if *current == expected)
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
    let exact = ClosingRoundIdentity::from(current);
    finish_exact_retirement(&mut viewing, exact)
}

fn finalize_stage_cleanup(expected: RoundStageClosing) -> Result<bool, VaultNativeStatus> {
    match finish_stage_rollback(expected)? {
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
    scan: [u8; HANDLE_BYTES],
    handle: [u8; HANDLE_BYTES],
    request: RoundRequestIdentity,
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    generation: u64,
    predecessor_handle: [u8; HANDLE_BYTES],
    predecessor_acknowledgement: [u8; HANDLE_BYTES],
    predecessor_request_retire: [u8; HANDLE_BYTES],
    predecessor_terminal_cancel: [u8; HANDLE_BYTES],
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
        scan: [u8; HANDLE_BYTES],
        handle: [u8; HANDLE_BYTES],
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
        if preparing.handle != handle || preparing.intake_scan != Some(scan) {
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
            request_retire: preparing.request_retire,
            terminal_cancel: preparing.terminal_cancel,
            opened_at: preparing.opened_at,
            deadline: preparing.deadline,
            generation: preparing.generation,
            predecessor_handle: staging.predecessor.value.handle,
            predecessor_acknowledgement: staging.predecessor.value.acknowledgement,
            predecessor_request_retire: staging.predecessor.value.request_retire,
            predecessor_terminal_cancel: staging.predecessor.value.terminal_cancel,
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
                    && preparing.intake_scan == Some(self.scan)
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
                let RoundStagePhase::Closing(expected) = staging.phase else {
                    unreachable!()
                };
                return Some(ExactStageGuardCleanup::Shared(Box::new(
                    StageRollbackCleanup::Finalizer { expected },
                )));
            }
            begin_stage_rollback_locked(&mut viewing, &mut session, self.scan)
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
    fn terminal_cancel(&self, fresh: [u8; HANDLE_BYTES]) -> [u8; HANDLE_BYTES] {
        match self {
            Self::RoundZero => fresh,
            Self::Continuation(anchor) => anchor.terminal_cancel,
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

impl RoundIntakeContext {
    fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.generation == viewing.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && viewing_api::selected_identity(viewing)
                .is_some_and(|current| Arc::ptr_eq(&current, &self.identity))
            && self.lineage.is_current(viewing)
    }

    fn validate_request(&self, request: RoundRequestIdentity) -> Result<(), VaultNativeStatus> {
        match &self.lineage {
            ActiveLineage::RoundZero => {
                let account = self.identity.signing_account().account_context();
                if request.network != account.network() {
                    return Err(VaultNativeStatus::NetworkMismatch);
                }
                if request.account_commitment != account.account_commitment() {
                    return Err(VaultNativeStatus::BindingMismatch);
                }
                if request.round_index != 0 {
                    return Err(VaultNativeStatus::RoundContinuationUnavailable);
                }
                if request.expected_prefix.is_some() {
                    return Err(VaultNativeStatus::BindingMismatch);
                }
            }
            ActiveLineage::Continuation(anchor) => {
                let prior = &anchor.accepted.binding.request;
                if request.operation_id != prior.operation_id
                    || request.network != prior.network
                    || request.account_commitment != prior.account_commitment
                    || request.manifest_digest != prior.manifest_digest
                    || request.expected_prefix
                        != Some(AcceptedPrefixDigest::new(anchor.accepted.prefix.digest()))
                    || request.round_index
                        != prior
                            .round_index
                            .checked_add(1)
                            .ok_or(VaultNativeStatus::ResourceLimit)?
                    || request.first_ordinal != prior.end_ordinal
                {
                    return Err(VaultNativeStatus::BindingMismatch);
                }
            }
        }
        Ok(())
    }

    fn prior(&self) -> Option<Arc<ComputedSigningPrefix>> {
        match &self.lineage {
            ActiveLineage::RoundZero => None,
            ActiveLineage::Continuation(anchor) => Some(Arc::clone(&anchor.accepted.prefix)),
        }
    }
}

fn classify_staged_request(
    predecessor: &RoundRespondedSession,
    request: RoundRequestIdentity,
) -> Result<RoundRequestClassification, VaultNativeStatus> {
    let prior = predecessor.value.binding.request;
    if request.network != prior.network {
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    if request == prior {
        return Ok(RoundRequestClassification::Replay);
    }
    if predecessor.value.binding.final_round {
        if request.operation_id == prior.operation_id
            || request.account_commitment != prior.account_commitment
            || request.round_index != 0
            || request.expected_prefix.is_some()
            || request.first_ordinal != 0
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        return Ok(RoundRequestClassification::Replacement);
    }
    if request.operation_id != prior.operation_id
        || request.account_commitment != prior.account_commitment
        || request.manifest_digest != prior.manifest_digest
        || request.expected_prefix
            != Some(AcceptedPrefixDigest::new(
                predecessor.published.prefix.digest(),
            ))
        || request.round_index
            != prior
                .round_index
                .checked_add(1)
                .ok_or(VaultNativeStatus::ResourceLimit)?
        || request.first_ordinal != prior.end_ordinal
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(RoundRequestClassification::Successor)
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

fn map_intake_transport(error: vault_protocol::Error) -> VaultNativeStatus {
    use vault_protocol::Error;
    match error {
        Error::UnsupportedRequest | Error::UnsupportedMessageKind(_) | Error::InvalidUrType => {
            VaultNativeStatus::UnsupportedRequest
        }
        Error::SessionTimedOut => VaultNativeStatus::Expired,
        Error::ResourceLimit
        | Error::PcztTooLarge(_)
        | Error::EnvelopeTooLarge(_)
        | Error::UrFragmentTooLarge(_)
        | Error::FragmentDataLimit(_)
        | Error::FragmentCountLimit(_)
        | Error::SequenceNumberLimit(_)
        | Error::ClaimedMessageLength(_)
        | Error::UniqueFragmentLimit
        | Error::IngestAttemptLimit
        | Error::CumulativeByteLimit => VaultNativeStatus::ResourceLimit,
        Error::AccountCommitmentMismatch
        | Error::RequestDigestMismatch
        | Error::RequestBindingMismatch
        | Error::ReviewBindingMismatch => VaultNativeStatus::BindingMismatch,
        _ => VaultNativeStatus::InvalidInput,
    }
}

struct IntakeReceiveWorker {
    scan: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    deadline: Instant,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    preserves_eligible_prior: bool,
    progress: RoundScanProgress,
    context: Option<RoundIntakeContext>,
    reassembler: Option<SigningRoundRequestReassembler>,
    probe: Option<WorkerPayloadProbe>,
    claim: Option<RoundWorkerClaim>,
    armed: bool,
}

impl IntakeReceiveWorker {
    fn new(
        context: RoundIntakeContext,
        reassembler: SigningRoundRequestReassembler,
        claim: RoundWorkerClaim,
    ) -> Self {
        let scan = context.scan;
        Self {
            scan,
            request_retire: context.request_retire,
            terminal_cancel: context.terminal_cancel,
            deadline: context.deadline,
            generation: context.generation,
            origin: context.origin,
            preserves_eligible_prior: matches!(&context.lineage, ActiveLineage::Continuation(_)),
            progress: context.progress,
            context: Some(context),
            reassembler: Some(reassembler),
            probe: Some(WorkerPayloadProbe::new()),
            claim: Some(claim),
            armed: true,
        }
    }

    fn context(&self) -> &RoundIntakeContext {
        self.context
            .as_ref()
            .expect("intake worker retains context")
    }

    fn receive(
        &mut self,
        fragment: &str,
    ) -> Result<SigningRoundRequestReceiveStatus, VaultNativeStatus> {
        let now = Instant::now().saturating_duration_since(self.context().opened_at);
        self.reassembler
            .as_mut()
            .expect("intake worker retains reassembler")
            .receive(fragment, now)
            .map_err(|error| {
                if matches!(
                    error,
                    vault_protocol::Error::InvalidUrType
                        | vault_protocol::Error::UnsupportedRequest
                ) && crate::native_ur_message_type(fragment.as_bytes()) == 8
                {
                    VaultNativeStatus::UnsupportedVersion
                } else {
                    map_intake_transport(error)
                }
            })
    }

    fn take_payload(&mut self) -> (RoundIntakeContext, SigningRoundRequestReassembler) {
        (
            self.context.take().expect("intake worker retains context"),
            self.reassembler
                .take()
                .expect("intake worker retains reassembler"),
        )
    }

    fn finish(mut self) {
        self.armed = false;
        let closing = self.exact_closing();
        drop(self.context.take());
        drop(self.reassembler.take());
        drop(self.probe.take());
        drop(self.claim.take());
        if let Some(expected) = closing {
            let _ = finalize_stage_cleanup(expected);
        }
    }

    fn matches_receiving(&self, receiving: &RoundIntakeReceiving) -> bool {
        self.scan == receiving.scan
            && self.request_retire == receiving.request_retire
            && self.terminal_cancel == receiving.terminal_cancel
            && self.deadline == receiving.deadline
            && self.generation == receiving.generation
            && self.preserves_eligible_prior == receiving.preserves_eligible_prior
            && self.progress == receiving.progress
    }

    fn matches_staged_predecessor(
        &self,
        predecessor: &RoundRespondedSession,
        viewing: &viewing_api::ViewingOwner,
    ) -> bool {
        self.generation == predecessor.value.generation
            && viewing.generation == self.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && self.claim.as_ref().is_some_and(|claim| {
                viewing_api::selected_identity(viewing)
                    .is_some_and(|current| Arc::ptr_eq(&current, claim.identity()))
            })
            && if self.preserves_eligible_prior {
                !predecessor.value.binding.final_round
                    && self.terminal_cancel == predecessor.value.terminal_cancel
            } else {
                predecessor.value.binding.final_round
            }
    }

    fn exact_closing(&self) -> Option<RoundStageClosing> {
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .ok()?;
        let SessionState::Round(round) = &session.state else {
            return None;
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            return None;
        };
        let RoundStagePhase::Closing(expected) = &staging.phase else {
            return None;
        };
        (expected.scan == self.scan
            && expected.request_retire == self.request_retire
            && expected.generation == self.generation)
            .then_some(*expected)
    }
}

impl Drop for IntakeReceiveWorker {
    fn drop(&mut self) {
        let cleanup = if self.armed {
            (|| {
                let mut viewing = viewing_api::healthy_lock().ok()?;
                let mut session = OWNER
                    .get_or_init(|| Mutex::new(SessionOwner::default()))
                    .lock()
                    .ok()?;
                let SessionState::Round(round) = &session.state else {
                    return None;
                };
                match round.as_ref() {
                    RoundSession::Staging(staging) => {
                        if stage_phase_scan(&staging.phase) != Some(self.scan)
                            || !self.matches_staged_predecessor(&staging.predecessor, &viewing)
                        {
                            return None;
                        }
                        match &staging.phase {
                            RoundStagePhase::Closing(expected) => {
                                if expected.scan != self.scan
                                    || expected.request_retire != self.request_retire
                                    || expected.generation != self.generation
                                {
                                    return None;
                                }
                                Some(StageRollbackCleanup::Finalizer {
                                    expected: *expected,
                                })
                            }
                            RoundStagePhase::Intake(phase) => match phase.as_ref() {
                                RoundIntakePhase::Receiving(receiving)
                                    if self.matches_receiving(receiving) =>
                                {
                                    begin_stage_rollback_locked(
                                        &mut viewing,
                                        &mut session,
                                        self.scan,
                                    )
                                    .ok()
                                }
                                _ => None,
                            },
                            _ => None,
                        }
                    }
                    RoundSession::Intake(intake) => {
                        let RoundIntakePhase::Receiving(receiving) = &intake.phase else {
                            return None;
                        };
                        if receiving.scan != self.scan || !self.matches_receiving(receiving) {
                            return None;
                        }
                        retire_for_request_loss(&mut viewing, &mut session)
                            .ok()
                            .flatten()
                            .and_then(|retirement| {
                                let expected = viewing
                                    .round
                                    .closing
                                    .as_ref()
                                    .map(ClosingRoundIdentity::from)?;
                                Some(StageRollbackCleanup::Retirement {
                                    retirement: Box::new(retirement),
                                    expected,
                                })
                            })
                    }
                    _ => None,
                }
            })()
        } else {
            None
        };
        drop(self.context.take());
        drop(self.reassembler.take());
        drop(self.probe.take());
        let (stage_expected, retirement_expected) = match cleanup {
            Some(StageRollbackCleanup::Stage { payload, expected }) => {
                drop(payload);
                (Some(expected), None)
            }
            Some(StageRollbackCleanup::Finalizer { expected }) => (Some(expected), None),
            Some(StageRollbackCleanup::DetachedReplacement(staging)) => {
                drop(staging);
                (None, None)
            }
            Some(StageRollbackCleanup::Retirement {
                retirement,
                expected,
            }) => {
                drop(retirement);
                (None, Some(expected))
            }
            None => (None, None),
        };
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

/// Reserves the single native round owner for closed-codec camera intake.
pub fn scan_begin(
    policy: SpendPolicy,
    limits: NativeSigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    scan_begin_admission(
        crate::branch_admission::RoundAdmission::Exact(policy),
        limits,
    )
}

pub(crate) fn scan_begin_supported(
    network: vault_core::NetworkId,
    limits: NativeSigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    scan_begin_admission(
        crate::branch_admission::RoundAdmission::Supported(network),
        limits,
    )
}

fn scan_begin_admission(
    policy: crate::branch_admission::RoundAdmission,
    limits: NativeSigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let scan = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let request_retire = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let fresh_terminal = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let opened_at = Instant::now();
    let expires_at = deadline(opened_at)?;
    let fresh_lifetime = qr_lifetime::QrLifetime::capture_at(opened_at, SESSION_TIMEOUT)?;
    let mut viewing = viewing_api::healthy_lock()?;
    if viewing.round.closing.is_some() || viewing_api::selection_mutation_pending(&viewing) {
        return Err(VaultNativeStatus::Pending);
    }
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let origin = viewing_api::selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?;
    let generation = viewing.generation;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    if matches!(&session.state, SessionState::Round(round)
        if matches!(round.as_ref(), RoundSession::Responded(predecessor)
            if predecessor.value.lifetime.is_expired()))
    {
        let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
        let expected = viewing
            .round
            .closing
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(VaultNativeStatus::Internal)?;
        drop(session);
        drop(viewing);
        drop(retirement);
        let mut viewing = viewing_api::healthy_lock()?;
        let _ = finish_exact_retirement(&mut viewing, expected)?;
        return Err(VaultNativeStatus::Expired);
    }
    let (lineage, predecessor_deadline, lifetime, staged_final_candidate) = match &session.state {
        SessionState::Idle => match viewing.round.accepted.as_ref() {
            None => (ActiveLineage::RoundZero, None, fresh_lifetime, false),
            Some(accepted) => {
                let selected = accepted
                    .selected_identity
                    .as_ref()
                    .ok_or(VaultNativeStatus::ViewingStale)?;
                if accepted.delivery != RoundDeliveryState::ContinuationEligible
                    || accepted.generation != generation
                    || accepted.origin != origin
                    || !Arc::ptr_eq(selected, &identity)
                {
                    return Err(VaultNativeStatus::ViewingStale);
                }
                (
                    ActiveLineage::Continuation(ContinuationAnchor {
                        accepted: Arc::clone(&accepted.accepted),
                        selected_identity: Arc::clone(selected),
                        generation,
                        origin,
                        terminal_cancel: accepted.terminal_cancel,
                    }),
                    None,
                    accepted.lifetime,
                    false,
                )
            }
        },
        SessionState::Round(round) => {
            let RoundSession::Responded(predecessor) = round.as_ref() else {
                return Err(VaultNativeStatus::Pending);
            };
            let accepted = viewing
                .round
                .accepted
                .as_ref()
                .ok_or(VaultNativeStatus::ViewingStale)?;
            let selected = accepted
                .selected_identity
                .as_ref()
                .ok_or(VaultNativeStatus::ViewingStale)?;
            if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement
                || accepted.generation != generation
                || accepted.origin != origin
                || !Arc::ptr_eq(selected, &identity)
                || !Arc::ptr_eq(&accepted.accepted, &predecessor.published)
                || predecessor.value.generation != generation
            {
                return Err(VaultNativeStatus::ViewingStale);
            }
            not_expired_lifetime(predecessor.value.lifetime)?;
            let lineage = if predecessor.value.binding.final_round {
                ActiveLineage::RoundZero
            } else {
                ActiveLineage::Continuation(ContinuationAnchor {
                    accepted: Arc::clone(&accepted.accepted),
                    selected_identity: Arc::clone(selected),
                    generation,
                    origin,
                    terminal_cancel: accepted.terminal_cancel,
                })
            };
            let staged_final_candidate = predecessor.value.binding.final_round;
            let admission_lifetime = if staged_final_candidate {
                predecessor.value.lifetime.permissive_union(fresh_lifetime)
            } else {
                predecessor.value.lifetime
            };
            (
                lineage,
                Some(predecessor.value.deadline),
                admission_lifetime,
                staged_final_candidate,
            )
        }
        _ => return Err(VaultNativeStatus::Pending),
    };
    let terminal_cancel = lineage.terminal_cancel(fresh_terminal);
    let reassembler = if lifetime.deadline().is_some() {
        SigningRoundRequestReassembler::new()
    } else {
        SigningRoundRequestReassembler::new_untimed()
    };
    let collecting = RoundIntakePhase::Collecting(RoundIntakeCollecting {
        context: RoundIntakeContext {
            scan,
            request_retire,
            terminal_cancel,
            opened_at,
            deadline: lifetime.deadline().unwrap_or(expires_at),
            lifetime,
            generation,
            origin,
            identity,
            lineage,
            policy,
            limits,
            progress: RoundScanProgress::default(),
        },
        reassembler,
    });
    if predecessor_deadline.is_some() {
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!("validated responded predecessor")
        };
        let RoundSession::Responded(predecessor) = *round else {
            unreachable!("validated responded predecessor")
        };
        session.state = SessionState::Round(Box::new(RoundSession::Staging(Box::new(
            RoundStagingSession {
                predecessor,
                fresh_lifetime,
                phase: RoundStagePhase::Intake(Box::new(collecting)),
            },
        ))));
    } else {
        session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
            RoundIntakeSession { phase: collecting },
        ))));
    }
    Ok(RoundScanBegin {
        scan: RoundScanHandle(scan),
        lifetime_kind: lifetime.kind(),
        remaining_ms: lifetime.remaining_ms(),
        staged_final_candidate,
    })
}

pub(super) fn adopt_unified_supported_locked(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    neutral: VaultNativeToken,
    limits: NativeSigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    let now = Instant::now();
    unified_scan_api::validate_transfer_locked(viewing, session, neutral, now)?;
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let scan = unified_scan_api::fresh_handle_distinct_from(&[neutral.bytes])?;
    let request_retire = unified_scan_api::fresh_handle_distinct_from(&[neutral.bytes, scan])?;
    let terminal_cancel =
        unified_scan_api::fresh_handle_distinct_from(&[neutral.bytes, scan, request_retire])?;
    let unified = unified_scan_api::take_transfer_locked(session, neutral);
    let reassembler = if unified.lifetime.deadline().is_some() {
        SigningRoundRequestReassembler::new()
    } else {
        SigningRoundRequestReassembler::new_untimed()
    };
    let lifetime = unified.lifetime;
    let selection = unified.selection;
    let collecting = RoundIntakePhase::Collecting(RoundIntakeCollecting {
        context: RoundIntakeContext {
            scan,
            request_retire,
            terminal_cancel,
            opened_at: unified.opened_at,
            deadline: unified.intake_context_deadline,
            lifetime,
            generation: selection.generation,
            origin: selection.origin,
            identity: selection.identity,
            lineage: ActiveLineage::RoundZero,
            policy: crate::branch_admission::RoundAdmission::Supported(selection.network),
            limits,
            progress: RoundScanProgress::default(),
        },
        reassembler,
    });
    session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
        RoundIntakeSession { phase: collecting },
    ))));
    Ok(RoundScanBegin {
        scan: RoundScanHandle(scan),
        lifetime_kind: lifetime.kind(),
        remaining_ms: lifetime.remaining_ms(),
        staged_final_candidate: false,
    })
}

/// Replays a transferred first fragment exactly once. Any replay failure must
/// synchronously retire the fresh selected owner because its token is not
/// returned to the caller.
pub(super) fn replay_unified_first_fragment(
    scan: RoundScanHandle,
    fragment: &str,
) -> Result<RoundScanFrameResult, VaultNativeStatus> {
    let replay = catch_unwind(AssertUnwindSafe(|| scan_frame(scan, fragment)))
        .unwrap_or(Err(VaultNativeStatus::Internal));
    match replay {
        Ok(result) => Ok(result),
        Err(replay_status) => match cancel_intake(scan) {
            Ok(()) | Err(VaultNativeStatus::Expired | VaultNativeStatus::InvalidHandle) => {
                Err(replay_status)
            }
            Err(_) => Err(VaultNativeStatus::Internal),
        },
    }
}

pub fn scan_frame(
    scan: RoundScanHandle,
    fragment: &str,
) -> Result<RoundScanFrameResult, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let (context, reassembler, claim) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let identity = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if matches!(round.as_ref(), RoundSession::Staging(staging)
            if stage_requires_live_predecessor(staging)
                && staging.predecessor.value.lifetime.is_expired())
        {
            let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
            let expected = viewing
                .round
                .closing
                .as_ref()
                .map(ClosingRoundIdentity::from)
                .ok_or(VaultNativeStatus::Internal)?;
            drop(session);
            drop(viewing);
            drop(retirement);
            let mut viewing = viewing_api::healthy_lock()?;
            let _ = finish_exact_retirement(&mut viewing, expected)?;
            return Err(VaultNativeStatus::Expired);
        }
        let (phase, staged) = match round.as_ref() {
            RoundSession::Intake(intake) => (&intake.phase, false),
            RoundSession::Staging(staging) => match &staging.phase {
                RoundStagePhase::Intake(phase) => (phase.as_ref(), true),
                RoundStagePhase::Preparing(_) | RoundStagePhase::Closing(_) => {
                    return Err(VaultNativeStatus::Pending);
                }
            },
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        let RoundIntakePhase::Collecting(collecting) = phase else {
            return Err(VaultNativeStatus::Pending);
        };
        if collecting.context.scan != scan.0 {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if not_expired_lifetime(collecting.context.lifetime).is_err() {
            if staged {
                let cleanup = begin_stage_rollback_locked(&mut viewing, &mut session, scan.0)?;
                drop(session);
                drop(viewing);
                finish_stage_cleanup(cleanup);
                return Err(VaultNativeStatus::Expired);
            }
            let retirement = retire_for_request_loss(&mut viewing, &mut session)?;
            let expected = viewing
                .round
                .closing
                .as_ref()
                .map(ClosingRoundIdentity::from)
                .ok_or(VaultNativeStatus::Internal)?;
            drop(session);
            drop(viewing);
            drop(retirement);
            let mut viewing = viewing_api::healthy_lock()?;
            let _ = finish_exact_retirement(&mut viewing, expected)?;
            return Err(VaultNativeStatus::Expired);
        }
        if !collecting.context.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, None)?;
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!("validated round intake")
        };
        let (phase, predecessor) = match *round {
            RoundSession::Intake(intake) => {
                let RoundIntakeSession { phase } = *intake;
                (phase, None)
            }
            RoundSession::Staging(staging) => {
                let RoundStagingSession {
                    predecessor,
                    fresh_lifetime,
                    phase,
                } = *staging;
                let RoundStagePhase::Intake(phase) = phase else {
                    unreachable!("validated staged collecting intake")
                };
                (*phase, Some((predecessor, fresh_lifetime)))
            }
            _ => unreachable!("validated round intake"),
        };
        let RoundIntakePhase::Collecting(collecting) = phase else {
            unreachable!("validated collecting intake")
        };
        let receiving = RoundIntakeReceiving {
            scan: collecting.context.scan,
            request_retire: collecting.context.request_retire,
            terminal_cancel: collecting.context.terminal_cancel,
            deadline: collecting.context.deadline,
            lifetime: collecting.context.lifetime,
            generation: collecting.context.generation,
            preserves_eligible_prior: matches!(
                &collecting.context.lineage,
                ActiveLineage::Continuation(_)
            ),
            progress: collecting.context.progress,
        };
        let phase = RoundIntakePhase::Receiving(receiving);
        session.state = SessionState::Round(Box::new(match predecessor {
            Some((predecessor, fresh_lifetime)) => {
                RoundSession::Staging(Box::new(RoundStagingSession {
                    predecessor,
                    fresh_lifetime,
                    phase: RoundStagePhase::Intake(Box::new(phase)),
                }))
            }
            None => RoundSession::Intake(Box::new(RoundIntakeSession { phase })),
        }));
        let _ = staged;
        (collecting.context, collecting.reassembler, claim)
    };
    let mut worker = IntakeReceiveWorker::new(context, reassembler, claim);
    let received = worker.receive(fragment)?;
    #[cfg(test)]
    pause_cleanup_once_for_test(&INTAKE_RECEIVE_PAUSE);
    let (mut context, reassembler) = worker.take_payload();
    let deadline = context.deadline;
    let (status, next_phase) = match received {
        SigningRoundRequestReceiveStatus::Pending {
            unique_fragments,
            expected_fragments,
        } => {
            let unique_fragments =
                u32::try_from(unique_fragments).map_err(|_| VaultNativeStatus::ResourceLimit)?;
            context.progress = RoundScanProgress {
                unique: unique_fragments,
                expected: expected_fragments,
            };
            (
                RoundScanFrameStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                },
                RoundIntakePhase::Collecting(RoundIntakeCollecting {
                    context,
                    reassembler,
                }),
            )
        }
        SigningRoundRequestReceiveStatus::Duplicate {
            unique_fragments,
            expected_fragments,
        } => {
            let unique_fragments =
                u32::try_from(unique_fragments).map_err(|_| VaultNativeStatus::ResourceLimit)?;
            context.progress = RoundScanProgress {
                unique: unique_fragments,
                expected: expected_fragments,
            };
            (
                RoundScanFrameStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                RoundIntakePhase::Collecting(RoundIntakeCollecting {
                    context,
                    reassembler,
                }),
            )
        }
        SigningRoundRequestReceiveStatus::Complete(request) => {
            context.progress = completed_progress(context.progress)?;
            let request_identity = RoundRequestIdentity::from_request(&request)?;
            (
                RoundScanFrameStatus::RequestReady {
                    unique_fragments: context.progress.unique,
                    expected_fragments: context.progress.expected,
                },
                RoundIntakePhase::AwaitingCameraStop(RoundIntakeDecoded {
                    context,
                    request: *request,
                    request_identity,
                    classification: RoundRequestClassification::Ordinary,
                }),
            )
        }
    };
    let publication = {
        let viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let (phase, predecessor) = match round.as_ref() {
            RoundSession::Intake(intake) => (&intake.phase, None),
            RoundSession::Staging(staging) => match &staging.phase {
                RoundStagePhase::Intake(phase) => (phase.as_ref(), Some(&staging.predecessor)),
                RoundStagePhase::Preparing(_) | RoundStagePhase::Closing(_) => {
                    return Err(VaultNativeStatus::ViewingStale);
                }
            },
            _ => return Err(VaultNativeStatus::ViewingStale),
        };
        if let Some(predecessor) = predecessor.as_ref()
            && !predecessor.value.binding.final_round
        {
            not_expired_lifetime(predecessor.value.lifetime)?;
        }
        let RoundIntakePhase::Receiving(receiving) = phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        not_expired_lifetime(receiving.lifetime)?;
        if receiving.scan != scan.0
            || receiving.deadline != deadline
            || receiving.generation != viewing.generation
            || !next_phase
                .retained_context()
                .is_some_and(|context| context.is_current(&viewing))
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let mut next_phase = next_phase;
        if let (Some(predecessor), RoundIntakePhase::AwaitingCameraStop(decoded)) =
            (predecessor, &mut next_phase)
        {
            decoded.classification =
                classify_staged_request(predecessor, decoded.request_identity)?;
        } else if let RoundIntakePhase::AwaitingCameraStop(decoded) = &next_phase {
            decoded.context.validate_request(decoded.request_identity)?;
        }
        let publication = RoundFramePublicationAnchor::new(
            next_phase
                .retained_context()
                .ok_or(VaultNativeStatus::Internal)?,
            predecessor,
        );
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!()
        };
        session.state = SessionState::Round(Box::new(match *round {
            RoundSession::Intake(_) => {
                RoundSession::Intake(Box::new(RoundIntakeSession { phase: next_phase }))
            }
            RoundSession::Staging(staging) => {
                RoundSession::Staging(Box::new(RoundStagingSession {
                    predecessor: staging.predecessor,
                    fresh_lifetime: staging.fresh_lifetime,
                    phase: RoundStagePhase::Intake(Box::new(next_phase)),
                }))
            }
            _ => unreachable!(),
        }));
        publication
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&INTAKE_FRAME_REPLY_PAUSE);
    worker.finish();
    #[cfg(test)]
    pause_cleanup_once_for_test(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    enum FrameReplyFence {
        Ready(qr_lifetime::QrLifetime),
        Cleanup(StageRollbackCleanup),
        Retirement(Box<RoundRetirement>, ClosingRoundIdentity),
    }
    let fence = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        if !publication.matches_session(&viewing, &session) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let predecessor_required = matches!(
            &session.state,
            SessionState::Round(round)
                if matches!(round.as_ref(), RoundSession::Staging(staging)
                    if stage_requires_live_predecessor(staging))
        );
        let predecessor_expired = publication
            .predecessor
            .as_ref()
            .is_some_and(|predecessor| predecessor.lifetime.is_expired());
        let selected_lifetime = match &session.state {
            SessionState::Round(round) => match round.as_ref() {
                RoundSession::Staging(staging) => staging_lifetime(staging),
                _ => publication.lifetime,
            },
            _ => publication.lifetime,
        };
        if predecessor_required && predecessor_expired {
            let retirement = retire_for_lifecycle(&mut viewing, &mut session)?
                .ok_or(VaultNativeStatus::Internal)?;
            let expected = viewing
                .round
                .closing
                .as_ref()
                .map(ClosingRoundIdentity::from)
                .ok_or(VaultNativeStatus::Internal)?;
            FrameReplyFence::Retirement(Box::new(retirement), expected)
        } else if selected_lifetime.is_expired() {
            if publication.predecessor.is_some() {
                FrameReplyFence::Cleanup(begin_stage_rollback_locked(
                    &mut viewing,
                    &mut session,
                    publication.scan,
                )?)
            } else {
                let retirement = retire_for_request_loss(&mut viewing, &mut session)?
                    .ok_or(VaultNativeStatus::Internal)?;
                let expected = viewing
                    .round
                    .closing
                    .as_ref()
                    .map(ClosingRoundIdentity::from)
                    .ok_or(VaultNativeStatus::Internal)?;
                FrameReplyFence::Retirement(Box::new(retirement), expected)
            }
        } else {
            FrameReplyFence::Ready(selected_lifetime)
        }
    };
    let selected_lifetime = match fence {
        FrameReplyFence::Ready(lifetime) => lifetime,
        FrameReplyFence::Cleanup(cleanup) => {
            finish_stage_cleanup(cleanup);
            return Err(VaultNativeStatus::Expired);
        }
        FrameReplyFence::Retirement(retirement, expected) => {
            drop(retirement);
            let mut viewing = viewing_api::healthy_lock()?;
            let _ = finish_exact_retirement(&mut viewing, expected)?;
            return Err(VaultNativeStatus::Expired);
        }
    };
    Ok(RoundScanFrameResult {
        status,
        lifetime_kind: selected_lifetime.kind(),
        remaining_ms: selected_lifetime.remaining_ms(),
    })
}

pub fn scan_status(scan: RoundScanHandle) -> Result<RoundScanStatus, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let SessionState::Round(round) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    let lifetime = round.lifetime();
    let (phase, _deadline, progress) = match round.as_ref() {
        RoundSession::Intake(intake) => match &intake.phase {
            RoundIntakePhase::Collecting(value) if value.context.scan == scan.0 => (
                RoundScanPhase::Collecting,
                value.context.deadline,
                value.context.progress,
            ),
            RoundIntakePhase::Receiving(value) if value.scan == scan.0 => {
                (RoundScanPhase::Receiving, value.deadline, value.progress)
            }
            RoundIntakePhase::AwaitingCameraStop(value) if value.context.scan == scan.0 => (
                RoundScanPhase::AwaitingCameraStop,
                value.context.deadline,
                value.context.progress,
            ),
            RoundIntakePhase::AwaitingHiddenAcknowledgement(value)
                if value.context.scan == scan.0 =>
            {
                (
                    RoundScanPhase::AwaitingHiddenAcknowledgement,
                    value.context.deadline,
                    value.context.progress,
                )
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Staging(staging) => match &staging.phase {
            RoundStagePhase::Intake(phase) => match phase.as_ref() {
                RoundIntakePhase::Collecting(value) if value.context.scan == scan.0 => (
                    RoundScanPhase::Collecting,
                    value
                        .context
                        .deadline
                        .min(staging.predecessor.value.deadline),
                    value.context.progress,
                ),
                RoundIntakePhase::Receiving(value) if value.scan == scan.0 => (
                    RoundScanPhase::Receiving,
                    value.deadline.min(staging.predecessor.value.deadline),
                    value.progress,
                ),
                RoundIntakePhase::AwaitingCameraStop(value) if value.context.scan == scan.0 => (
                    RoundScanPhase::AwaitingCameraStop,
                    value
                        .context
                        .deadline
                        .min(staging.predecessor.value.deadline),
                    value.context.progress,
                ),
                RoundIntakePhase::AwaitingHiddenAcknowledgement(value)
                    if value.context.scan == scan.0 =>
                {
                    (
                        RoundScanPhase::AwaitingHiddenAcknowledgement,
                        value
                            .context
                            .deadline
                            .min(staging.predecessor.value.deadline),
                        value.context.progress,
                    )
                }
                _ => return Err(VaultNativeStatus::InvalidHandle),
            },
            RoundStagePhase::Preparing(value) if value.intake_scan == Some(scan.0) => (
                RoundScanPhase::Preparing,
                value.deadline.min(staging.predecessor.value.deadline),
                value.intake_progress,
            ),
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Active(active) => match &active.phase {
            ActiveRoundPhase::Preparing(value) if value.intake_scan == Some(scan.0) => (
                RoundScanPhase::Preparing,
                value.deadline,
                value.intake_progress,
            ),
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Responded(_) => return Err(VaultNativeStatus::InvalidHandle),
    };
    if lifetime.is_expired() {
        drop(session);
        let _ = expire_round_if_needed()?;
        return Err(VaultNativeStatus::Expired);
    }
    Ok(RoundScanStatus {
        phase,
        unique_fragments: progress.unique,
        expected_fragments: progress.expected,
        lifetime_kind: lifetime.kind(),
        remaining_ms: lifetime.remaining_ms(),
    })
}

pub fn camera_stopped(scan: RoundScanHandle) -> Result<RoundHiddenResult, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let mut viewing = viewing_api::healthy_lock()?;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let SessionState::Round(round) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    let predecessor_deadline = match round.as_ref() {
        RoundSession::Staging(staging) => Some(staging.predecessor.value.deadline),
        _ => None,
    };
    let predecessor_lifetime = match round.as_ref() {
        RoundSession::Staging(staging) => Some(staging.predecessor.value.lifetime),
        _ => None,
    };
    let predecessor_required = match round.as_ref() {
        RoundSession::Staging(staging) => stage_requires_live_predecessor(staging),
        _ => false,
    };
    let fresh_lifetime = match round.as_ref() {
        RoundSession::Staging(staging) => Some(staging.fresh_lifetime),
        _ => None,
    };
    let phase = match round.as_ref() {
        RoundSession::Intake(intake) => &intake.phase,
        RoundSession::Staging(staging) => match &staging.phase {
            RoundStagePhase::Intake(phase) => phase.as_ref(),
            RoundStagePhase::Preparing(_) | RoundStagePhase::Closing(_) => {
                return Err(VaultNativeStatus::Pending);
            }
        },
        _ => return Err(VaultNativeStatus::InvalidHandle),
    };
    let RoundIntakePhase::AwaitingCameraStop(decoded) = phase else {
        return Err(VaultNativeStatus::Pending);
    };
    if decoded.context.scan != scan.0 {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    if predecessor_required && predecessor_lifetime.is_some_and(qr_lifetime::QrLifetime::is_expired)
    {
        let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
        let expected = viewing
            .round
            .closing
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(VaultNativeStatus::Internal)?;
        drop(session);
        drop(viewing);
        drop(retirement);
        let mut viewing = viewing_api::healthy_lock()?;
        let _ = finish_exact_retirement(&mut viewing, expected)?;
        return Err(VaultNativeStatus::Expired);
    }
    let selected_lifetime = match decoded.classification {
        RoundRequestClassification::Replacement => {
            fresh_lifetime.ok_or(VaultNativeStatus::Internal)?
        }
        RoundRequestClassification::Replay | RoundRequestClassification::Successor => {
            predecessor_lifetime.ok_or(VaultNativeStatus::Internal)?
        }
        RoundRequestClassification::Ordinary => decoded.context.lifetime,
    };
    if selected_lifetime.is_expired() {
        let scan = decoded.context.scan;
        let staged = predecessor_deadline.is_some();
        if staged {
            let cleanup = begin_stage_rollback_locked(&mut viewing, &mut session, scan)?;
            drop(session);
            drop(viewing);
            finish_stage_cleanup(cleanup);
        } else {
            drop(session);
            drop(viewing);
            let _ = expire_round_if_needed()?;
        }
        return Err(VaultNativeStatus::Expired);
    }
    if !decoded.context.is_current(&viewing) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::Round(round) = state else {
        unreachable!("validated round intake")
    };
    let (phase, predecessor) = match *round {
        RoundSession::Intake(intake) => (intake.phase, None),
        RoundSession::Staging(staging) => {
            let RoundStagePhase::Intake(phase) = staging.phase else {
                unreachable!()
            };
            (*phase, Some((staging.predecessor, staging.fresh_lifetime)))
        }
        _ => unreachable!("validated round intake"),
    };
    let RoundIntakePhase::AwaitingCameraStop(decoded) = phase else {
        unreachable!("validated decoded intake")
    };
    let phase = RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded);
    session.state = SessionState::Round(Box::new(match predecessor {
        Some((predecessor, fresh_lifetime)) => {
            RoundSession::Staging(Box::new(RoundStagingSession {
                predecessor,
                fresh_lifetime,
                phase: RoundStagePhase::Intake(Box::new(phase)),
            }))
        }
        None => RoundSession::Intake(Box::new(RoundIntakeSession { phase })),
    }));
    Ok(RoundHiddenResult {
        hidden: RoundHiddenHandle(scan.0),
        lifetime_kind: selected_lifetime.kind(),
        remaining_ms: selected_lifetime.remaining_ms(),
    })
}

pub fn acknowledge_hidden(
    hidden: RoundHiddenHandle,
) -> Result<RoundHiddenOutcome, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    #[cfg(test)]
    pause_cleanup_once_for_test(&REPLAY_FINAL_FENCE_PAUSE);
    let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    enum HiddenWork {
        Ordinary(
            RoundIntakeDecoded,
            RoundWorkerClaim,
            Option<Arc<ComputedSigningPrefix>>,
        ),
        Staged(RoundIntakeDecoded, RoundWorkerClaim),
    }
    let work = {
        let mut viewing = viewing_api::healthy_lock()?;
        let identity = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let phase = match round.as_ref() {
            RoundSession::Intake(intake) => &intake.phase,
            RoundSession::Staging(staging) => match &staging.phase {
                RoundStagePhase::Intake(phase) => phase.as_ref(),
                RoundStagePhase::Preparing(_) | RoundStagePhase::Closing(_) => {
                    return Err(VaultNativeStatus::Pending);
                }
            },
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase else {
            return Err(VaultNativeStatus::Pending);
        };
        if decoded.context.scan != hidden.0 {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let predecessor_deadline = match round.as_ref() {
            RoundSession::Staging(staging) => Some(staging.predecessor.value.deadline),
            _ => None,
        };
        let predecessor_lifetime = match round.as_ref() {
            RoundSession::Staging(staging) => Some(staging.predecessor.value.lifetime),
            _ => None,
        };
        let predecessor_required = match round.as_ref() {
            RoundSession::Staging(staging) => stage_requires_live_predecessor(staging),
            _ => false,
        };
        let fresh_lifetime = match round.as_ref() {
            RoundSession::Staging(staging) => Some(staging.fresh_lifetime),
            _ => None,
        };
        if predecessor_required
            && predecessor_lifetime.is_some_and(qr_lifetime::QrLifetime::is_expired)
        {
            let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
            let expected = viewing
                .round
                .closing
                .as_ref()
                .map(ClosingRoundIdentity::from)
                .ok_or(VaultNativeStatus::Internal)?;
            drop(session);
            drop(viewing);
            drop(retirement);
            let mut viewing = viewing_api::healthy_lock()?;
            let _ = finish_exact_retirement(&mut viewing, expected)?;
            return Err(VaultNativeStatus::Expired);
        }
        let selected_lifetime = match decoded.classification {
            RoundRequestClassification::Replacement => {
                fresh_lifetime.ok_or(VaultNativeStatus::Internal)?
            }
            RoundRequestClassification::Replay | RoundRequestClassification::Successor => {
                predecessor_lifetime.ok_or(VaultNativeStatus::Internal)?
            }
            RoundRequestClassification::Ordinary => decoded.context.lifetime,
        };
        if selected_lifetime.is_expired() {
            let scan = decoded.context.scan;
            let staged = predecessor_deadline.is_some();
            if staged {
                let cleanup = begin_stage_rollback_locked(&mut viewing, &mut session, scan)?;
                drop(session);
                drop(viewing);
                finish_stage_cleanup(cleanup);
            } else {
                drop(session);
                drop(viewing);
                let _ = expire_round_if_needed()?;
            }
            return Err(VaultNativeStatus::Expired);
        }
        if !decoded.context.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let replay = decoded.classification == RoundRequestClassification::Replay;
        let replay_scan = decoded.context.scan;
        let _replay_remaining = if replay {
            #[cfg(test)]
            pause_cleanup_once_for_test(&REPLAY_BUDGET_FENCE_PAUSE);
            let predecessor_lifetime = predecessor_lifetime.ok_or(VaultNativeStatus::Internal)?;
            if predecessor_lifetime.is_expired() {
                let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
                let expected = viewing
                    .round
                    .closing
                    .as_ref()
                    .map(ClosingRoundIdentity::from)
                    .ok_or(VaultNativeStatus::Internal)?;
                drop(session);
                drop(viewing);
                drop(retirement);
                let mut viewing = viewing_api::healthy_lock()?;
                let _ = finish_exact_retirement(&mut viewing, expected)?;
                return Err(VaultNativeStatus::Expired);
            }
            if decoded.context.lifetime.is_expired() {
                let cleanup = begin_stage_rollback_locked(&mut viewing, &mut session, replay_scan)?;
                drop(session);
                drop(viewing);
                finish_stage_cleanup(cleanup);
                return Err(VaultNativeStatus::Expired);
            }
            Some(predecessor_lifetime.remaining_ms())
        } else {
            None
        };
        let claim = (!replay)
            .then(|| arm_worker(&mut viewing, identity, None))
            .transpose()?;
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!("validated round intake")
        };
        let (phase, predecessor) = match *round {
            RoundSession::Intake(intake) => (intake.phase, None),
            RoundSession::Staging(staging) => {
                let RoundStagePhase::Intake(phase) = staging.phase else {
                    unreachable!()
                };
                (*phase, Some((staging.predecessor, staging.fresh_lifetime)))
            }
            _ => unreachable!("validated round intake"),
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase else {
            unreachable!("validated hidden acknowledgement")
        };
        if decoded.classification == RoundRequestClassification::Replay {
            let (predecessor, _) = predecessor.ok_or(VaultNativeStatus::Internal)?;
            let predecessor_lifetime = predecessor.value.lifetime;
            let response = RoundResponseHandle {
                handle: predecessor.value.handle,
                acknowledgement: predecessor.value.acknowledgement,
            };
            session.state = SessionState::Round(Box::new(RoundSession::Responded(predecessor)));
            return Ok(RoundHiddenOutcome::Replay(RoundReplayResult {
                response,
                lifetime_kind: predecessor_lifetime.kind(),
                remaining_ms: predecessor_lifetime.remaining_ms(),
            }));
        }
        let preparing = RoundPreparing {
            handle,
            request_retire: decoded.context.request_retire,
            terminal_cancel: decoded.context.terminal_cancel,
            request: decoded.request_identity,
            opened_at: decoded.context.opened_at,
            deadline: decoded.context.deadline,
            lifetime: decoded.context.lifetime,
            generation: decoded.context.generation,
            intake_scan: Some(hidden.0),
            intake_progress: decoded.context.progress,
        };
        match predecessor {
            Some((predecessor, fresh_lifetime)) => {
                session.state = SessionState::Round(Box::new(RoundSession::Staging(Box::new(
                    RoundStagingSession {
                        predecessor,
                        fresh_lifetime,
                        phase: RoundStagePhase::Preparing(preparing),
                    },
                ))));
                HiddenWork::Staged(decoded, claim.expect("non-replay worker"))
            }
            None => {
                let prior = decoded.context.prior();
                session.state =
                    SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
                        lineage: decoded.context.lineage.clone(),
                        phase: ActiveRoundPhase::Preparing(preparing),
                    })));
                HiddenWork::Ordinary(decoded, claim.expect("ordinary worker"), prior)
            }
        }
    };
    let (decoded, claim, prior, staged) = match work {
        HiddenWork::Ordinary(decoded, claim, prior) => (decoded, claim, prior, false),
        HiddenWork::Staged(decoded, claim) => {
            let prior = decoded.context.prior();
            (decoded, claim, prior, true)
        }
    };
    let RoundIntakeDecoded {
        context,
        request,
        request_identity,
        classification,
    } = decoded;
    let RoundIntakeContext {
        scan: _,
        request_retire,
        terminal_cancel,
        opened_at,
        deadline,
        lifetime,
        generation,
        origin: _,
        identity,
        lineage,
        policy,
        limits,
        progress: _,
    } = context;
    drop(identity);
    drop(lineage);
    let preparation = PreparationWork {
        request,
        policy,
        limits,
        request_identity,
        handle,
        request_retire,
        terminal_cancel,
        opened_at,
        expires_at: deadline,
        lifetime,
        generation,
        prior,
        intake_scan: Some(hidden.0),
    };
    let begin = if staged {
        complete_staged_preparation(preparation, classification, claim)?
    } else {
        complete_preparation(preparation, claim)?
    };
    Ok(
        if classification == RoundRequestClassification::Replacement {
            RoundHiddenOutcome::ReviewedReplacement(begin)
        } else {
            RoundHiddenOutcome::Reviewed(begin)
        },
    )
}

pub fn cancel_intake(scan: RoundScanHandle) -> Result<(), VaultNativeStatus> {
    let staged_cleanup = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let is_exact_stage = matches!(
            &session.state,
            SessionState::Round(round) if matches!(round.as_ref(), RoundSession::Staging(staging) if match &staging.phase {
                RoundStagePhase::Intake(phase) => match phase.as_ref() {
                    RoundIntakePhase::Collecting(value) => value.context.scan == scan.0,
                    RoundIntakePhase::Receiving(value) => value.scan == scan.0,
                    RoundIntakePhase::AwaitingCameraStop(value) | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.scan == scan.0,
                },
                RoundStagePhase::Preparing(value) => value.intake_scan == Some(scan.0),
                RoundStagePhase::Closing(value) => value.scan == scan.0,
            })
        );
        if is_exact_stage {
            let workers_pending = viewing.round.worker_count() != 0;
            Some((
                begin_stage_rollback_locked(&mut viewing, &mut session, scan.0)?,
                workers_pending,
            ))
        } else {
            None
        }
    };
    if let Some((cleanup, workers_pending)) = staged_cleanup {
        match cleanup {
            StageRollbackCleanup::Stage { payload, expected } => {
                #[cfg(test)]
                pause_cleanup_once_for_test(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                drop(payload);
                if workers_pending {
                    return Err(VaultNativeStatus::Pending);
                }
                #[cfg(test)]
                pause_cleanup_once_for_test(&STAGE_ROLLBACK_DRAIN_PAUSE);
                return if finalize_stage_cleanup(expected)? {
                    Ok(())
                } else {
                    Err(VaultNativeStatus::Pending)
                };
            }
            StageRollbackCleanup::Finalizer { expected } => {
                return if !workers_pending && finalize_stage_cleanup(expected)? {
                    Ok(())
                } else {
                    Err(VaultNativeStatus::Pending)
                };
            }
            StageRollbackCleanup::DetachedReplacement(staging) => {
                #[cfg(test)]
                pause_cleanup_once_for_test(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                drop(staging);
                return if workers_pending {
                    Err(VaultNativeStatus::Pending)
                } else {
                    Ok(())
                };
            }
            StageRollbackCleanup::Retirement {
                retirement,
                expected,
            } => {
                drop(retirement);
                let mut viewing = viewing_api::healthy_lock()?;
                return if finish_exact_retirement(&mut viewing, expected)? {
                    Ok(())
                } else {
                    Err(VaultNativeStatus::Pending)
                };
            }
        }
    }
    let retirement = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let request_retire = match &session.state {
            SessionState::Round(round) => match round.as_ref() {
                RoundSession::Intake(intake) => match &intake.phase {
                    RoundIntakePhase::Collecting(value) if value.context.scan == scan.0 => {
                        value.context.request_retire
                    }
                    RoundIntakePhase::Receiving(value) if value.scan == scan.0 => {
                        value.request_retire
                    }
                    RoundIntakePhase::AwaitingCameraStop(value)
                    | RoundIntakePhase::AwaitingHiddenAcknowledgement(value)
                        if value.context.scan == scan.0 =>
                    {
                        value.context.request_retire
                    }
                    _ => return Err(VaultNativeStatus::InvalidHandle),
                },
                RoundSession::Active(active) => match &active.phase {
                    ActiveRoundPhase::Preparing(value) if value.intake_scan == Some(scan.0) => {
                        value.request_retire
                    }
                    _ => return Err(VaultNativeStatus::InvalidHandle),
                },
                RoundSession::Staging(_) => return Err(VaultNativeStatus::InvalidHandle),
                RoundSession::Responded(_) => return Err(VaultNativeStatus::InvalidHandle),
            },
            SessionState::Idle => {
                let closing = viewing
                    .round
                    .closing
                    .as_ref()
                    .ok_or(VaultNativeStatus::InvalidHandle)?;
                if closing.owner != ClosingRoundOwner::Intake(scan.0)
                    || closing.intent != ClosingIntent::RequestLoss
                {
                    return Err(VaultNativeStatus::InvalidHandle);
                }
                closing.request_retire
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        let retirement = match viewing.round.closing.as_ref() {
            Some(closing)
                if closing.owner == ClosingRoundOwner::Intake(scan.0)
                    && closing.request_retire == request_retire
                    && closing.intent == ClosingIntent::RequestLoss =>
            {
                None
            }
            Some(_) => return Err(VaultNativeStatus::InvalidHandle),
            None => retire_for_request_loss(&mut viewing, &mut session)?,
        };
        RoundRetirementTransaction::exact(&viewing.round, retirement)?
    };
    let retirement = retirement.release();
    let mut viewing = viewing_api::healthy_lock()?;
    if retirement.finish_exact(&mut viewing)? {
        Ok(())
    } else {
        Err(VaultNativeStatus::Pending)
    }
}

impl ActiveRoundSession {
    fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.lineage.is_current(viewing)
    }
}

/// Reserves and prepares one round-zero unit. This performs no authentication
/// and grants no signing or prefix-publication authority.
pub fn prepare_round_zero(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: NativeSigningRoundLimits,
) -> Result<RoundBegin, VaultNativeStatus> {
    prepare_round(request, policy, limits, PrepareMode::RoundZero)
}

/// Reserves and prepares the exact next round from the native-owned accepted
/// prefix. The caller cannot supply or import continuation authority.
pub fn prepare_continuation(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: NativeSigningRoundLimits,
) -> Result<RoundBegin, VaultNativeStatus> {
    prepare_round(request, policy, limits, PrepareMode::Continuation)
}

fn prepare_round(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: NativeSigningRoundLimits,
    mode: PrepareMode,
) -> Result<RoundBegin, VaultNativeStatus> {
    let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let request_retire = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let fresh_terminal = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let request_identity = RoundRequestIdentity::from_request(&request)?;
    let opened_at = Instant::now();
    let fresh_expires_at = deadline(opened_at)?;
    let fresh_lifetime = qr_lifetime::QrLifetime::capture_at(opened_at, SESSION_TIMEOUT)?;
    let (generation, terminal_cancel, claim, prior, lifetime, expires_at) = {
        let mut viewing = viewing_api::healthy_lock()?;
        if viewing.round.closing.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        if viewing_api::selection_mutation_pending(&viewing) {
            return Err(VaultNativeStatus::Pending);
        }
        let identity = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let generation = viewing.generation;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        if !session.is_idle() {
            return Err(VaultNativeStatus::Pending);
        }
        let (lineage, prior, lifetime) = match mode {
            PrepareMode::RoundZero => {
                if viewing.round.accepted.is_some() {
                    return Err(VaultNativeStatus::Pending);
                }
                let account = identity.signing_account().account_context();
                if request_identity.network != account.network() {
                    return Err(VaultNativeStatus::NetworkMismatch);
                }
                if request_identity.account_commitment != account.account_commitment() {
                    return Err(VaultNativeStatus::BindingMismatch);
                }
                if request_identity.round_index != 0 {
                    return Err(VaultNativeStatus::RoundContinuationUnavailable);
                }
                if request_identity.expected_prefix.is_some() {
                    return Err(VaultNativeStatus::BindingMismatch);
                }
                (ActiveLineage::RoundZero, None, fresh_lifetime)
            }
            PrepareMode::Continuation => {
                let accepted = viewing
                    .round
                    .accepted
                    .as_ref()
                    .ok_or(VaultNativeStatus::ViewingStale)?;
                let selected = accepted
                    .selected_identity
                    .as_ref()
                    .ok_or(VaultNativeStatus::ViewingStale)?;
                if accepted.delivery != RoundDeliveryState::ContinuationEligible
                    || accepted.generation != generation
                    || Some(accepted.origin) != viewing_api::selected_origin(&viewing)
                    || !Arc::ptr_eq(selected, &identity)
                    || request_identity.operation_id
                        != accepted.accepted.binding.request.operation_id
                    || request_identity.network != accepted.accepted.binding.request.network
                    || request_identity.account_commitment
                        != accepted.accepted.binding.request.account_commitment
                    || request_identity.manifest_digest
                        != accepted.accepted.binding.request.manifest_digest
                    || request_identity.expected_prefix
                        != Some(AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()))
                    || request_identity.round_index
                        != accepted
                            .accepted
                            .binding
                            .request
                            .round_index
                            .checked_add(1)
                            .ok_or(VaultNativeStatus::ResourceLimit)?
                    || request_identity.first_ordinal
                        != accepted.accepted.binding.request.end_ordinal
                {
                    return Err(VaultNativeStatus::BindingMismatch);
                }
                let anchor = ContinuationAnchor {
                    accepted: Arc::clone(&accepted.accepted),
                    selected_identity: Arc::clone(selected),
                    generation,
                    origin: accepted.origin,
                    terminal_cancel: accepted.terminal_cancel,
                };
                (
                    ActiveLineage::Continuation(anchor),
                    Some(Arc::clone(&accepted.accepted.prefix)),
                    accepted.lifetime,
                )
            }
        };
        let expires_at = lifetime.deadline().unwrap_or(fresh_expires_at);
        let terminal_cancel = lineage.terminal_cancel(fresh_terminal);
        let claim = arm_worker(&mut viewing, Arc::clone(&identity), None)?;
        session.state = SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
            lineage,
            phase: ActiveRoundPhase::Preparing(RoundPreparing {
                handle,
                request_retire,
                terminal_cancel,
                request: request_identity,
                opened_at,
                deadline: expires_at,
                lifetime,
                generation,
                intake_scan: None,
                intake_progress: RoundScanProgress::default(),
            }),
        })));
        (
            generation,
            terminal_cancel,
            claim,
            prior,
            lifetime,
            expires_at,
        )
    };
    complete_preparation(
        PreparationWork {
            request,
            policy: crate::branch_admission::RoundAdmission::Exact(policy),
            limits,
            request_identity,
            handle,
            request_retire,
            terminal_cancel,
            opened_at,
            expires_at,
            lifetime,
            generation,
            prior,
            intake_scan: None,
        },
        claim,
    )
}

struct PreparationWork {
    request: SigningRoundRequest,
    policy: crate::branch_admission::RoundAdmission,
    limits: NativeSigningRoundLimits,
    request_identity: RoundRequestIdentity,
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    expires_at: Instant,
    lifetime: qr_lifetime::QrLifetime,
    generation: u64,
    prior: Option<Arc<ComputedSigningPrefix>>,
    intake_scan: Option<[u8; HANDLE_BYTES]>,
}

fn complete_preparation(
    work: PreparationWork,
    claim: RoundWorkerClaim,
) -> Result<RoundBegin, VaultNativeStatus> {
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Preparing(work.handle), claim);
    let payload_probe = WorkerPayloadProbe::new();
    let PreparationWork {
        request,
        policy,
        limits,
        request_identity,
        handle,
        request_retire,
        terminal_cancel,
        opened_at,
        expires_at,
        lifetime,
        generation,
        prior,
        intake_scan,
    } = work;
    let identity = phase_guard.claim().identity();
    let policy = policy.resolve(&request)?;

    let prepared = match prior {
        Some(prior) => identity.prepare_signing_round_continuation(policy, request, prior, limits),
        None => identity.prepare_signing_round_zero(policy, request, limits),
    }
    .map_err(map_prepare);
    let prepared = prepared?;
    let projection = prepared
        .response_projection(display::SPEND_RESPONSE_FRAGMENT_BYTES)
        .map_err(map_projection)?;
    let (projected_response_canonical_bytes, projected_response_fragment_count) =
        projected_response_geometry(projection.canonical_bytes(), projection.fragment_count());
    validate_projected_response_geometry(
        projected_response_canonical_bytes,
        projected_response_fragment_count,
    )?;
    let geometry = RoundResponseGeometry {
        canonical_bytes: projected_response_canonical_bytes,
        fragment_count: projected_response_fragment_count,
        max_qr_side: None,
        qr_payload_bytes: None,
    };
    let payload = prepared
        .encode_member_review_payload()
        .map_err(map_projection)?;
    let projected_prefix_digest = prepared.projected_prefix_digest();
    let aggregate_review_hash = *prepared.review().binding().as_bytes();
    #[cfg(test)]
    pause_before_round_projection_for_test();
    let review_json = spend_api::encode_round_review_json(
        spend_api::RoundReviewProjectionFacts {
            voting: prepared.review().voting_delegation(),
            operation_id: request_identity.operation_id.as_bytes(),
            manifest_digest: request_identity.manifest_digest.as_bytes(),
            round_index: request_identity.round_index,
            round_count: prepared.round_count(),
            first_ordinal: request_identity.first_ordinal,
            end_ordinal: request_identity.end_ordinal,
            expected_prefix_digest: request_identity
                .expected_prefix
                .as_ref()
                .map(AcceptedPrefixDigest::as_bytes),
            projected_prefix_digest: &projected_prefix_digest,
            final_round: prepared.final_round(),
            review_binding: &aggregate_review_hash,
            fee_zat: prepared.review().fee_zat(),
            change_index_unusual: prepared.review().change_index_unusual(),
            member_change_index_reviews: prepared.review().member_change_index_reviews(),
            total_leaving_zat: prepared.review().total_leaving_zat(),
            projected_response_canonical_bytes,
            projected_response_fragment_count,
            pools: prepared.review().pools(),
            verified_intermediates: prepared.review().verified_intermediates(),
        },
        prepared.member_reviews_with_hashes(),
    )?;
    let mut pools = Vec::new();
    pools
        .try_reserve_exact(prepared.review().pools().len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    pools.extend_from_slice(prepared.review().pools());
    let mut verified_intermediates = Vec::new();
    verified_intermediates
        .try_reserve_exact(prepared.review().verified_intermediates().len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    verified_intermediates.extend_from_slice(prepared.review().verified_intermediates());
    let review = Arc::new(RoundReviewData {
        payload,
        review_json,
        binding: prepared.review().binding(),
        fee_zat: prepared.review().fee_zat(),
        total_leaving_zat: prepared.review().total_leaving_zat(),
        pools,
        verified_intermediates,
        geometry,
    });
    let one_time = crate::one_time_policy::Claim::capture(
        prepared.member_reviews_with_hashes().any(|(_, review, _)| {
            review.payment().is_some_and(|payment| {
                payment
                    .inputs
                    .iter()
                    .any(|input| input.address_source != vault_core::spend::AddressSource::Standard)
            })
        }),
    )?;
    let binding = RoundOwnerBinding {
        one_time,
        request: request_identity,
        review: review.binding,
        prefix: AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
        final_round: prepared.final_round(),
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_FINAL_FENCE_PAUSE);
    let begin_remaining_ms = {
        let viewing = viewing_api::healthy_lock()?;
        not_expired_lifetime(lifetime)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if !round.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Preparing(current) = &round.phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if current.handle != handle
            || current.request != request_identity
            || current.generation != generation
            || current.opened_at != opened_at
            || current.deadline != expires_at
            || current.lifetime != lifetime
            || current.intake_scan != intake_scan
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        round.phase = ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
            handle,
            request_retire,
            terminal_cancel,
            opened_at,
            lifetime,
            generation,
            binding,
            prepared,
            review,
        }));
        lifetime.remaining_ms()
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_REPLY_PAUSE);
    drop(payload_probe);
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundBegin {
        review: RoundReviewHandle(handle),
        request_retire: RoundRequestRetireToken(request_retire),
        terminal_cancel: RoundTerminalCancelToken(terminal_cancel),
        lifetime_kind: lifetime.kind(),
        remaining_ms: begin_remaining_ms,
    })
}

fn complete_staged_preparation(
    work: PreparationWork,
    classification: RoundRequestClassification,
    claim: RoundWorkerClaim,
) -> Result<RoundBegin, VaultNativeStatus> {
    let scan = work.intake_scan.ok_or(VaultNativeStatus::Internal)?;
    let stage_guard = ExactStageGuard::new(scan, work.handle, claim)?;
    let payload_probe = WorkerPayloadProbe::new();
    let PreparationWork {
        request,
        policy,
        limits,
        request_identity,
        handle,
        request_retire,
        terminal_cancel,
        opened_at,
        expires_at,
        lifetime,
        generation,
        prior,
        intake_scan,
    } = work;
    if !matches!(
        classification,
        RoundRequestClassification::Successor | RoundRequestClassification::Replacement
    ) {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    let identity = stage_guard.claim().identity();
    let policy = policy.resolve(&request)?;
    let prepared = match classification {
        RoundRequestClassification::Successor => identity.prepare_signing_round_continuation(
            policy,
            request,
            prior.ok_or(VaultNativeStatus::BindingMismatch)?,
            limits,
        ),
        RoundRequestClassification::Replacement => {
            identity.prepare_signing_round_zero(policy, request, limits)
        }
        _ => unreachable!(),
    }
    .map_err(map_prepare)?;
    let projection = prepared
        .response_projection(display::SPEND_RESPONSE_FRAGMENT_BYTES)
        .map_err(map_projection)?;
    let (projected_response_canonical_bytes, projected_response_fragment_count) =
        projected_response_geometry(projection.canonical_bytes(), projection.fragment_count());
    validate_projected_response_geometry(
        projected_response_canonical_bytes,
        projected_response_fragment_count,
    )?;
    let geometry = RoundResponseGeometry {
        canonical_bytes: projected_response_canonical_bytes,
        fragment_count: projected_response_fragment_count,
        max_qr_side: None,
        qr_payload_bytes: None,
    };
    let payload = prepared
        .encode_member_review_payload()
        .map_err(map_projection)?;
    let projected_prefix_digest = prepared.projected_prefix_digest();
    let aggregate_review_hash = *prepared.review().binding().as_bytes();
    #[cfg(test)]
    pause_before_round_projection_for_test();
    let review_json = spend_api::encode_round_review_json(
        spend_api::RoundReviewProjectionFacts {
            voting: prepared.review().voting_delegation(),
            operation_id: request_identity.operation_id.as_bytes(),
            manifest_digest: request_identity.manifest_digest.as_bytes(),
            round_index: request_identity.round_index,
            round_count: prepared.round_count(),
            first_ordinal: request_identity.first_ordinal,
            end_ordinal: request_identity.end_ordinal,
            expected_prefix_digest: request_identity
                .expected_prefix
                .as_ref()
                .map(AcceptedPrefixDigest::as_bytes),
            projected_prefix_digest: &projected_prefix_digest,
            final_round: prepared.final_round(),
            review_binding: &aggregate_review_hash,
            fee_zat: prepared.review().fee_zat(),
            change_index_unusual: prepared.review().change_index_unusual(),
            member_change_index_reviews: prepared.review().member_change_index_reviews(),
            total_leaving_zat: prepared.review().total_leaving_zat(),
            projected_response_canonical_bytes,
            projected_response_fragment_count,
            pools: prepared.review().pools(),
            verified_intermediates: prepared.review().verified_intermediates(),
        },
        prepared.member_reviews_with_hashes(),
    )?;
    let mut pools = Vec::new();
    pools
        .try_reserve_exact(prepared.review().pools().len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    pools.extend_from_slice(prepared.review().pools());
    let mut verified_intermediates = Vec::new();
    verified_intermediates
        .try_reserve_exact(prepared.review().verified_intermediates().len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    verified_intermediates.extend_from_slice(prepared.review().verified_intermediates());
    let review = Arc::new(RoundReviewData {
        payload,
        review_json,
        binding: prepared.review().binding(),
        fee_zat: prepared.review().fee_zat(),
        total_leaving_zat: prepared.review().total_leaving_zat(),
        pools,
        verified_intermediates,
        geometry,
    });
    let one_time = crate::one_time_policy::Claim::capture(
        prepared.member_reviews_with_hashes().any(|(_, review, _)| {
            review.payment().is_some_and(|payment| {
                payment
                    .inputs
                    .iter()
                    .any(|input| input.address_source != vault_core::spend::AddressSource::Standard)
            })
        }),
    )?;
    let binding = RoundOwnerBinding {
        one_time,
        request: request_identity,
        review: review.binding,
        prefix: AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
        final_round: prepared.final_round(),
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_FINAL_FENCE_PAUSE);
    let (effective_lifetime, predecessor, retired_accepted) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let selected = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        if viewing.generation != generation
            || !Arc::ptr_eq(&selected, stage_guard.claim().identity())
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundStagePhase::Preparing(current) = &staging.phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if current.handle != handle
            || current.request != request_identity
            || current.generation != generation
            || current.opened_at != opened_at
            || current.deadline != expires_at
            || current.lifetime != lifetime
            || current.intake_scan != intake_scan
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement
            || !accepted.is_current(&viewing)
            || !Arc::ptr_eq(&accepted.accepted, &staging.predecessor.published)
            || accepted.request_retire != staging.predecessor.value.request_retire
            || accepted.terminal_cancel != staging.predecessor.value.terminal_cancel
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let effective_lifetime = match classification {
            RoundRequestClassification::Successor => {
                not_expired_lifetime(staging.predecessor.value.lifetime)?;
                not_expired_lifetime(lifetime)?;
                if lifetime != staging.predecessor.value.lifetime {
                    return Err(VaultNativeStatus::ViewingStale);
                }
                staging.predecessor.value.lifetime
            }
            RoundRequestClassification::Replacement => staging.fresh_lifetime,
            _ => unreachable!(),
        };
        not_expired_lifetime(effective_lifetime)?;
        let origin =
            viewing_api::selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?;
        if classification == RoundRequestClassification::Successor {
            if staging.predecessor.value.binding.final_round
                || terminal_cancel != staging.predecessor.value.terminal_cancel
            {
                return Err(VaultNativeStatus::BindingMismatch);
            }
        } else if !staging.predecessor.value.binding.final_round
            || request_identity.operation_id
                == staging.predecessor.value.binding.request.operation_id
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!()
        };
        let RoundSession::Staging(staging) = *round else {
            unreachable!()
        };
        let predecessor = staging.predecessor;
        let retired_accepted = if classification == RoundRequestClassification::Replacement {
            viewing.round.accepted.take()
        } else {
            viewing
                .round
                .accepted
                .as_mut()
                .expect("validated accepted predecessor")
                .delivery = RoundDeliveryState::ContinuationEligible;
            None
        };
        let lineage = if classification == RoundRequestClassification::Successor {
            ActiveLineage::Continuation(ContinuationAnchor {
                accepted: Arc::clone(
                    &viewing
                        .round
                        .accepted
                        .as_ref()
                        .expect("retained predecessor")
                        .accepted,
                ),
                selected_identity: Arc::clone(&selected),
                generation,
                origin,
                terminal_cancel,
            })
        } else {
            ActiveLineage::RoundZero
        };
        session.state = SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
            lineage,
            phase: ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
                handle,
                request_retire,
                terminal_cancel,
                opened_at,
                lifetime: effective_lifetime,
                generation,
                binding,
                prepared,
                review,
            })),
        })));
        (effective_lifetime, predecessor, retired_accepted)
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    drop(predecessor);
    drop(retired_accepted);
    drop(payload_probe);
    let claim = stage_guard.disarm();
    drop(claim);
    Ok(RoundBegin {
        review: RoundReviewHandle(handle),
        request_retire: RoundRequestRetireToken(request_retire),
        terminal_cancel: RoundTerminalCancelToken(terminal_cancel),
        lifetime_kind: effective_lifetime.kind(),
        remaining_ms: effective_lifetime.remaining_ms(),
    })
}

pub fn review(handle: RoundReviewHandle) -> Result<RoundReviewSnapshot, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let mut viewing = viewing_api::healthy_lock()?;
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let SessionState::Round(round) = &mut session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    let RoundSession::Active(round) = round.as_mut() else {
        return Err(VaultNativeStatus::Pending);
    };
    if !round.is_current(&viewing) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let ActiveRoundPhase::Reviewing(value) = &round.phase else {
        return Err(VaultNativeStatus::Pending);
    };
    if value.handle != handle.0 {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    not_expired_lifetime(value.lifetime)?;
    if value.generation != viewing.generation {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let data = Arc::clone(&value.review);
    let remaining_ms = value.lifetime.remaining_ms();
    let claim = arm_worker(&mut viewing, identity, None)?;
    Ok(RoundReviewSnapshot {
        data: Some(data),
        claim: Some(claim),
        lifetime_kind: value.lifetime.kind(),
        remaining_ms,
    })
}

pub fn approve(
    handle: RoundReviewHandle,
    observed: SigningRoundReviewBinding,
) -> Result<RoundApproveResult, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let reservation = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let (prepared, marker, review, claim) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let identity = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(VaultNativeStatus::Pending);
        };
        if !round.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Reviewing(value) = &round.phase else {
            return Err(VaultNativeStatus::Pending);
        };
        if value.handle != handle.0 {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if value.binding.review != observed {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        value.binding.one_time.check()?;
        not_expired_lifetime(value.lifetime)?;
        if value.generation != viewing.generation {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, None)?;
        let action_deadline = value.lifetime.bounded_action_deadline(SESSION_TIMEOUT)?;
        let replacement = RoundApproving {
            reservation,
            handle: value.handle,
            request_retire: value.request_retire,
            terminal_cancel: value.terminal_cancel,
            opened_at: value.opened_at,
            deadline: action_deadline,
            lifetime: value.lifetime,
            generation: value.generation,
            binding: value.binding,
        };
        let ActiveRoundPhase::Reviewing(value) =
            std::mem::replace(&mut round.phase, ActiveRoundPhase::Approving(replacement))
        else {
            unreachable!()
        };
        let value = *value;
        (
            value.prepared,
            (
                value.handle,
                value.request_retire,
                value.terminal_cancel,
                value.opened_at,
                action_deadline,
                value.generation,
                value.binding,
                value.lifetime,
            ),
            value.review,
            claim,
        )
    };
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Approving(reservation), claim);
    let operation = prepared.approve(observed).map_err(|error| match error {
        vault_core::native_operation::SigningRoundApprovalError::BindingMismatch => {
            VaultNativeStatus::BindingMismatch
        }
        vault_core::native_operation::SigningRoundApprovalError::EntropyUnavailable => {
            VaultNativeStatus::Unavailable
        }
    });
    let operation = operation?;
    let lease = *operation.lease_bytes();
    #[cfg(test)]
    pause_cleanup_once_for_test(&APPROVE_FINAL_FENCE_PAUSE);
    let remaining_ms = {
        let viewing = viewing_api::healthy_lock()?;
        if viewing.generation != marker.5 {
            return Err(VaultNativeStatus::ViewingStale);
        }
        not_expired(marker.4)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if !round.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Approving(current) = &round.phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if current.reservation != reservation
            || current.handle != marker.0
            || current.opened_at != marker.3
            || current.deadline != marker.4
            || current.generation != marker.5
            || current.binding != marker.6
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let remaining_ms = positive_remaining_ms(marker.4)?;
        let expected_geometry = review.geometry;
        round.phase = ActiveRoundPhase::Authorizing(Box::new(RoundAuthorizing {
            handle: marker.0,
            request_retire: marker.1,
            terminal_cancel: marker.2,
            opened_at: marker.3,
            deadline: marker.4,
            lifetime: marker.7,
            generation: marker.5,
            binding: marker.6,
            operation,
            review,
            lease: Zeroizing::new(lease),
            expected_geometry,
        }));
        remaining_ms
    };
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundApproveResult {
        lease: RoundLease(Zeroizing::new(lease)),
        lifetime_kind: qr_lifetime::QR_LIFETIME_TIMED,
        remaining_ms,
    })
}

pub fn rollback_authorization(lease: RoundLease) -> Result<(u32, u32), VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let viewing = viewing_api::healthy_lock()?;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let SessionState::Round(round) = &mut session.state else {
        return Err(VaultNativeStatus::InvalidLease);
    };
    let RoundSession::Active(round) = round.as_mut() else {
        return Err(VaultNativeStatus::InvalidLease);
    };
    if !round.is_current(&viewing) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let ActiveRoundPhase::Authorizing(value) = &round.phase else {
        return Err(VaultNativeStatus::InvalidLease);
    };
    if *value.lease != *lease.0 {
        return Err(VaultNativeStatus::InvalidLease);
    }
    not_expired_lifetime(value.lifetime)?;
    if value.generation != viewing.generation {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let placeholder = RoundApproving {
        reservation: [0; HANDLE_BYTES],
        handle: value.handle,
        request_retire: value.request_retire,
        terminal_cancel: value.terminal_cancel,
        opened_at: value.opened_at,
        deadline: value.deadline,
        lifetime: value.lifetime,
        generation: value.generation,
        binding: value.binding,
    };
    let ActiveRoundPhase::Authorizing(value) =
        std::mem::replace(&mut round.phase, ActiveRoundPhase::Approving(placeholder))
    else {
        unreachable!()
    };
    let value = *value;
    let lifetime = value.lifetime;
    round.phase = ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
        handle: value.handle,
        request_retire: value.request_retire,
        terminal_cancel: value.terminal_cancel,
        opened_at: value.opened_at,
        lifetime,
        generation: value.generation,
        binding: value.binding,
        prepared: value.operation.into_prepared(),
        review: value.review,
    }));
    Ok((lifetime.kind(), lifetime.remaining_ms()))
}

pub(crate) fn approve_observed(
    handle: RoundReviewHandle,
    observed: &[u8; 32],
) -> Result<RoundApproveResult, VaultNativeStatus> {
    let snapshot = review(handle)?;
    let binding = snapshot.review_binding();
    if binding.as_bytes() != observed {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    drop(snapshot);
    approve(handle, binding)
}

pub fn finish(
    lease: RoundLease,
    protected_record: &[u8],
) -> Result<RoundFinishResult, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let acknowledgement = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let (operation, marker, claim) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let authorization =
            viewing_api::selected_authorization_claim(&viewing, viewing.generation)?;
        let identity = authorization.identity_arc();
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if !round.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Authorizing(value) = &round.phase else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *value.lease != *lease.0 {
            return Err(VaultNativeStatus::InvalidLease);
        }
        value.binding.one_time.check()?;
        not_expired_lifetime(value.lifetime)?;
        if value.generation != viewing.generation {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, Some(authorization))?;
        let replacement = RoundSigning {
            handle: value.handle,
            request_retire: value.request_retire,
            terminal_cancel: value.terminal_cancel,
            opened_at: value.opened_at,
            deadline: value.deadline,
            lifetime: value.lifetime,
            generation: value.generation,
            binding: value.binding,
            lease: Zeroizing::new(*value.lease),
            expected_geometry: value.expected_geometry,
        };
        let ActiveRoundPhase::Authorizing(value) =
            std::mem::replace(&mut round.phase, ActiveRoundPhase::Signing(replacement))
        else {
            unreachable!()
        };
        let value = *value;
        (
            value.operation,
            (
                value.handle,
                value.request_retire,
                value.terminal_cancel,
                value.deadline,
                value.generation,
                value.binding,
                value.expected_geometry,
                value.lifetime,
            ),
            claim,
        )
    };
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Signing(marker.0), claim);
    let payload_probe = WorkerPayloadProbe::new();
    let operation = operation;
    let lease = lease;
    let authorization = phase_guard.claim().authorization();

    let material = vault_api::selected_material(protected_record)?;
    if !viewing_api::selected_authorization_is_current(authorization)? {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    let authorized_identity = authorization.identity_arc();
    let completed = match authorization.passphrase() {
        Some(passphrase) => material.finish_signing_round_with_passphrase_authorized(
            operation,
            lease.as_bytes(),
            passphrase,
            &authorized_identity,
        ),
        None => material.finish_signing_round_authorized(
            operation,
            lease.as_bytes(),
            &authorized_identity,
        ),
    }
    .map_err(|error| match error {
        vault_core::native_vault::VaultSigningRoundFinishError::Material(_) => {
            VaultNativeStatus::SigningFailed
        }
        vault_core::native_vault::VaultSigningRoundFinishError::Round(error) => map_finish(error),
    })?;
    #[cfg(test)]
    let completed = match COMPLETED_RESPONSE_OVERRIDE.with(|value| value.take()) {
        Some(response) => completed
            .replace_response_for_test(response)
            .map_err(|_| VaultNativeStatus::ResponseLimit)?,
        None => completed,
    };
    let canonical = completed
        .response()
        .encode_sensitive()
        .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    if canonical.as_slice() != completed.canonical_response() {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    drop(canonical);
    let geometry = map_geometry(
        display::signing_round_response_geometry(completed.response())
            .map_err(|_| VaultNativeStatus::ResponseLimit)?,
    );
    if geometry.canonical_bytes != marker.6.canonical_bytes
        || geometry.fragment_count != marker.6.fragment_count
    {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    let metadata = display::signing_round_response_display(
        completed.response(),
        display::SigningRoundResponseGeometry {
            canonical_bytes: geometry.canonical_bytes,
            fragment_count: geometry.fragment_count,
            max_side: geometry
                .max_qr_side
                .ok_or(VaultNativeStatus::ResponseLimit)?,
            qr_payload_bytes: geometry
                .qr_payload_bytes
                .ok_or(VaultNativeStatus::ResponseLimit)?,
        },
    )
    .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    let (response, prefix) = completed.into_publication_parts();
    let response = Arc::new(RoundResponsePayload {
        response,
        metadata,
        geometry,
    });
    let accepted = Arc::new(AcceptedLogicalPrefix {
        prefix: Arc::new(prefix),
        binding: marker.5,
    });
    #[cfg(test)]
    pause_before_publication_for_test();
    let remaining_ms = {
        let mut viewing = viewing_api::healthy_lock()?;
        if !authorization.is_current(&viewing) || viewing.generation != marker.4 {
            return Err(VaultNativeStatus::ViewingStale);
        }
        marker.5.one_time.check()?;
        not_expired(marker.3)?;
        let selected_identity = authorization.identity_arc();
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if !round.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Signing(current) = &round.phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if current.handle != marker.0
            || *current.lease != *lease.0
            || current.binding != marker.5
            || current.opened_at >= current.deadline
            || current.deadline != marker.3
            || current.generation != marker.4
            || current.expected_geometry != marker.6
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        RoundRetirement::preflight(&viewing.round)?;
        let origin = authorization.origin();
        let responded = RoundSession::Responded(RoundRespondedSession {
            published: Arc::clone(&accepted),
            value: RoundResponded {
                handle: marker.0,
                request_retire: marker.1,
                terminal_cancel: marker.2,
                acknowledgement,
                deadline: marker.3,
                lifetime: marker.7,
                generation: marker.4,
                binding: marker.5,
                response,
            },
        });
        let accepted_owner = AcceptedPrefixOwner {
            accepted,
            generation: marker.4,
            origin,
            selected_identity: Some(selected_identity),
            request_retire: marker.1,
            terminal_cancel: marker.2,
            delivery: RoundDeliveryState::AwaitingExplicitAcknowledgement,
            lifetime: marker.7,
        };
        let remaining_ms = marker.7.remaining_ms();
        let retired_session =
            std::mem::replace(&mut session.state, SessionState::Round(Box::new(responded)));
        let retired_accepted = viewing.round.accepted.replace(accepted_owner);
        let retirement = RoundRetirement::new_preflighted(
            &mut viewing.round,
            Some(retired_session),
            retired_accepted,
            None,
        );
        drop(session);
        drop(viewing);
        #[cfg(test)]
        pause_cleanup_once_for_test(&PUBLICATION_RETIREMENT_DROP_PAUSE);
        drop(retirement);
        remaining_ms
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&FINISH_PUBLICATION_PAUSE);
    drop(lease);
    drop(payload_probe);
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundFinishResult {
        response: RoundResponseHandle {
            handle: marker.0,
            acknowledgement,
        },
        lifetime_kind: marker.7.kind(),
        remaining_ms,
    })
}

pub fn redisplay(handle: RoundResponseHandle) -> Result<RoundResponseSnapshot, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let (response, claim, lifetime) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let identity = Arc::clone(
            accepted
                .selected_identity
                .as_ref()
                .ok_or(VaultNativeStatus::ViewingStale)?,
        );
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let responded = match round.as_ref() {
            RoundSession::Responded(responded) => responded,
            RoundSession::Staging(staging) => &staging.predecessor,
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let value = &responded.value;
        if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        not_expired_lifetime(value.lifetime)?;
        if value.generation != viewing.generation
            || value.response.geometry.canonical_bytes
                != value.response.response.canonical_response().len()
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let response = Arc::clone(&value.response);
        let claim = arm_worker(&mut viewing, identity, None)?;
        (response, claim, value.lifetime)
    };
    let worker = RedisplayWorker::new(response, claim);
    let mut bytes = Zeroizing::new(Vec::new());
    bytes
        .try_reserve_exact(worker.response().metadata.len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    bytes.extend_from_slice(&worker.response().metadata);
    #[cfg(test)]
    pause_before_redisplay_fence_for_test();
    let remaining_ms = {
        let viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let responded = match round.as_ref() {
            RoundSession::Responded(responded) => responded,
            RoundSession::Staging(staging) => &staging.predecessor,
            _ => return Err(VaultNativeStatus::ViewingStale),
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let current = &responded.value;
        not_expired_lifetime(current.lifetime)?;
        if current.handle != handle.handle
            || current.acknowledgement != handle.acknowledgement
            || !Arc::ptr_eq(&current.response, worker.response())
            || current.lifetime != lifetime
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        current.lifetime.remaining_ms()
    };
    let claim = worker.into_claim();
    Ok(RoundResponseSnapshot {
        data: Some(bytes),
        claim: Some(claim),
        lifetime_kind: lifetime.kind(),
        remaining_ms,
    })
}

pub fn response_frame(
    handle: RoundResponseHandle,
    index: usize,
) -> Result<RoundResponseFrameSnapshot, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let (response, claim, lifetime, frame_count) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let identity = Arc::clone(
            accepted
                .selected_identity
                .as_ref()
                .ok_or(VaultNativeStatus::ViewingStale)?,
        );
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let responded = match round.as_ref() {
            RoundSession::Responded(responded) => responded,
            RoundSession::Staging(staging) => &staging.predecessor,
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let value = &responded.value;
        if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        not_expired_lifetime(value.lifetime)?;
        if value.generation != viewing.generation
            || value.response.geometry.canonical_bytes
                != value.response.response.canonical_response().len()
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let (_, frame_count, _) =
            display::signing_round_response_slot(value.response.geometry.canonical_bytes, index)
                .ok_or(VaultNativeStatus::InvalidInput)?;
        let response = Arc::clone(&value.response);
        let claim = arm_worker(&mut viewing, identity, None)?;
        (response, claim, value.lifetime, frame_count)
    };
    let worker = RedisplayWorker::new(response, claim);
    let expected = display::SigningRoundResponseGeometry {
        canonical_bytes: worker.response().geometry.canonical_bytes,
        fragment_count: worker.response().geometry.fragment_count,
        max_side: worker
            .response()
            .geometry
            .max_qr_side
            .ok_or(VaultNativeStatus::ResponseLimit)?,
        qr_payload_bytes: worker
            .response()
            .geometry
            .qr_payload_bytes
            .ok_or(VaultNativeStatus::ResponseLimit)?,
    };
    let frame = display::signing_round_response_frame(
        worker.response().response.response(),
        expected,
        index,
    )
    .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    #[cfg(test)]
    pause_before_redisplay_fence_for_test();
    let remaining_ms = {
        let viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement
            || !accepted.is_current(&viewing)
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let responded = match round.as_ref() {
            RoundSession::Responded(responded) => responded,
            RoundSession::Staging(staging) => &staging.predecessor,
            _ => return Err(VaultNativeStatus::ViewingStale),
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let current = &responded.value;
        not_expired_lifetime(current.lifetime)?;
        if current.handle != handle.handle
            || current.acknowledgement != handle.acknowledgement
            || !Arc::ptr_eq(&current.response, worker.response())
            || current.lifetime != lifetime
            || current.response.geometry != worker.response().geometry
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        current.lifetime.remaining_ms()
    };
    let claim = worker.into_claim();
    Ok(RoundResponseFrameSnapshot {
        frame: Some(frame),
        claim: Some(claim),
        index,
        frame_count,
        lifetime_kind: lifetime.kind(),
        remaining_ms,
    })
}

pub fn mark_delivery_lost(
    handle: RoundResponseHandle,
) -> Result<RoundDeliveryState, VaultNativeStatus> {
    let (retirement, pending) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let generation = viewing.generation;
        let worker_pending = viewing.round.worker_count() != 0;
        let accepted = viewing
            .round
            .accepted
            .as_ref()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let responded = match round.as_ref() {
            RoundSession::Responded(responded) => responded,
            RoundSession::Staging(staging) => {
                let value = &staging.predecessor.value;
                if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement
                {
                    return Err(VaultNativeStatus::InvalidHandle);
                }
                return Err(VaultNativeStatus::Pending);
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let value = &responded.value;
        if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if value.generation != generation || accepted.generation != generation {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if !matches!(
            accepted.delivery,
            RoundDeliveryState::AwaitingExplicitAcknowledgement | RoundDeliveryState::DeliveryLost
        ) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if viewing.round.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        if worker_pending {
            viewing
                .round
                .accepted
                .as_mut()
                .expect("validated accepted round")
                .delivery = RoundDeliveryState::DeliveryLost;
            (None, true)
        } else {
            RoundRetirement::preflight(&viewing.round)?;
            let retired_session = std::mem::replace(&mut session.state, SessionState::Idle);
            let accepted = viewing
                .round
                .accepted
                .as_mut()
                .expect("validated accepted round");
            accepted.delivery = RoundDeliveryState::DeliveryLost;
            let retired_identity = accepted.selected_identity.take();
            (
                Some(RoundRetirement::new_preflighted(
                    &mut viewing.round,
                    Some(retired_session),
                    None,
                    retired_identity,
                )),
                false,
            )
        }
    };
    if pending {
        return Err(VaultNativeStatus::Pending);
    }
    #[cfg(test)]
    pause_cleanup_once_for_test(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
    drop(retirement);
    Ok(RoundDeliveryState::DeliveryLost)
}

/// Conceals the exact request on background, reset, or response loss without
/// treating an already-published prefix as unaccepted. Before publication this
/// retires the request; after publication it retains the prefix as
/// `DeliveryLost` until an explicit terminal logical-operation cancel.
pub fn conceal_request(token: RoundRequestRetireToken) -> Result<(), VaultNativeStatus> {
    let staged_cleanup = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let exact = matches!(
            &session.state,
            SessionState::Round(round) if matches!(round.as_ref(), RoundSession::Staging(staging) if match &staging.phase {
                RoundStagePhase::Intake(phase) => match phase.as_ref() {
                    RoundIntakePhase::Collecting(value) => value.context.request_retire == token.0,
                    RoundIntakePhase::Receiving(value) => value.request_retire == token.0,
                    RoundIntakePhase::AwaitingCameraStop(value) | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.request_retire == token.0,
                },
                RoundStagePhase::Preparing(value) => value.request_retire == token.0,
                RoundStagePhase::Closing(value) => value.request_retire == token.0,
            })
        );
        if exact {
            let scan = match &session.state {
                SessionState::Round(round) => match round.as_ref() {
                    RoundSession::Staging(staging) => {
                        stage_phase_scan(&staging.phase).ok_or(VaultNativeStatus::InvalidHandle)?
                    }
                    _ => unreachable!(),
                },
                _ => unreachable!(),
            };
            let workers_pending = viewing.round.worker_count() != 0;
            Some((
                begin_stage_rollback_locked(&mut viewing, &mut session, scan)?,
                workers_pending,
            ))
        } else {
            None
        }
    };
    if let Some((cleanup, workers_pending)) = staged_cleanup {
        match cleanup {
            StageRollbackCleanup::Stage { payload, expected } => {
                #[cfg(test)]
                pause_cleanup_once_for_test(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                drop(payload);
                if workers_pending {
                    return Err(VaultNativeStatus::Pending);
                }
                #[cfg(test)]
                pause_cleanup_once_for_test(&STAGE_ROLLBACK_DRAIN_PAUSE);
                return if finalize_stage_cleanup(expected)? {
                    Ok(())
                } else {
                    Err(VaultNativeStatus::Pending)
                };
            }
            StageRollbackCleanup::Finalizer { expected } => {
                return if !workers_pending && finalize_stage_cleanup(expected)? {
                    Ok(())
                } else {
                    Err(VaultNativeStatus::Pending)
                };
            }
            StageRollbackCleanup::DetachedReplacement(staging) => {
                #[cfg(test)]
                pause_cleanup_once_for_test(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                drop(staging);
                return if workers_pending {
                    Err(VaultNativeStatus::Pending)
                } else {
                    Ok(())
                };
            }
            StageRollbackCleanup::Retirement {
                retirement,
                expected,
            } => {
                drop(retirement);
                let mut viewing = viewing_api::healthy_lock()?;
                return if finish_exact_retirement(&mut viewing, expected)? {
                    Ok(())
                } else {
                    Err(VaultNativeStatus::Pending)
                };
            }
        }
    }
    let retirement = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let live_token = match &session.state {
            SessionState::Round(round) => Some(round.request_retire()),
            SessionState::Idle => viewing
                .round
                .closing
                .as_ref()
                .map(|closing| closing.request_retire),
            _ => None,
        };
        if live_token != Some(token.0) {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let retirement = match viewing.round.closing.as_ref() {
            Some(closing)
                if closing.request_retire == token.0
                    && closing.intent == ClosingIntent::RequestLoss =>
            {
                None
            }
            Some(closing) if closing.request_retire == token.0 => {
                return Err(VaultNativeStatus::Pending);
            }
            Some(_) => return Err(VaultNativeStatus::InvalidHandle),
            None => retire_for_request_loss(&mut viewing, &mut session)?,
        };
        RoundRetirementTransaction::exact(&viewing.round, retirement)?
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_DROP_PAUSE);
    let retirement = retirement.release();
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_FINAL_FENCE_PAUSE);
    let mut viewing = viewing_api::healthy_lock()?;
    if retirement.finish_exact(&mut viewing)? {
        Ok(())
    } else {
        Err(VaultNativeStatus::Pending)
    }
}

pub fn terminal_cancel(token: RoundTerminalCancelToken) -> Result<(), VaultNativeStatus> {
    let retirement = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let already_closing = if let Some(closing) = viewing.round.closing.as_ref() {
            if closing.terminal_cancel != token.0 {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            true
        } else {
            let live_token = viewing
                .round
                .accepted
                .as_ref()
                .map(|owner| owner.terminal_cancel)
                .or_else(|| match &session.state {
                    SessionState::Round(round) => round.terminal_cancel(),
                    _ => None,
                });
            if live_token != Some(token.0) {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            false
        };
        let mut retirement = if already_closing {
            None
        } else {
            retire_for_lifecycle(&mut viewing, &mut session)?
        };
        if already_closing {
            let marker = viewing
                .round
                .closing
                .as_ref()
                .ok_or(VaultNativeStatus::Internal)?;
            if let Some(accepted) = viewing.round.accepted.as_ref()
                && (accepted.terminal_cancel != token.0 || marker.generation != accepted.generation)
            {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            if viewing.round.worker_faulted() {
                return Err(VaultNativeStatus::Internal);
            }
            if marker.intent == ClosingIntent::RequestLoss && viewing.round.accepted.is_some() {
                RoundRetirement::preflight(&viewing.round)?;
                let accepted = viewing
                    .round
                    .accepted
                    .take()
                    .ok_or(VaultNativeStatus::Internal)?;
                retirement = Some(RoundRetirement::new_preflighted(
                    &mut viewing.round,
                    None,
                    Some(accepted),
                    None,
                ));
            }
            viewing
                .round
                .closing
                .as_mut()
                .expect("validated closing marker")
                .intent = ClosingIntent::Terminal;
        }
        RoundRetirementTransaction::exact(&viewing.round, retirement)?
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_DROP_PAUSE);
    let retirement = retirement.release();
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_FINAL_FENCE_PAUSE);
    let mut viewing = viewing_api::healthy_lock()?;
    if !retirement.finish_exact(&mut viewing)? {
        return Err(VaultNativeStatus::Pending);
    }
    Ok(())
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

    fn request_retire(&self) -> [u8; HANDLE_BYTES] {
        match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.request_retire,
                RoundIntakePhase::Receiving(value) => value.request_retire,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    value.context.request_retire
                }
            },
            Self::Staging(staging) => match &staging.phase {
                RoundStagePhase::Intake(phase) => match phase.as_ref() {
                    RoundIntakePhase::Collecting(value) => value.context.request_retire,
                    RoundIntakePhase::Receiving(value) => value.request_retire,
                    RoundIntakePhase::AwaitingCameraStop(value)
                    | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                        value.context.request_retire
                    }
                },
                RoundStagePhase::Preparing(value) => value.request_retire,
                RoundStagePhase::Closing(value) => value.request_retire,
            },
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.request_retire,
                ActiveRoundPhase::Reviewing(value) => value.request_retire,
                ActiveRoundPhase::Approving(value) => value.request_retire,
                ActiveRoundPhase::Authorizing(value) => value.request_retire,
                ActiveRoundPhase::Signing(value) => value.request_retire,
            },
            Self::Responded(value) => value.value.request_retire,
        }
    }

    fn terminal_cancel(&self) -> Option<[u8; HANDLE_BYTES]> {
        Some(match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.terminal_cancel,
                RoundIntakePhase::Receiving(value) => value.terminal_cancel,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    value.context.terminal_cancel
                }
            },
            Self::Staging(staging) => staging.predecessor.value.terminal_cancel,
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.terminal_cancel,
                ActiveRoundPhase::Reviewing(value) => value.terminal_cancel,
                ActiveRoundPhase::Approving(value) => value.terminal_cancel,
                ActiveRoundPhase::Authorizing(value) => value.terminal_cancel,
                ActiveRoundPhase::Signing(value) => value.terminal_cancel,
            },
            Self::Responded(value) => value.value.terminal_cancel,
        })
    }

    fn owner_key(&self) -> ClosingRoundOwner {
        match self {
            Self::Intake(intake) => ClosingRoundOwner::Intake(match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.scan,
                RoundIntakePhase::Receiving(value) => value.scan,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.scan,
            }),
            Self::Staging(staging) => {
                ClosingRoundOwner::Operation(staging.predecessor.value.binding.request.operation_id)
            }
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.intake_scan.map_or_else(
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
    accepted: Option<AcceptedPrefixOwner>,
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

#[derive(Clone, Copy)]
pub(super) struct RoundRetirementReceipt {
    expected: Option<ClosingRoundIdentity>,
    detached_payload: bool,
}

impl RoundRetirementTransaction {
    fn exact(
        runtime: &RoundRuntime,
        detached: Option<RoundRetirement>,
    ) -> Result<Self, VaultNativeStatus> {
        if runtime.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        let expected = runtime
            .closing_identity()
            .ok_or(VaultNativeStatus::Internal)?;
        Ok(Self {
            detached,
            expected: Some(expected),
        })
    }

    fn lifecycle(
        runtime: &RoundRuntime,
        detached: Option<RoundRetirement>,
    ) -> Result<Self, VaultNativeStatus> {
        if runtime.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        Ok(Self {
            detached,
            expected: runtime.closing_identity(),
        })
    }

    pub(super) fn identity(&self) -> Option<ClosingRoundIdentity> {
        self.expected
    }

    pub(super) fn has_detached_payload(&self) -> bool {
        self.detached.is_some()
    }

    pub(super) fn release(mut self) -> RoundRetirementReceipt {
        let detached_payload = self.detached.is_some();
        drop(self.detached.take());
        RoundRetirementReceipt {
            expected: self.expected,
            detached_payload,
        }
    }
}

impl RoundRetirementReceipt {
    pub(super) fn had_detached_payload(self) -> bool {
        self.detached_payload
    }

    pub(super) fn finish_lifecycle(self, viewing: &mut viewing_api::ViewingOwner) -> bool {
        viewing.round.finish_lifecycle(self.expected)
    }

    fn finish_exact(
        self,
        viewing: &mut viewing_api::ViewingOwner,
    ) -> Result<bool, VaultNativeStatus> {
        viewing
            .round
            .finish_exact(self.expected.ok_or(VaultNativeStatus::Internal)?)
    }
}

impl RoundRetirement {
    fn preflight(runtime: &RoundRuntime) -> Result<(), VaultNativeStatus> {
        runtime.work.preflight()
    }

    fn new_preflighted(
        runtime: &mut RoundRuntime,
        session: Option<SessionState>,
        accepted: Option<AcceptedPrefixOwner>,
        selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    ) -> Self {
        Self {
            session,
            accepted,
            selected_identity,
            payload_probe: Some(WorkerPayloadProbe::new()),
            drain: Some(RoundDrainClaim::acquire_preflighted(runtime)),
        }
    }
}

impl Drop for RoundRetirement {
    fn drop(&mut self) {
        drop(self.session.take());
        drop(self.accepted.take());
        drop(self.selected_identity.take());
        drop(self.payload_probe.take());
        drop(self.drain.take());
    }
}

pub(super) fn retire_for_lifecycle(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
    viewing
        .round
        .begin_lifecycle_retirement(session, viewing.generation)
}

pub(super) fn begin_lifecycle_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<RoundRetirementTransaction, VaultNativeStatus> {
    let detached = retire_for_lifecycle(viewing, session)?;
    RoundRetirementTransaction::lifecycle(&viewing.round, detached)
}

pub(super) fn preflight_lifecycle_retirement(
    viewing: &viewing_api::ViewingOwner,
    session: &SessionOwner,
) -> Result<(), VaultNativeStatus> {
    viewing
        .round
        .preflight_lifecycle(matches!(session.state, SessionState::Round(_)))
}

#[derive(Clone, Copy)]
enum AcceptedRetirement {
    PreserveEligible,
    RetainAsLost,
    Detach,
}

impl RoundRuntime {
    fn preflight_lifecycle(&self, has_session: bool) -> Result<(), VaultNativeStatus> {
        if self.closing.is_some() || self.accepted.is_some() || has_session {
            RoundRetirement::preflight(self)
        } else if self.worker_faulted() {
            Err(VaultNativeStatus::Internal)
        } else {
            Ok(())
        }
    }

    fn begin_lifecycle_retirement(
        &mut self,
        session: &mut SessionOwner,
        generation: u64,
    ) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
        if self.closing.is_none() {
            return self.begin_retirement(
                session,
                generation,
                ClosingIntent::Terminal,
                AcceptedRetirement::Detach,
            );
        }
        if self.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        let has_session = matches!(session.state, SessionState::Round(_));
        let has_accepted = self.accepted.is_some();
        if !has_session && !has_accepted {
            self.closing
                .as_mut()
                .expect("checked closing marker")
                .intent = ClosingIntent::Terminal;
            return Ok(None);
        }
        RoundRetirement::preflight(self)?;
        let retired_session =
            has_session.then(|| std::mem::replace(&mut session.state, SessionState::Idle));
        let accepted = self.accepted.take();
        self.closing
            .as_mut()
            .expect("checked closing marker")
            .intent = ClosingIntent::Terminal;
        Ok(Some(RoundRetirement::new_preflighted(
            self,
            retired_session,
            accepted,
            None,
        )))
    }

    fn begin_retirement(
        &mut self,
        session: &mut SessionOwner,
        generation: u64,
        intent: ClosingIntent,
        accepted_retirement: AcceptedRetirement,
    ) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
        let has_round = matches!(session.state, SessionState::Round(_)) || self.accepted.is_some();
        if !has_round {
            return Ok(None);
        }
        RoundRetirement::preflight(self)?;
        let (request_retire, terminal_cancel, owner) = match &session.state {
            SessionState::Round(round) => (
                round.request_retire(),
                round.terminal_cancel().ok_or(VaultNativeStatus::Internal)?,
                round.owner_key(),
            ),
            _ => {
                let accepted = self.accepted.as_ref().ok_or(VaultNativeStatus::Internal)?;
                (
                    accepted.request_retire,
                    accepted.terminal_cancel,
                    ClosingRoundOwner::Operation(accepted.accepted.binding.request.operation_id),
                )
            }
        };
        let retired_session = matches!(session.state, SessionState::Round(_))
            .then(|| std::mem::replace(&mut session.state, SessionState::Idle));
        let (accepted, selected_identity) = match accepted_retirement {
            AcceptedRetirement::PreserveEligible => (None, None),
            AcceptedRetirement::RetainAsLost => {
                let selected_identity = self.accepted.as_mut().and_then(|accepted| {
                    accepted.delivery = RoundDeliveryState::DeliveryLost;
                    accepted.selected_identity.take()
                });
                (None, selected_identity)
            }
            AcceptedRetirement::Detach => (self.accepted.take(), None),
        };
        self.closing = Some(ClosingRoundMarker {
            request_retire,
            terminal_cancel,
            generation,
            owner,
            intent,
        });
        Ok(Some(RoundRetirement::new_preflighted(
            self,
            retired_session,
            accepted,
            selected_identity,
        )))
    }

    fn closing_identity(&self) -> Option<ClosingRoundIdentity> {
        self.closing.as_ref().map(ClosingRoundIdentity::from)
    }

    fn finish_lifecycle(&mut self, expected: Option<ClosingRoundIdentity>) -> bool {
        if !self.workers_drained() {
            return false;
        }
        match expected {
            Some(expected) => self.finish_exact(expected).unwrap_or(false),
            None => self.closing.is_none(),
        }
    }

    fn finish_exact(&mut self, expected: ClosingRoundIdentity) -> Result<bool, VaultNativeStatus> {
        if self.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        let Some(current) = self.closing.as_ref() else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let actual = ClosingRoundIdentity::from(current);
        if actual.request_retire != expected.request_retire
            || actual.terminal_cancel != expected.terminal_cancel
            || actual.generation != expected.generation
            || actual.owner != expected.owner
        {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if actual.intent != expected.intent || self.workers_pending() {
            return Ok(false);
        }
        let mut current = self.closing.take().expect("checked exact marker");
        current.request_retire.zeroize();
        current.terminal_cancel.zeroize();
        Ok(true)
    }
}

fn retire_for_request_loss(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
    let preserve_eligible_prior = matches!(
        &session.state,
        SessionState::Round(round) if round.preserves_eligible_prior()
    );
    viewing.round.begin_retirement(
        session,
        viewing.generation,
        ClosingIntent::RequestLoss,
        if preserve_eligible_prior {
            AcceptedRetirement::PreserveEligible
        } else {
            AcceptedRetirement::RetainAsLost
        },
    )
}

#[cfg(test)]
pub(super) fn closing_identity(
    viewing: &viewing_api::ViewingOwner,
) -> Option<ClosingRoundIdentity> {
    viewing.round.closing_identity()
}

pub(super) fn finish_lifecycle_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    expected: Option<ClosingRoundIdentity>,
) -> bool {
    viewing.round.finish_lifecycle(expected)
}

fn finish_exact_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    expected: ClosingRoundIdentity,
) -> Result<bool, VaultNativeStatus> {
    viewing.round.finish_exact(expected)
}

#[cfg(test)]
mod fixture_tests;
#[cfg(test)]
mod nu7_tests;

#[cfg(test)]
pub(crate) mod intake_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use fixture_tests::{
        RetainedRoundCase, current_public_request, final_one_child_round, install_base_selection,
        install_empty_hidden_selection, install_nfkd_hidden_selection, nfkd_hidden_request,
        nonfinal_first_round, retained_round_fixture,
    };
    use vault_core::signing_round_capacity_fixture::{
        SigningRoundCapacityShape, signing_round_capacity_fixture,
    };
    use vault_protocol::{
        PoolId, RequestId, ReviewHash, SigningRequest, UrFragmentEncoder,
        logical_manifest::{
            LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
            LogicalSigningManifest,
        },
        signing_round::SigningRoundRequestChild,
    };
    use vault_test_host::round_tex_fixture::{
        OwnedLinkedFixtureBuild, build_owned_round_tex_fixture_for_seed_and_network,
    };

    fn limits() -> NativeSigningRoundLimits {
        NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
    }

    fn age_neutral_round_metadata_past_timeout() {
        let now = Instant::now();
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::UnifiedScan(value) = &mut owner.state else {
            panic!("neutral owner must be active")
        };
        value.opened_at = now
            .checked_sub(SESSION_TIMEOUT + Duration::from_millis(1))
            .unwrap();
        value.intake_context_deadline = now.checked_sub(Duration::from_millis(1)).unwrap();
    }

    fn with_round_zero_intake_context<T>(
        scan: VaultNativeToken,
        apply: impl FnOnce(&mut RoundIntakeContext) -> T,
    ) -> T {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("round owner must be active")
        };
        let RoundSession::Intake(intake) = round.as_mut() else {
            panic!("round-zero intake must be active")
        };
        let context = match &mut intake.phase {
            RoundIntakePhase::Collecting(value) => &mut value.context,
            RoundIntakePhase::AwaitingCameraStop(value)
            | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => &mut value.context,
            RoundIntakePhase::Receiving(_) => panic!("synchronous test cannot observe receiving"),
        };
        assert_eq!(context.scan, scan.bytes);
        apply(context)
    }

    fn adopt_unified_first(neutral: VaultNativeToken, fragment: &str) -> VaultRoundScanResult {
        // SAFETY: The owned fragment remains readable for this call.
        unsafe { crate::vault_unified_scan_adopt_round(neutral, fragment.as_ptr(), fragment.len()) }
    }

    fn assert_fresh_neutral_admission() {
        let fresh = crate::vault_unified_scan_begin();
        assert_eq!(fresh.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(fresh.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn untimed_ordinary_and_unified_collecting_ignore_round_metadata_deadline() {
        let _guard = crate::lock_process_owner_for_test();
        let fragments = intake_tests::abi_unified_fragments(80);
        assert!(fragments.len() > 1);
        assert_eq!(
            crate::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
            VaultNativeStatus::Ok
        );

        let ordinary = crate::vault_custody_round_scan_begin();
        assert_eq!(ordinary.status, VaultNativeStatus::Ok);
        with_round_zero_intake_context(ordinary.scan, |context| {
            context.opened_at = Instant::now().checked_sub(SESSION_TIMEOUT).unwrap();
            context.deadline = Instant::now();
            assert_eq!(context.lifetime.kind(), qr_lifetime::QR_LIFETIME_UNTIMED);
        });
        let mut ordinary_result = None;
        for fragment in &fragments {
            // SAFETY: Each owned fragment remains readable for this call.
            ordinary_result = Some(unsafe {
                crate::vault_round_scan_frame(ordinary.scan, fragment.as_ptr(), fragment.len())
            });
        }
        assert_eq!(ordinary_result.unwrap().status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_round_cancel_intake(ordinary.scan),
            VaultNativeStatus::Ok
        );

        let neutral = crate::vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        assert_eq!(neutral.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        age_neutral_round_metadata_past_timeout();
        let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
        assert_eq!(adopted.status, VaultNativeStatus::Pending);
        assert_eq!(adopted.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        for fragment in &fragments[1..] {
            // SAFETY: Each owned fragment remains readable for this call.
            let _ = unsafe {
                crate::vault_round_scan_frame(adopted.scan, fragment.as_ptr(), fragment.len())
            };
        }
        assert_eq!(
            crate::vault_round_scan_status(adopted.scan).phase,
            3,
            "unified Untimed intake must match the ordinary baseline"
        );
        assert_eq!(
            crate::vault_round_cancel_intake(adopted.scan),
            VaultNativeStatus::Ok
        );
        assert_fresh_neutral_admission();
    }

    #[test]
    fn untimed_unified_camera_and_hidden_barriers_do_not_add_a_deadline() {
        let _guard = crate::lock_process_owner_for_test();
        let fragments = intake_tests::abi_unified_fragments(80);
        assert_eq!(
            crate::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
            VaultNativeStatus::Ok
        );
        let neutral = crate::vault_unified_scan_begin();
        age_neutral_round_metadata_past_timeout();
        let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
        assert_eq!(adopted.status, VaultNativeStatus::Pending);
        for fragment in &fragments[1..] {
            // SAFETY: Each owned fragment remains readable for this call.
            let _ = unsafe {
                crate::vault_round_scan_frame(adopted.scan, fragment.as_ptr(), fragment.len())
            };
        }
        assert_eq!(crate::vault_round_scan_status(adopted.scan).phase, 3);
        let hidden = crate::vault_round_camera_stopped(adopted.scan);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let reviewed = crate::vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(reviewed.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
            VaultNativeStatus::Ok
        );
        assert_fresh_neutral_admission();
    }

    #[test]
    fn timed_unified_collecting_uses_the_original_lifetime_without_renewal() {
        let _guard = crate::lock_process_owner_for_test();
        let fragments = intake_tests::abi_unified_fragments(80);
        assert!(fragments.len() > 1);
        assert_eq!(
            crate::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
            VaultNativeStatus::Ok
        );
        let neutral = crate::vault_unified_scan_begin();
        let captured = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::UnifiedScan(value) = &owner.state else {
                panic!("neutral owner must be active")
            };
            value.lifetime
        };
        let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
        assert_eq!(adopted.status, VaultNativeStatus::Pending);
        assert!(adopted.remaining_ms <= neutral.remaining_ms);
        with_round_zero_intake_context(adopted.scan, |context| {
            assert_eq!(context.lifetime, captured);
            context.lifetime.set_deadline_for_test(Instant::now());
        });
        // SAFETY: The owned fragment remains readable for this call.
        let expired = unsafe {
            crate::vault_round_scan_frame(adopted.scan, fragments[1].as_ptr(), fragments[1].len())
        };
        assert_eq!(expired.status, VaultNativeStatus::Expired);
        assert_fresh_neutral_admission();
    }

    #[test]
    fn timed_unified_camera_and_hidden_barriers_expire_the_selected_owner() {
        for expire_hidden in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let fragment = intake_tests::abi_unified_single_fragment();
            assert_eq!(
                crate::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
                VaultNativeStatus::Ok
            );
            let neutral = crate::vault_unified_scan_begin();
            let adopted = adopt_unified_first(neutral.lease, &fragment);
            assert_eq!(adopted.status, VaultNativeStatus::Ok);
            assert!(adopted.remaining_ms <= neutral.remaining_ms);
            if expire_hidden {
                let hidden = crate::vault_round_camera_stopped(adopted.scan);
                assert_eq!(hidden.status, VaultNativeStatus::Ok);
                with_round_zero_intake_context(adopted.scan, |context| {
                    context.lifetime.set_deadline_for_test(Instant::now());
                });
                assert_eq!(
                    crate::vault_round_acknowledge_hidden(hidden.hidden).status,
                    VaultNativeStatus::Expired
                );
            } else {
                with_round_zero_intake_context(adopted.scan, |context| {
                    context.lifetime.set_deadline_for_test(Instant::now());
                });
                assert_eq!(
                    crate::vault_round_camera_stopped(adopted.scan).status,
                    VaultNativeStatus::Expired
                );
            }
            assert_fresh_neutral_admission();
        }
    }

    #[test]
    #[ignore = "writes an explicit public schema-2 review artifact"]
    fn export_actual_schema2_round_review_artifact() {
        let output = std::env::var_os("VAULT_ROUND_REVIEW_EXPORT_PATH")
            .map(std::path::PathBuf::from)
            .expect("VAULT_ROUND_REVIEW_EXPORT_PATH");
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let request = match std::env::var_os("VAULT_ROUND_REVIEW_REQUEST_PATH") {
            Some(path) => SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap(),
            None => retained_round_fixture(RetainedRoundCase::Ordinary).request,
        };
        let account = crate::viewing_api::snapshot()
            .unwrap()
            .identity
            .account_export()
            .unwrap();
        let account_bytes = vault_protocol::Message::AccountExport(account)
            .encode()
            .unwrap();
        let request_bytes = request.encode().unwrap();
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review = review(begun.review()).unwrap();
        let parsed: serde_json::Value = serde_json::from_slice(review.review_json()).unwrap();
        assert_eq!(parsed["schema_version"].as_u64(), Some(2));
        assert_eq!(parsed["profile"].as_str(), Some("signing_round_v1"));
        assert_eq!(parsed["purpose"].as_str(), Some("payment"));
        assert_eq!(parsed["round_index"].as_u64(), Some(0));
        assert_eq!(parsed["roundCount"].as_u64(), Some(1));
        assert_eq!(parsed["final_round"].as_bool(), Some(true));
        if let Some(parent) = output.parent() {
            std::fs::create_dir_all(parent).unwrap();
        }
        std::fs::write(&output, review.review_json()).unwrap();
        std::fs::write(output.with_extension("account.cbor"), account_bytes).unwrap();
        std::fs::write(output.with_extension("request.cbor"), request_bytes).unwrap();
        drop(review);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn self_only_sapling_round_projects_strict_native_review_before_approval() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_one_time_testnet_selection();
        let request = SigningRoundRequest::decode(include_bytes!(
            "../../../fixtures/sapling-self-only/ironwood/round-request.cbor"
        ))
        .unwrap();
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        assert_eq!(value["content"]["fee_zat"], 20_000);
        assert_eq!(value["content"]["total_leaving_zat"], 20_000);
        assert_eq!(value["content"]["pools"].as_array().unwrap().len(), 4);
        let member = &value["content"]["members"][0]["review"];
        assert_eq!(member["required_signatures"].as_array().unwrap().len(), 2);
        assert!(
            member["required_signatures"]
                .as_array()
                .unwrap()
                .iter()
                .all(|s| s["pool"] == "sapling")
        );
        assert_eq!(value["projected_response_geometry"]["canonical_bytes"], 494);
        assert_eq!(value["projected_response_geometry"]["fragment_count"], 2);
        assert!(!value.to_string().contains("sapling_proof_keys"));
        if let Some(path) = std::env::var_os("VAULT_SAPLING_NATIVE_REVIEW_EXPORT_PATH") {
            std::fs::write(path, snapshot.review_json()).unwrap();
        }
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn sapling_consolidation_projects_owned_nonzero_outputs() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_one_time_testnet_selection();
        let request = SigningRoundRequest::decode(include_bytes!(
            "../../../fixtures/sapling-self-only/sapling/round-request.cbor"
        ))
        .unwrap();
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        assert_eq!(value["content"]["fee_zat"], 10_000);
        assert_eq!(value["content"]["total_leaving_zat"], 10_000);
        let member = &value["content"]["members"][0]["review"];
        let outputs = member["outputs"].as_array().unwrap();
        let moved: u64 = outputs
            .iter()
            .filter(|output| output["amount_zat"].as_u64().unwrap_or(0) > 0)
            .map(|output| {
                assert_eq!(output["pool"], "sapling");
                assert_ne!(output["role"], "external_payment");
                output["amount_zat"].as_u64().unwrap()
            })
            .sum();
        assert_eq!(moved, 1_990_000);
        if let Some(path) = std::env::var_os("VAULT_SAPLING_CONSOLIDATION_REVIEW_EXPORT_PATH") {
            std::fs::write(path, snapshot.review_json()).unwrap();
        }
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn sapling_payments_project_native_destination_and_debit() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_one_time_testnet_selection();
        for (case, bytes) in [
            (
                "external-ironwood",
                include_bytes!(
                    "../../../fixtures/sapling-payments/external-ironwood/round-request.cbor"
                )
                .as_slice(),
            ),
            (
                "transparent",
                include_bytes!("../../../fixtures/sapling-payments/transparent/round-request.cbor")
                    .as_slice(),
            ),
            (
                "owned-transparent",
                include_bytes!(
                    "../../../fixtures/sapling-payments/owned-transparent/round-request.cbor"
                )
                .as_slice(),
            ),
            (
                "transparent-script-hash",
                include_bytes!(
                    "../../../fixtures/sapling-payments/transparent-script-hash/round-request.cbor"
                )
                .as_slice(),
            ),
        ] {
            let request = SigningRoundRequest::decode(bytes).unwrap();
            let begun = prepare_round_zero(
                request,
                SpendPolicy::provisional_exact(
                    crate::selected_network(),
                    vault_core::SupportedConsensusBranch::Nu7,
                ),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
            let member = &value["content"]["members"][0]["review"];
            let output = member["outputs"]
                .as_array()
                .unwrap()
                .iter()
                .find(|output| {
                    matches!(
                        output["role"].as_str(),
                        Some("external_payment" | "owned_external_payment")
                    ) && output["amount_zat"].as_u64().unwrap() > 0
                })
                .unwrap();
            let owned = case == "owned-transparent";
            assert_eq!(
                output["role"],
                if owned {
                    "owned_external_payment"
                } else {
                    "external_payment"
                }
            );
            assert_eq!(
                output["pool"],
                if case == "external-ironwood" {
                    "ironwood"
                } else {
                    "transparent"
                }
            );
            let gross = output["amount_zat"].as_u64().unwrap();
            let fee = member["fee_zat"].as_u64().unwrap();
            assert_eq!(member["external_payment_zat"], gross);
            assert_eq!(
                member["external_debit_zat"],
                if owned { fee } else { gross + fee }
            );
            assert_eq!(
                value["content"]["total_leaving_zat"],
                member["external_debit_zat"]
            );
            if let Some(directory) = std::env::var_os("VAULT_SAPLING_PAYMENT_REVIEW_EXPORT_DIR") {
                std::fs::write(
                    std::path::Path::new(&directory).join(format!("{case}.json")),
                    snapshot.review_json(),
                )
                .unwrap();
            }
            drop(snapshot);
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn pre_review_projection_accepts_current_shapes_and_enforces_the_32_frame_cap() {
        for (shape, expected_count) in [
            (SigningRoundCapacityShape::LowIndices, 18),
            (SigningRoundCapacityShape::HighIndices, 18),
            (SigningRoundCapacityShape::WiderIndices, 19),
        ] {
            let fixture = signing_round_capacity_fixture(shape);
            let count = UrFragmentEncoder::for_signing_round_response(&fixture.response, 400)
                .unwrap()
                .fragment_count();
            assert_eq!(count, expected_count);
            assert_eq!(validate_projected_response_fragment_count(count), Ok(()));
        }
        assert_eq!(validate_projected_response_fragment_count(32), Ok(()));
        assert_eq!(
            validate_projected_response_fragment_count(33),
            Err(VaultNativeStatus::ResponseLimit)
        );
    }

    #[test]
    fn direct_body_one_byte_boundary_is_enforced_before_approval() {
        assert_eq!(validate_projected_response_geometry(12_800, 32), Ok(()));
        assert_eq!(
            validate_projected_response_geometry(12_801, 33),
            Err(VaultNativeStatus::ResponseLimit)
        );
        assert_eq!(
            validate_projected_response_geometry(12_801, 32),
            Err(VaultNativeStatus::ResponseLimit)
        );
        assert_eq!(
            validate_projected_response_geometry(0, 0),
            Err(VaultNativeStatus::ResponseLimit)
        );
    }

    #[test]
    fn direct_pre_review_response_limit_retires_before_a_fresh_prepare() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
        // Raw geometry override exercises the refusal path; this is not an
        // encoded current-schema fixture or an authorization-valid response.
        let over_limit_geometry = (12_801, 33);

        PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some(over_limit_geometry)));
        assert!(matches!(
            prepare_round_zero(
                request.clone(),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            ),
            Err(VaultNativeStatus::ResponseLimit)
        ));
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.closing.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
        drop(viewing);

        let fresh = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        terminal_cancel(fresh.terminal_cancel()).unwrap();
    }

    #[test]
    fn accepted_current_capacity_responses_cross_finish_and_indexed_owner_fences() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();

        for (shape, expected_bytes, expected_count) in [
            (SigningRoundCapacityShape::LowIndices, 6_882, 18),
            (SigningRoundCapacityShape::HighIndices, 6_978, 18),
            (SigningRoundCapacityShape::WiderIndices, 7_266, 19),
        ] {
            let capacity = signing_round_capacity_fixture(shape);
            assert_eq!(capacity.response.encode().unwrap().len(), expected_bytes);
            let actual_count =
                UrFragmentEncoder::for_signing_round_response(&capacity.response, 400)
                    .unwrap()
                    .fragment_count();
            assert_eq!(actual_count, expected_count);
            assert!(actual_count <= display::MAX_SIGNING_ROUND_RESPONSE_FRAMES);
            PROJECTED_RESPONSE_GEOMETRY_OVERRIDE
                .with(|value| value.replace(Some((expected_bytes, expected_count))));

            let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
            let begun = prepare_round_zero(
                request,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let review = review(begun.review()).unwrap();
            let review_json: serde_json::Value =
                serde_json::from_slice(review.review_json()).unwrap();
            assert_eq!(
                review_json["projected_response_geometry"]["canonical_bytes"].as_u64(),
                Some(expected_bytes as u64)
            );
            assert_eq!(
                review_json["projected_response_geometry"]["fragment_count"].as_u64(),
                Some(expected_count as u64)
            );
            let binding = review.review_binding();
            drop(review);
            let lease = approve(begun.review(), binding).unwrap().lease;
            COMPLETED_RESPONSE_OVERRIDE.with(|value| {
                assert!(value.replace(Some(capacity.response)).is_none());
            });
            let response = finish(lease, selection.payload.as_slice())
                .unwrap()
                .response;

            let metadata_snapshot = redisplay(response).unwrap();
            let metadata: serde_json::Value =
                serde_json::from_slice(metadata_snapshot.metadata()).unwrap();
            drop(metadata_snapshot);
            assert_eq!(
                metadata["canonicalBytes"].as_u64(),
                Some(expected_bytes as u64)
            );
            assert_eq!(metadata["frameCount"].as_u64(), Some(expected_count as u64));
            assert!(metadata.get("frames").is_none());
            drop(metadata);

            for index in [0, expected_count - 1] {
                let first = response_frame(response, index).unwrap();
                assert_eq!(first.index(), index);
                assert_eq!(first.frame_count(), expected_count);
                assert!(first.side() <= 117);
                assert_eq!(first.modules().len(), first.side() * first.side());
                assert!(
                    first
                        .modules()
                        .iter()
                        .all(|byte| matches!(byte, b'0' | b'1'))
                );
                let modules = first.modules().to_vec();
                drop(first);
                let repeated = response_frame(response, index).unwrap();
                assert_eq!(repeated.modules(), modules);
                drop(repeated);
            }
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
    }

    struct IndependentRoundPair {
        round_zero: SigningRoundRequest,
        operation_id: vault_protocol::logical_manifest::LogicalOperationId,
        network: NetworkId,
        account: AccountCommitment,
        manifest_digest: LogicalManifestDigest,
        second: SigningRequest,
    }

    struct IndependentRoundSequence {
        round_zero: SigningRoundRequest,
        operation_id: LogicalOperationId,
        network: NetworkId,
        account: AccountCommitment,
        manifest_digest: LogicalManifestDigest,
        later: [SigningRequest; 2],
    }

    struct OwnedDependentRounds {
        round_zero: SigningRoundRequest,
        operation_id: LogicalOperationId,
        network: NetworkId,
        account: AccountCommitment,
        manifest_digest: LogicalManifestDigest,
        funding: SigningRequest,
        child: SigningRequest,
        fixture: OwnedLinkedFixtureBuild,
    }

    impl OwnedDependentRounds {
        fn later(&self, prefix: AcceptedPrefixDigest) -> SigningRoundRequest {
            self.later_with(prefix, self.child.clone())
        }

        fn later_with(
            &self,
            prefix: AcceptedPrefixDigest,
            child: SigningRequest,
        ) -> SigningRoundRequest {
            SigningRoundRequest::later(
                self.operation_id,
                self.network,
                self.account,
                self.manifest_digest,
                1,
                prefix,
                vec![SigningRoundRequestChild::new(1, child)],
            )
            .unwrap()
        }
    }

    fn nfkd_seed() -> Vec<u8> {
        hex::decode(concat!(
            "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
            "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
        ))
        .unwrap()
    }

    fn owned_dependent_rounds(
        fixture: OwnedLinkedFixtureBuild,
        account: AccountCommitment,
        committed_child: &[u8],
        operation_tag: u8,
    ) -> OwnedDependentRounds {
        let funding = SigningRequest::new(
            RequestId::new([operation_tag; 32]),
            crate::selected_network(),
            account,
            fixture.funding_pczt.clone(),
        )
        .unwrap();
        let child = SigningRequest::new(
            RequestId::new([operation_tag.wrapping_add(1); 32]),
            crate::selected_network(),
            account,
            committed_child.to_vec(),
        )
        .unwrap();
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([operation_tag; 32]),
            crate::selected_network(),
            account,
            vec![
                LogicalManifestChild::new(0, funding.request_id, funding.request_digest),
                LogicalManifestChild::new(1, child.request_id, child.request_digest),
            ],
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
            ],
            vec![LogicalManifestEdge::new(
                0,
                PoolId::Transparent,
                fixture.ephemeral_output_index,
                1,
                PoolId::Transparent,
                fixture.payment_input_index,
            )],
        )
        .unwrap();
        let operation_id = manifest.operation_id();
        let network = manifest.network();
        let account = manifest.account_commitment();
        let manifest_digest = manifest.digest();
        let round_zero = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, funding.clone())],
        )
        .unwrap();
        OwnedDependentRounds {
            round_zero,
            operation_id,
            network,
            account,
            manifest_digest,
            funding,
            child,
            fixture,
        }
    }

    impl IndependentRoundSequence {
        fn later(&self, round_index: u32, prefix: AcceptedPrefixDigest) -> SigningRoundRequest {
            let index = usize::try_from(round_index - 1).unwrap();
            SigningRoundRequest::later(
                self.operation_id,
                self.network,
                self.account,
                self.manifest_digest,
                round_index,
                prefix,
                vec![SigningRoundRequestChild::new(
                    round_index,
                    self.later[index].clone(),
                )],
            )
            .unwrap()
        }
    }

    impl IndependentRoundPair {
        fn later(&self, expected_prefix: AcceptedPrefixDigest) -> SigningRoundRequest {
            self.later_at(1, expected_prefix)
        }

        fn later_at(
            &self,
            round_index: u32,
            expected_prefix: AcceptedPrefixDigest,
        ) -> SigningRoundRequest {
            SigningRoundRequest::later(
                self.operation_id,
                self.network,
                self.account,
                self.manifest_digest,
                round_index,
                expected_prefix,
                vec![SigningRoundRequestChild::new(1, self.second.clone())],
            )
            .unwrap()
        }
    }

    fn independent_two_round_requests() -> IndependentRoundPair {
        let account = retained_round_fixture(RetainedRoundCase::Ordinary)
            .account
            .account_commitment;
        let requests = [0_usize, 1].map(|ordinal| {
            let fixture =
                vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                    &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                    ordinal,
                    true,
                    crate::selected_network(),
                )
                .unwrap();
            SigningRequest::new(
                RequestId::new([0xe0 + u8::try_from(ordinal).unwrap(); 32]),
                crate::selected_network(),
                account,
                fixture.signer_pczt,
            )
            .unwrap()
        });
        let [first, second] = requests;
        independent_round_pair(first, second)
    }

    fn independent_three_round_requests() -> IndependentRoundSequence {
        let account = retained_round_fixture(RetainedRoundCase::Ordinary)
            .account
            .account_commitment;
        let requests = [0_usize, 1, 2].map(|ordinal| {
            let fixture =
                vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                    &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                    ordinal,
                    true,
                    crate::selected_network(),
                )
                .unwrap();
            SigningRequest::new(
                RequestId::new([0xd0 + u8::try_from(ordinal).unwrap(); 32]),
                crate::selected_network(),
                account,
                fixture.signer_pczt,
            )
            .unwrap()
        });
        let [first, second, third] = requests;
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new(*first.request_id.as_bytes()),
            first.network,
            first.account_commitment,
            vec![
                vault_protocol::logical_manifest::LogicalManifestChild::new(
                    0,
                    first.request_id,
                    first.request_digest,
                ),
                vault_protocol::logical_manifest::LogicalManifestChild::new(
                    1,
                    second.request_id,
                    second.request_digest,
                ),
                vault_protocol::logical_manifest::LogicalManifestChild::new(
                    2,
                    third.request_id,
                    third.request_digest,
                ),
            ],
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
                LogicalManifestRound::new(2, 2, 3),
            ],
            vec![],
        )
        .unwrap();
        let operation_id = manifest.operation_id();
        let network = manifest.network();
        let account = manifest.account_commitment();
        let manifest_digest = manifest.digest();
        let round_zero = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, first)],
        )
        .unwrap();
        IndependentRoundSequence {
            round_zero,
            operation_id,
            network,
            account,
            manifest_digest,
            later: [second, third],
        }
    }

    fn independent_round_pair(
        first: SigningRequest,
        second: SigningRequest,
    ) -> IndependentRoundPair {
        assert_eq!(first.network, second.network);
        assert_eq!(first.account_commitment, second.account_commitment);
        let manifest = LogicalSigningManifest::new(
            vault_protocol::logical_manifest::LogicalOperationId::new(*first.request_id.as_bytes()),
            first.network,
            first.account_commitment,
            vec![
                vault_protocol::logical_manifest::LogicalManifestChild::new(
                    0,
                    first.request_id,
                    first.request_digest,
                ),
                vault_protocol::logical_manifest::LogicalManifestChild::new(
                    1,
                    second.request_id,
                    second.request_digest,
                ),
            ],
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
            ],
            vec![],
        )
        .unwrap();
        let operation_id = manifest.operation_id();
        let network = manifest.network();
        let account = manifest.account_commitment();
        let digest = manifest.digest();
        let round_zero = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, first)],
        )
        .unwrap();
        IndependentRoundPair {
            round_zero,
            operation_id,
            network,
            account,
            manifest_digest: digest,
            second,
        }
    }

    fn nfkd_hidden_two_round_requests(
        selection: &fixture_tests::InstalledSelection,
    ) -> IndependentRoundPair {
        let first = nfkd_hidden_request(selection);
        let seed = nfkd_seed();
        let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &seed,
            1,
            true,
            crate::selected_network(),
        )
        .unwrap();
        let second = SigningRequest::new(
            RequestId::new([0xc9; 32]),
            crate::selected_network(),
            selection.account_commitment,
            fixture.signer_pczt,
        )
        .unwrap();
        independent_round_pair(first, second)
    }

    fn linked_transparent_parent_split() -> SigningRoundRequest {
        let fixture = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent);
        let original = fixture.request;
        let manifest = original.manifest().unwrap();
        let manifest = LogicalSigningManifest::new(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.children().to_vec(),
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
            ],
            manifest.edges().to_vec(),
        )
        .unwrap();
        SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(
                0,
                original.children()[0].request().clone(),
            )],
        )
        .unwrap()
    }

    fn arm_signing_pause() {
        let (state, _) = SIGNING_PAUSE
            .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
        *state.lock().unwrap() = SigningPauseState {
            armed: true,
            reached: false,
            released: false,
        };
    }

    fn protocol_signature_locations(
        locations: &[vault_core::spend::SignatureLocation],
    ) -> Vec<(PoolId, u32)> {
        locations
            .iter()
            .map(|location| {
                let pool = match location.pool {
                    vault_core::spend::ReviewPool::Transparent => PoolId::Transparent,
                    vault_core::spend::ReviewPool::Sapling => PoolId::Sapling,
                    vault_core::spend::ReviewPool::Orchard => PoolId::Orchard,
                    vault_core::spend::ReviewPool::Ironwood => PoolId::Ironwood,
                };
                (pool, location.action_index)
            })
            .collect()
    }

    fn reviewing_owner_binding(handle: RoundReviewHandle) -> RoundOwnerBinding {
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round owner")
        };
        let RoundSession::Active(active) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Reviewing(reviewing) = &active.phase else {
            panic!("reviewing phase")
        };
        assert_eq!(reviewing.handle, handle.0);
        reviewing.binding
    }

    fn assert_response_locations(
        round_request: &SigningRoundRequest,
        approved: RoundOwnerBinding,
        global_ordinal: u32,
        child_request: &SigningRequest,
        expected: &[vault_core::spend::SignatureLocation],
    ) {
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round owner")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("responded phase")
        };
        let [child] = responded.value.response.response.response().children() else {
            panic!("one response child")
        };
        assert_eq!(responded.value.binding, approved);
        responded
            .value
            .response
            .response
            .response()
            .verify_binding(
                round_request,
                ReviewHash::new(*approved.review.as_bytes()),
                approved.prefix,
            )
            .unwrap();
        let [original] = round_request.children() else {
            panic!("one original child")
        };
        assert_eq!(original.global_ordinal(), global_ordinal);
        assert_eq!(original.request(), child_request);
        let actual = child
            .signatures()
            .iter()
            .map(|signature| (signature.pool, signature.action_index))
            .collect::<Vec<_>>();
        assert_eq!(actual, protocol_signature_locations(expected));
        assert!(
            child
                .signatures()
                .iter()
                .all(|signature| signature.signature != [0; 64])
        );
    }

    fn run_owned_dependent_positive(
        selection: &fixture_tests::InstalledSelection,
        seed: &[u8],
        operation_tag: u8,
    ) {
        let generated =
            build_owned_round_tex_fixture_for_seed_and_network(seed, crate::selected_network())
                .unwrap();
        let committed_child = generated.payment_pczt.clone();
        let requests = owned_dependent_rounds(
            generated,
            selection.account_commitment,
            &committed_child,
            operation_tag,
        );
        let first_request = requests.round_zero.clone();
        let first = prepare_round_zero(
            first_request.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let first_review = review(first.review()).unwrap();
        assert!(first_review.verified_intermediates().is_empty());
        let first_binding = first_review.review_binding();
        let first_approved = reviewing_owner_binding(first.review());
        drop(first_review);
        let first_response = finish(
            approve(first.review(), first_binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert_response_locations(
            &first_request,
            first_approved,
            0,
            &requests.funding,
            &requests.fixture.funding_signature_locations,
        );
        let expected_prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            AcceptedPrefixDigest::new(
                viewing
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .accepted
                    .prefix
                    .digest(),
            )
        };
        let second_request = requests.later(expected_prefix);
        let second = prepare_next_request_through_intake(&second_request);
        assert_eq!(second.terminal_cancel(), first.terminal_cancel());
        assert!(redisplay(first_response).is_err());
        let second_review = review(second.review()).unwrap();
        let [intermediate] = second_review.verified_intermediates() else {
            panic!("one owned dependency")
        };
        assert_eq!(intermediate.parent_ordinal(), 0);
        assert_eq!(intermediate.pool(), PoolId::Transparent);
        assert_eq!(
            intermediate.action_index(),
            requests.fixture.ephemeral_output_index
        );
        assert_eq!(
            intermediate.value_zat(),
            requests.fixture.ephemeral_value_zat
        );
        if let Some(path) = std::env::var_os("VAULT_OWNED_TRANSPARENT_ROUND_REVIEW_EXPORT_PATH") {
            let path = std::path::PathBuf::from(path);
            std::fs::write(&path, second_review.review_json()).unwrap();
            std::fs::write(
                path.with_extension("request.cbor"),
                second_request.encode().unwrap(),
            )
            .unwrap();
            let account = viewing_api::snapshot()
                .unwrap()
                .identity
                .account_export()
                .unwrap();
            std::fs::write(
                path.with_extension("account.cbor"),
                vault_protocol::Message::AccountExport(account)
                    .encode()
                    .unwrap(),
            )
            .unwrap();
        }
        let second_binding = second_review.review_binding();
        let second_approved = reviewing_owner_binding(second.review());
        drop(second_review);
        let second_lease = approve(second.review(), second_binding).unwrap().lease;
        let second_response = finish(second_lease, selection.payload.as_slice())
            .unwrap()
            .response;
        assert_response_locations(
            &second_request,
            second_approved,
            1,
            &requests.child,
            &requests.fixture.payment_signature_locations,
        );
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let successor = viewing.round.accepted.as_ref().unwrap();
            assert_eq!(successor.accepted.binding.request.round_index, 1);
            assert_eq!(successor.generation, selection.generation);
            assert_eq!(successor.terminal_cancel, first.terminal_cancel().0);
        }
        assert!(redisplay(second_response).is_ok());
        terminal_cancel(second.terminal_cancel()).unwrap();
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert!(viewing.round.closing.is_none());
    }

    fn wait_for_signing_pause() {
        let (state, wake) = SIGNING_PAUSE.get().unwrap();
        let mut state = state.lock().unwrap();
        while !state.reached {
            state = wake.wait(state).unwrap();
        }
    }

    fn release_signing_pause() {
        let (state, wake) = SIGNING_PAUSE.get().unwrap();
        state.lock().unwrap().released = true;
        wake.notify_all();
    }

    fn prepare_next_request_through_intake(request: &SigningRoundRequest) -> RoundBegin {
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        intake_tests::complete_intake(scan.scan, request)
    }

    struct ExactPredecessorSnapshot {
        accepted: Arc<AcceptedLogicalPrefix>,
        response: Arc<RoundResponsePayload>,
        selected_identity: Arc<VaultProcessViewingIdentity>,
        request_retire: [u8; HANDLE_BYTES],
        terminal_cancel: [u8; HANDLE_BYTES],
        acknowledgement: [u8; HANDLE_BYTES],
        deadline: Instant,
        generation: u64,
        origin: viewing_api::SelectedOrigin,
        delivery: RoundDeliveryState,
        binding: RoundOwnerBinding,
    }

    fn exact_predecessor_snapshot() -> ExactPredecessorSnapshot {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        let selected_identity = accepted.selected_identity.as_ref().unwrap();
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round predecessor")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("responded predecessor")
        };
        assert!(Arc::ptr_eq(&accepted.accepted, &responded.published));
        ExactPredecessorSnapshot {
            accepted: Arc::clone(&accepted.accepted),
            response: Arc::clone(&responded.value.response),
            selected_identity: Arc::clone(selected_identity),
            request_retire: responded.value.request_retire,
            terminal_cancel: responded.value.terminal_cancel,
            acknowledgement: responded.value.acknowledgement,
            deadline: responded.value.deadline,
            generation: accepted.generation,
            origin: accepted.origin,
            delivery: accepted.delivery,
            binding: responded.value.binding,
        }
    }

    fn assert_exact_accepted_owner(snapshot: &ExactPredecessorSnapshot) {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert!(Arc::ptr_eq(&accepted.accepted, &snapshot.accepted));
        assert!(
            accepted
                .selected_identity
                .as_ref()
                .is_some_and(|identity| Arc::ptr_eq(identity, &snapshot.selected_identity))
        );
        assert_eq!(accepted.request_retire, snapshot.request_retire);
        assert_eq!(accepted.terminal_cancel, snapshot.terminal_cancel);
        assert_eq!(accepted.generation, snapshot.generation);
        assert_eq!(accepted.origin, snapshot.origin);
        assert_eq!(accepted.delivery, snapshot.delivery);
        assert!(viewing.round.closing.is_none());
    }

    fn assert_exact_predecessor(snapshot: &ExactPredecessorSnapshot) {
        assert_exact_accepted_owner(snapshot);
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round predecessor")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("responded predecessor")
        };
        assert!(Arc::ptr_eq(&responded.published, &snapshot.accepted));
        assert!(Arc::ptr_eq(&responded.value.response, &snapshot.response));
        assert_eq!(responded.value.request_retire, snapshot.request_retire);
        assert_eq!(responded.value.terminal_cancel, snapshot.terminal_cancel);
        assert_eq!(responded.value.acknowledgement, snapshot.acknowledgement);
        assert_eq!(responded.value.deadline, snapshot.deadline);
        assert_eq!(responded.value.generation, snapshot.generation);
        assert_eq!(responded.value.binding, snapshot.binding);
    }

    fn try_next_request_through_intake(
        request: &SigningRoundRequest,
    ) -> Result<RoundHiddenOutcome, VaultNativeStatus> {
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        intake_tests::feed(scan.scan, request);
        let hidden = camera_stopped(scan.scan).unwrap().hidden;
        acknowledge_hidden(hidden)
    }

    fn publish_round_zero_predecessor(
        selection: &fixture_tests::InstalledSelection,
        request: SigningRoundRequest,
    ) -> (RoundBegin, RoundResponseHandle) {
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        (begun, response)
    }

    fn arm_redisplay_pause() {
        let (state, _) = REDISPLAY_PAUSE
            .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
        *state.lock().unwrap() = SigningPauseState {
            armed: true,
            reached: false,
            released: false,
        };
    }

    fn wait_for_redisplay_pause() {
        let (state, wake) = REDISPLAY_PAUSE.get().unwrap();
        let mut state = state.lock().unwrap();
        while !state.reached {
            state = wake.wait(state).unwrap();
        }
    }

    fn release_redisplay_pause() {
        let (state, wake) = REDISPLAY_PAUSE.get().unwrap();
        state.lock().unwrap().released = true;
        wake.notify_all();
    }

    fn arm_cleanup_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
        let (state, _) =
            pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
        *state.lock().unwrap() = SigningPauseState {
            armed: true,
            reached: false,
            released: false,
        };
    }

    fn wait_for_cleanup_pause(
        pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
    ) {
        let (state, wake) = pause.get().unwrap();
        let mut state = state.lock().unwrap();
        while !state.reached {
            state = wake.wait(state).unwrap();
        }
    }

    fn release_cleanup_pause(
        pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
    ) {
        let (state, wake) = pause.get().unwrap();
        state.lock().unwrap().released = true;
        wake.notify_all();
    }

    fn reset_worker_drain_probe() {
        WORKER_PAYLOAD_PROBES.with(|count| assert_eq!(count.replace(0), 0));
        WORKER_DRAIN_VIOLATIONS.with(|count| count.set(0));
    }

    fn assert_worker_payloads_drained_before_claim() {
        WORKER_PAYLOAD_PROBES.with(|count| assert_eq!(count.get(), 0));
        WORKER_DRAIN_VIOLATIONS.with(|count| assert_eq!(count.get(), 0));
    }

    fn publish_base_response(
        final_round: bool,
    ) -> (
        RoundBegin,
        RoundResponseHandle,
        std::sync::Weak<RoundResponsePayload>,
    ) {
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let request = if final_round {
            fixture.request
        } else {
            let child = fixture.request.children()[0].request().clone();
            let future = SigningRequest::new(
                RequestId::new([0xd0; 32]),
                child.network,
                child.account_commitment,
                child.pczt().to_vec(),
            )
            .unwrap();
            nonfinal_first_round(child, &future)
        };
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let weak = {
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round owner")
            };
            let RoundSession::Responded(value) = round.as_ref() else {
                panic!("responded phase")
            };
            Arc::downgrade(&value.value.response)
        };
        (begun, response, weak)
    }

    #[test]
    fn next_request_final_response_is_retained_until_terminal_cancel() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review = review(begun.review()).unwrap();
        assert_eq!(review.fee_zat(), fixture.fee_zat);
        assert_eq!(review.total_leaving_zat(), fixture.total_leaving_zat);
        assert!(!review.review_payload().is_empty());
        let binding = review.review_binding();
        drop(review);
        let lease = approve(begun.review(), binding).unwrap().lease;
        let response = finish(lease, &selection.payload).unwrap().response;
        assert!(!redisplay(response).unwrap().metadata().is_empty());
        assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        drop(viewing);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
    }

    #[test]
    fn response_frames_are_indexed_deterministic_and_not_retained_as_a_list() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, _) = publish_base_response(true);
        let metadata = redisplay(response).unwrap();
        let value: serde_json::Value = serde_json::from_slice(metadata.metadata()).unwrap();
        assert!(value.get("frames").is_none());
        let count = value["frameCount"].as_u64().unwrap() as usize;
        let max_side = value["maxSide"].as_u64().unwrap() as usize;
        assert!((1..=12).contains(&count));
        drop(metadata);

        let first = response_frame(response, 0).unwrap();
        assert_eq!(first.index(), 0);
        assert_eq!(first.frame_count(), count);
        assert!(first.side() <= max_side);
        assert_eq!(first.modules().len(), first.side() * first.side());
        assert!(
            first
                .modules()
                .iter()
                .all(|value| *value == b'0' || *value == b'1')
        );
        let first_modules = first.modules().to_vec();
        drop(first);
        assert_eq!(
            response_frame(response, 0).unwrap().modules(),
            first_modules
        );

        let last = response_frame(response, count - 1).unwrap();
        assert_eq!(last.index(), count - 1);
        assert_eq!(last.frame_count(), count);
        assert!(last.side() <= max_side);
        drop(last);
        let bytes = value["canonicalBytes"].as_u64().unwrap() as usize;
        let mut index = count;
        while let Some((_, cycle_count, position)) =
            display::signing_round_response_slot(bytes, index)
        {
            let coarse = response_frame(response, index).unwrap();
            assert_eq!(coarse.index(), index);
            assert_eq!(coarse.frame_count(), cycle_count);
            assert_eq!(position, 0);
            index += cycle_count;
        }
        assert!(index > count);
        assert!(matches!(
            response_frame(response, index),
            Err(VaultNativeStatus::InvalidInput)
        ));
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn authorization_rollback_restores_round_review_with_a_fresh_lease() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let first = approve(begun.review(), binding).unwrap().lease;
        let first_bytes = *first.0;

        let (kind, remaining_ms) = rollback_authorization(first).unwrap();
        assert_eq!(kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(remaining_ms, 0);
        let second = approve(begun.review(), binding).unwrap().lease;
        assert_ne!(*second.0, first_bytes);
        assert_eq!(
            rollback_authorization(RoundLease::from_bytes(first_bytes)),
            Err(VaultNativeStatus::InvalidLease)
        );
        rollback_authorization(second).unwrap();
        assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
    }

    #[test]
    fn delivery_loss_counts_detached_response_until_public_terminal_retry() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, weak) = publish_base_response(false);
        arm_cleanup_pause(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
        let lost = std::thread::spawn(move || mark_delivery_lost(response));
        wait_for_cleanup_pause(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
        assert!(weak.upgrade().is_some());
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::Pending)
        );
        release_cleanup_pause(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
        assert_eq!(
            lost.join().unwrap().unwrap(),
            RoundDeliveryState::DeliveryLost
        );
        assert!(weak.upgrade().is_none());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn delivery_loss_fault_precedes_pending_or_detached_owner_mutation() {
        let _guard = crate::lock_process_owner_for_test();
        for worker_pending in [true, false] {
            let (begun, response, weak) = publish_base_response(false);
            let snapshot = worker_pending.then(|| redisplay(response).unwrap());
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                viewing.round.set_worker_fault_for_test(true);
            }
            let mut wrong = response;
            wrong.acknowledgement[0] ^= 1;
            assert_eq!(
                mark_delivery_lost(wrong),
                Err(VaultNativeStatus::InvalidHandle)
            );
            assert_eq!(
                mark_delivery_lost(response),
                Err(VaultNativeStatus::Internal)
            );
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                assert_eq!(
                    viewing.round.accepted.as_ref().unwrap().delivery,
                    RoundDeliveryState::AwaitingExplicitAcknowledgement
                );
                viewing.round.set_worker_fault_for_test(false);
            }
            if worker_pending {
                assert_eq!(
                    mark_delivery_lost(response),
                    Err(VaultNativeStatus::Pending)
                );
                assert_eq!(
                    viewing_api::owner()
                        .lock()
                        .unwrap()
                        .round
                        .accepted
                        .as_ref()
                        .unwrap()
                        .delivery,
                    RoundDeliveryState::DeliveryLost
                );
                drop(snapshot);
            }
            assert_eq!(
                mark_delivery_lost(response).unwrap(),
                RoundDeliveryState::DeliveryLost
            );
            assert!(weak.upgrade().is_none());
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn delivery_loss_is_not_repairable_by_late_acknowledgement() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::SelfPayment);
        let child = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xca; 32]),
            child.network,
            child.account_commitment,
            child.pczt().to_vec(),
        )
        .unwrap();
        let begun = prepare_round_zero(
            nonfinal_first_round(child, &future),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            &selection.payload,
        )
        .unwrap()
        .response;
        assert_eq!(
            mark_delivery_lost(response).unwrap(),
            RoundDeliveryState::DeliveryLost
        );
        assert!(redisplay(response).is_err());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn redisplay_snapshot_must_drain_before_delivery_loss_completes() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review = review(begun.review()).unwrap();
        let binding = review.review_binding();
        drop(review);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let snapshot = redisplay(response).unwrap();
        assert!(!snapshot.metadata().is_empty());
        assert_eq!(
            mark_delivery_lost(response),
            Err(VaultNativeStatus::Pending)
        );
        drop(snapshot);
        assert_eq!(
            mark_delivery_lost(response).unwrap(),
            RoundDeliveryState::DeliveryLost
        );
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn revoked_redisplay_drops_its_response_reference_before_worker_drain() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review = review(begun.review()).unwrap();
        let binding = review.review_binding();
        drop(review);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        arm_redisplay_pause();
        let worker = std::thread::spawn(move || {
            reset_worker_drain_probe();
            let result = redisplay(response);
            assert_worker_payloads_drained_before_claim();
            result
        });
        wait_for_redisplay_pause();
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        release_redisplay_pause();
        assert!(matches!(
            worker.join().unwrap(),
            Err(VaultNativeStatus::ViewingStale)
        ));
        conceal_request(begun.request_retire()).unwrap();
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn revoked_indexed_frame_erases_before_worker_drain_and_cannot_publish() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, _) = publish_base_response(true);
        arm_redisplay_pause();
        let worker = std::thread::spawn(move || {
            reset_worker_drain_probe();
            let result = response_frame(response, 0);
            assert_worker_payloads_drained_before_claim();
            result
        });
        wait_for_redisplay_pause();
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        release_redisplay_pause();
        assert!(matches!(
            worker.join().unwrap(),
            Err(VaultNativeStatus::ViewingStale)
        ));
        conceal_request(begun.request_retire()).unwrap();
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn terminal_cancel_escalates_request_retirement_after_response_snapshot_drains() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let child = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xcf; 32]),
            child.network,
            child.account_commitment,
            child.pczt().to_vec(),
        )
        .unwrap();
        let begun = prepare_round_zero(
            nonfinal_first_round(child, &future),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review_snapshot = review(begun.review()).unwrap();
        let binding = review_snapshot.review_binding();
        drop(review_snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let display_snapshot = redisplay(response).unwrap();
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        let address = crate::vault_address_scan_begin();
        assert_eq!(address.status, VaultNativeStatus::Ok);
        let mut wrong = begun.terminal_cancel();
        wrong.0[0] ^= 1;
        assert_eq!(
            terminal_cancel(wrong),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_some()
        );
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::Pending)
        );
        drop(display_snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.accepted.is_none());
            assert!(viewing.round.closing.is_none());
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Address(_)
        ));
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            crate::vault_native_cancel_handle(address.lease),
            VaultNativeStatus::Ok
        );
        let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
        let retry = prepare_round_zero(
            retry.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        terminal_cancel(retry.terminal_cancel()).unwrap();
    }

    #[test]
    fn pending_hidden_selection_cannot_cross_round_admission() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let pending = crate::vault_passphrase_context_begin();
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    pending.context,
                    std::ptr::null(),
                    0,
                    std::ptr::null(),
                    0,
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    pending.context,
                    selection.payload.as_ptr(),
                    selection.payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        assert!(matches!(
            prepare_round_zero(
                fixture.request,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            ),
            Err(VaultNativeStatus::Pending)
        ));
        assert_eq!(
            crate::vault_passphrase_context_cancel(pending.context),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn narrowed_sapling_refusals_preserve_their_native_causes() {
        assert_eq!(
            map_prepare(
                vault_core::native_operation::SigningRoundPrepareError::ExternalSaplingRecipient
            ),
            VaultNativeStatus::ExternalSaplingRecipient
        );
        assert_eq!(
            map_prepare(vault_core::native_operation::SigningRoundPrepareError::SaplingNewFunds),
            VaultNativeStatus::SaplingNewFunds
        );
    }

    #[test]
    fn orchard_inflow_preserves_its_native_refusal_before_approval() {
        assert_eq!(
            map_prepare(vault_core::native_operation::SigningRoundPrepareError::OrchardInflow),
            VaultNativeStatus::OrchardInflow
        );
        assert_ne!(
            VaultNativeStatus::OrchardInflow,
            VaultNativeStatus::InvalidInput
        );
    }

    #[test]
    fn round_zero_refusal_checks_identity_before_closed_continuation() {
        assert_eq!(VaultNativeStatus::RoundContinuationUnavailable as u32, 26);
        assert_eq!(
            map_prepare(vault_core::native_operation::SigningRoundPrepareError::NotRoundZero),
            VaultNativeStatus::RoundContinuationUnavailable
        );
        assert_eq!(
            map_prepare(vault_core::native_operation::SigningRoundPrepareError::Binding),
            VaultNativeStatus::BindingMismatch
        );
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let requests = independent_two_round_requests();
        let foreign_network = match crate::selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let foreign_child = SigningRequest::new(
            requests.second.request_id,
            foreign_network,
            requests.account,
            requests.second.pczt().to_vec(),
        )
        .unwrap();
        let foreign_network_next = SigningRoundRequest::later(
            requests.operation_id,
            foreign_network,
            requests.account,
            requests.manifest_digest,
            1,
            AcceptedPrefixDigest::new([0x90; 32]),
            vec![SigningRoundRequestChild::new(1, foreign_child)],
        )
        .unwrap();
        assert!(matches!(
            prepare_round_zero(
                foreign_network_next,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            ),
            Err(VaultNativeStatus::NetworkMismatch)
        ));

        let requests = independent_two_round_requests();
        let foreign_account = AccountCommitment([0x42; 32]);
        assert_ne!(foreign_account, requests.account);
        let foreign_child = SigningRequest::new(
            requests.second.request_id,
            requests.network,
            foreign_account,
            requests.second.pczt().to_vec(),
        )
        .unwrap();
        let foreign_account_next = SigningRoundRequest::later(
            requests.operation_id,
            requests.network,
            foreign_account,
            requests.manifest_digest,
            1,
            AcceptedPrefixDigest::new([0x90; 32]),
            vec![SigningRoundRequestChild::new(1, foreign_child)],
        )
        .unwrap();
        assert!(matches!(
            prepare_round_zero(
                foreign_account_next,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            ),
            Err(VaultNativeStatus::BindingMismatch)
        ));

        let requests = independent_two_round_requests();
        let next = requests.later(AcceptedPrefixDigest::new([0x91; 32]));
        assert!(matches!(
            prepare_round_zero(
                next,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            ),
            Err(VaultNativeStatus::RoundContinuationUnavailable)
        ));
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
    }

    #[test]
    fn prepare_resource_limit_is_typed_and_releases_its_exact_owner() {
        reset_worker_drain_probe();
        assert_eq!(
            map_finish(vault_core::native_operation::SigningRoundFinishError::ResourceLimit),
            VaultNativeStatus::ResourceLimit
        );
        assert_eq!(
            map_projection(
                vault_core::native_operation::SigningRoundProjectionError::ResourceLimit
            ),
            VaultNativeStatus::ResourceLimit
        );
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let tiny_review =
            NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 1, 64).unwrap();
        assert!(matches!(
            prepare_round_zero(
                fixture.request,
                SpendPolicy::provisional(crate::selected_network()),
                tiny_review,
            ),
            Err(VaultNativeStatus::ResourceLimit)
        ));
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.closing.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
        drop(viewing);
        assert_worker_payloads_drained_before_claim();

        let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            retry.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert_worker_payloads_drained_before_claim();
    }

    #[test]
    fn conceal_and_terminal_cancel_tokens_are_not_interchangeable() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        assert_eq!(
            conceal_request(RoundRequestRetireToken(begun.terminal_cancel().0)),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            terminal_cancel(RoundTerminalCancelToken(begun.request_retire().0)),
            Err(VaultNativeStatus::InvalidHandle)
        );
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn final_helper_remains_a_real_round_zero_request() {
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let child = fixture.request.children()[0].request().clone();
        assert_eq!(final_one_child_round(child).round_index(), 0);
    }

    fn install_one_time_testnet_selection() -> fixture_tests::InstalledSelection {
        let selection = install_base_selection();
        let generation = [1; 32];
        // SAFETY: Public fixture generation and payload buffers remain readable
        // for each synchronous native call; activation uses the production flow.
        let switch = unsafe {
            crate::vault_network_switch_begin(
                NetworkId::Testnet as u32,
                generation.as_ptr(),
                generation.len(),
            )
        };
        assert_eq!(switch.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(
                    switch.token,
                    selection.payload.as_ptr(),
                    selection.payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(switch.token),
            VaultNativeStatus::Ok
        );
        selection
    }

    #[test]
    fn one_time_policy_off_rejects_receive_refund_and_mixed_before_round_review() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_one_time_testnet_selection();
        for bytes in [
            include_bytes!("../../../fixtures/mobile/one-time-mixed-request.cbor").as_slice(),
            include_bytes!("../../../fixtures/mobile/one-time-mixed-request.receive.cbor")
                .as_slice(),
            include_bytes!("../../../fixtures/mobile/one-time-mixed-request.refund.cbor")
                .as_slice(),
        ] {
            let vault_protocol::Message::SigningRoundRequest(round) =
                vault_protocol::Message::decode_for_ur_type(
                    vault_protocol::UrMessageType::RoundRequest.as_str(),
                    bytes,
                )
                .unwrap()
            else {
                panic!("public payment")
            };
            let child = current_public_request(round.children()[0].request());
            let result = prepare_round_zero(
                final_one_child_round(child),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            );
            assert!(matches!(
                result,
                Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
            ));
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.accepted.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
        }
    }

    #[test]
    fn one_time_typed_round_hidden_ack_preserves_disabled_status_without_review_or_qr() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_one_time_testnet_selection();
        let standard = retained_round_fixture(RetainedRoundCase::Ordinary)
            .request
            .children()[0]
            .request()
            .clone();
        for bytes in [
            include_bytes!("../../../fixtures/mobile/one-time-mixed-request.cbor").as_slice(),
            include_bytes!("../../../fixtures/mobile/one-time-mixed-request.receive.cbor")
                .as_slice(),
            include_bytes!("../../../fixtures/mobile/one-time-mixed-request.refund.cbor")
                .as_slice(),
        ] {
            let vault_protocol::Message::SigningRoundRequest(round) =
                vault_protocol::Message::decode_for_ur_type(
                    vault_protocol::UrMessageType::RoundRequest.as_str(),
                    bytes,
                )
                .unwrap()
            else {
                panic!("public one-time child")
            };
            let child = current_public_request(round.children()[0].request());
            let manifest = LogicalSigningManifest::new(
                LogicalOperationId::new([0x71; 32]),
                child.network,
                child.account_commitment,
                vec![
                    LogicalManifestChild::new(0, standard.request_id, standard.request_digest),
                    LogicalManifestChild::new(1, child.request_id, child.request_digest),
                ],
                vec![LogicalManifestRound::new(0, 0, 2)],
                vec![],
            )
            .unwrap();
            let batch = SigningRoundRequest::round_zero(
                manifest,
                vec![
                    SigningRoundRequestChild::new(0, standard.clone()),
                    SigningRoundRequestChild::new(1, child.clone()),
                ],
            )
            .unwrap();
            for request in [final_one_child_round(child), batch] {
                let mut encoder =
                    UrFragmentEncoder::for_signing_round_request(&request, 200).unwrap();
                let fragments = (0..encoder.fragment_count())
                    .map(|_| encoder.next_fragment().unwrap())
                    .collect::<Vec<_>>();
                let neutral = crate::vault_unified_scan_begin();
                assert_eq!(neutral.status, VaultNativeStatus::Ok);
                let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
                assert_eq!(adopted.status, VaultNativeStatus::Pending);
                for fragment in &fragments[1..] {
                    // SAFETY: Each public fragment remains readable for this synchronous call.
                    let result = unsafe {
                        crate::vault_round_scan_frame(
                            adopted.scan,
                            fragment.as_ptr(),
                            fragment.len(),
                        )
                    };
                    assert!(matches!(
                        result.status,
                        VaultNativeStatus::Pending | VaultNativeStatus::Ok
                    ));
                }
                assert_eq!(crate::vault_round_scan_status(adopted.scan).phase, 3);
                let hidden = crate::vault_round_camera_stopped(adopted.scan);
                assert_eq!(hidden.status, VaultNativeStatus::Ok);
                let denied = crate::vault_round_acknowledge_hidden(hidden.hidden);
                assert_eq!(denied.status as u32, 21);
                assert_eq!(
                    denied.status,
                    VaultNativeStatus::OneTimeAddressVerificationDisabled
                );
                assert_eq!(denied.outcome, 0);
                assert_eq!(denied.review.bytes, [0; 32]);
                assert_eq!(denied.request_retire.bytes, [0; 32]);
                assert_eq!(denied.terminal_cancel.bytes, [0; 32]);
                assert_eq!(denied.response.display.bytes, [0; 32]);
                assert_eq!(denied.response.acknowledgement.bytes, [0; 32]);
                assert_eq!((denied.lifetime_kind, denied.remaining_ms), (0, 0));
                assert!(matches!(
                    OWNER.get().unwrap().lock().unwrap().state,
                    SessionState::Idle
                ));
                let review = crate::vault_custody_round_review(denied.review);
                assert_eq!(review.status, VaultNativeStatus::InvalidHandle);
                assert!(review.review_json.data.is_null());
                assert_eq!(review.review_json.len, 0);
                let observed = [0; 32];
                // SAFETY: The test-owned binding remains readable for this synchronous call.
                let approval = unsafe {
                    crate::vault_round_approve(denied.review, observed.as_ptr(), observed.len())
                };
                assert_eq!(approval.status, VaultNativeStatus::InvalidHandle);
                assert_eq!(approval.lease.bytes, [0; 32]);
                let frame = crate::vault_round_response_frame(denied.response, 0);
                assert_eq!(frame.status, VaultNativeStatus::ViewingStale);
                assert!(frame.modules.data.is_null());
                assert_eq!(
                    (frame.modules.len, frame.frame_count, frame.side),
                    (0, 0, 0)
                );
                let viewing = viewing_api::owner().lock().unwrap();
                assert!(viewing.round.accepted.is_none());
                assert_eq!(viewing.round.worker_count(), 0);
                drop(viewing);
                for enabled in [1, 0] {
                    assert_eq!(
                        crate::vault_one_time_address_verification_policy_set(enabled),
                        VaultNativeStatus::Ok
                    );
                    let stale = crate::vault_round_acknowledge_hidden(hidden.hidden);
                    assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
                    assert_eq!(stale.outcome, 0);
                    assert_eq!(stale.review.bytes, [0; 32]);
                    assert_eq!(stale.response.display.bytes, [0; 32]);
                }
                assert_fresh_neutral_admission();
            }
        }
    }

    #[test]
    fn one_time_policy_off_rejects_later_member_after_standard_member() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_one_time_testnet_selection();
        let standard = retained_round_fixture(RetainedRoundCase::Ordinary)
            .request
            .children()[0]
            .request()
            .clone();
        let vault_protocol::Message::SigningRoundRequest(round) =
            vault_protocol::Message::decode_for_ur_type(
                vault_protocol::UrMessageType::RoundRequest.as_str(),
                include_bytes!("../../../fixtures/mobile/one-time-mixed-request.cbor"),
            )
            .unwrap()
        else {
            panic!("public later child")
        };
        let later = current_public_request(round.children()[0].request());
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([0x71; 32]),
            later.network,
            later.account_commitment,
            vec![
                LogicalManifestChild::new(0, standard.request_id, standard.request_digest),
                LogicalManifestChild::new(1, later.request_id, later.request_digest),
            ],
            vec![LogicalManifestRound::new(0, 0, 2)],
            vec![],
        )
        .unwrap();
        let request = SigningRoundRequest::round_zero(
            manifest,
            vec![
                SigningRoundRequestChild::new(0, standard),
                SigningRoundRequestChild::new(1, later),
            ],
        )
        .unwrap();
        assert!(matches!(
            prepare_round_zero(
                request,
                SpendPolicy::provisional(crate::selected_network()),
                limits()
            ),
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        ));
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
    }

    #[test]
    fn one_time_policy_mutation_rejected_during_first_round_review() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.accepted.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
        }
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Pending
        );
        assert!(crate::one_time_policy::enabled());
        assert!(review(begun.review()).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn one_time_mixed_round_projects_sources_and_verifies_the_native_response() {
        let _guard = crate::lock_process_owner_for_test();
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let selection = install_one_time_testnet_selection();
        let selected = crate::viewing_api::snapshot().unwrap();
        let vault_protocol::Message::SigningRoundRequest(round) =
            vault_protocol::Message::decode_for_ur_type(
                vault_protocol::UrMessageType::RoundRequest.as_str(),
                include_bytes!("../../../fixtures/mobile/one-time-mixed-request.cbor"),
            )
            .unwrap()
        else {
            panic!("public one-time request");
        };
        let child = current_public_request(round.children()[0].request());
        assert_eq!(child.network, crate::selected_network());
        assert_eq!(
            child.account_commitment,
            selected
                .identity
                .signing_account()
                .account_context()
                .account_commitment()
        );
        let request = final_one_child_round(child);
        let identity = &selected.identity;
        let peer = vault_core::signing_round_verification::prepare_round_zero(
            identity.signing_account(),
            SpendPolicy::provisional(crate::selected_network()),
            request.clone(),
            limits(),
        )
        .unwrap();
        let begun = prepare_round_zero(
            request.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let json: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        let inputs = json["content"]["members"][0]["review"]["inputs"]
            .as_array()
            .unwrap();
        assert_eq!(
            inputs
                .iter()
                .map(|i| i["address_source"].as_str().unwrap())
                .collect::<Vec<_>>(),
            ["refund", "one_time", "standard"]
        );
        if let Some(path) = std::env::var_os("VAULT_OTIVK_ROUND_REVIEW_EXPORT_PATH") {
            let path = std::path::PathBuf::from(path);
            std::fs::write(&path, snapshot.review_json()).unwrap();
            std::fs::write(
                path.with_extension("account.cbor"),
                vault_protocol::Message::AccountExport(identity.account_export().unwrap())
                    .encode()
                    .unwrap(),
            )
            .unwrap();
            std::fs::write(
                path.with_extension("request.cbor"),
                request.encode().unwrap(),
            )
            .unwrap();
        }
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let canonical = {
            let owner = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner");
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("response");
            };
            assert_eq!(
                responded.value.response.response.response().children()[0]
                    .signatures()
                    .len(),
                3
            );
            responded
                .value
                .response
                .response
                .canonical_response()
                .to_vec()
        };
        peer.verify_response(&canonical).unwrap();
        assert!(redisplay(response).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert!(redisplay(response).is_err());
    }

    #[test]
    fn retained_base_fixtures_complete_with_exact_native_review_facts() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut cases = vec![
                RetainedRoundCase::Ordinary,
                RetainedRoundCase::SelfPayment,
                RetainedRoundCase::MaximumNoChange,
                RetainedRoundCase::OrdinaryTransparentInput,
                RetainedRoundCase::EphemeralRefundShielding,
                RetainedRoundCase::LinkedTransparentParent,
            ];
            if network == NetworkId::Testnet {
                cases.push(RetainedRoundCase::LinkedShieldedParent);
            }
            for case in cases {
                let _guard = crate::lock_process_owner_for_test();
                // Choose the fixture network only after the shared owner was reset.
                let selection = if network == NetworkId::Testnet {
                    install_one_time_testnet_selection()
                } else {
                    install_base_selection()
                };
                assert_eq!(crate::selected_network(), network);
                let selected = crate::viewing_api::snapshot().unwrap();
                let account_commitment = selected
                    .identity
                    .signing_account()
                    .account_context()
                    .account_commitment();
                let fixture = retained_round_fixture(case);
                assert!(!fixture.label.is_empty());
                assert_eq!(fixture.network, crate::selected_network());
                assert_eq!(fixture.account.account_commitment, account_commitment);
                assert_eq!(
                    selection.material.protected_payload().unwrap().as_slice(),
                    selection.payload.as_slice()
                );
                let begun = prepare_round_zero(
                    fixture.request,
                    SpendPolicy::provisional(crate::selected_network()),
                    limits(),
                )
                .unwrap();
                let snapshot = review(begun.review()).unwrap();
                assert_eq!(snapshot.fee_zat(), fixture.fee_zat);
                assert_eq!(snapshot.total_leaving_zat(), fixture.total_leaving_zat);
                if let Some(expected) = fixture.pools {
                    assert_eq!(snapshot.pools().len(), expected.len());
                    for (actual, expected) in snapshot.pools().iter().zip(expected) {
                        assert_eq!(actual.pool(), expected.pool);
                        assert_eq!(actual.input_zat(), expected.input_zat);
                        assert_eq!(actual.owned_output_zat(), expected.owned_output_zat);
                        assert_eq!(actual.external_output_zat(), expected.external_output_zat);
                        assert_eq!(actual.net_zat(), expected.net_zat);
                    }
                }
                if let Some(expected) = fixture.intermediate {
                    assert_eq!(snapshot.verified_intermediates().len(), 1);
                    let actual = snapshot.verified_intermediates()[0];
                    assert_eq!(actual.parent_ordinal(), expected.parent_ordinal);
                    assert_eq!(actual.pool(), expected.pool);
                    assert_eq!(actual.action_index(), expected.action_index);
                    assert_eq!(actual.value_zat(), expected.value_zat);
                } else {
                    assert!(snapshot.verified_intermediates().is_empty());
                }
                let binding = snapshot.review_binding();
                drop(snapshot);
                let response = finish(
                    approve(begun.review(), binding).unwrap().lease,
                    selection.payload.as_slice(),
                )
                .unwrap()
                .response;
                assert!(!redisplay(response).unwrap().metadata().is_empty());
                terminal_cancel(begun.terminal_cancel()).unwrap();
            }
        }
    }

    #[test]
    fn empty_and_nfkd_hidden_selections_finish_through_the_selected_context() {
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_empty_hidden_selection();
            assert!(selection.hidden_context.is_some());
            let child = retained_round_fixture(RetainedRoundCase::Ordinary)
                .request
                .children()[0]
                .request()
                .clone();
            let begun = prepare_round_zero(
                final_one_child_round(child),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let response = finish(
                approve(begun.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            assert!(redisplay(response).is_ok());
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_nfkd_hidden_selection();
            assert!(selection.hidden_context.is_some());
            let request = final_one_child_round(nfkd_hidden_request(&selection));
            let begun = prepare_round_zero(
                request,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let response = finish(
                approve(begun.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            assert!(redisplay(response).is_ok());
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn terminal_cancel_revokes_before_review_worker_drains() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::Pending)
        );
        assert!(matches!(
            review(begun.review()),
            Err(VaultNativeStatus::InvalidHandle)
        ));
        assert!(viewing_api::owner().lock().unwrap().round.closing.is_some());
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert!(viewing_api::owner().lock().unwrap().round.closing.is_none());
    }

    #[test]
    fn detached_retirement_blocks_other_cleanup_until_its_payload_drops() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        reset_worker_drain_probe();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        drop(review(begun.review()).unwrap());
        let detached = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let mut session = OWNER.get().unwrap().lock().unwrap();
            retire_for_request_loss(&mut viewing, &mut session).unwrap()
        };
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        let mut wrong = begun.request_retire();
        wrong.0[0] ^= 1;
        assert_eq!(
            conceal_request(wrong),
            Err(VaultNativeStatus::InvalidHandle)
        );
        drop(detached);
        conceal_request(begun.request_retire()).unwrap();
        assert_worker_payloads_drained_before_claim();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        drop(review(begun.review()).unwrap());
        let detached = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let mut session = OWNER.get().unwrap().lock().unwrap();
            retire_for_lifecycle(&mut viewing, &mut session).unwrap()
        };
        assert_eq!(
            crate::vault_viewing_invalidate(),
            VaultNativeStatus::Pending
        );
        drop(detached);
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_worker_payloads_drained_before_claim();
    }

    #[test]
    fn public_cleanup_waits_for_detached_payload_and_cannot_clear_replacement_marker() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        drop(review(begun.review()).unwrap());
        let request_retire = begun.request_retire();
        arm_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        let cleanup = std::thread::spawn(move || conceal_request(request_retire));
        wait_for_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        let mut wrong = begun.request_retire();
        wrong.0[0] ^= 1;
        assert_eq!(
            conceal_request(wrong),
            Err(VaultNativeStatus::InvalidHandle)
        );
        release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        cleanup.join().unwrap().unwrap();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let old = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        drop(review(old.review()).unwrap());
        let old_request_retire = old.request_retire();
        arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        let stale = std::thread::spawn(move || conceal_request(old_request_retire));
        wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        conceal_request(old.request_retire()).unwrap();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let replacement = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        drop(review(replacement.review()).unwrap());
        let replacement_retirement = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let mut session = OWNER.get().unwrap().lock().unwrap();
            retire_for_request_loss(&mut viewing, &mut session).unwrap()
        };
        release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        assert_eq!(stale.join().unwrap(), Err(VaultNativeStatus::InvalidHandle));
        assert_eq!(
            conceal_request(replacement.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        drop(replacement_retirement);
        conceal_request(replacement.request_retire()).unwrap();
    }

    #[test]
    fn failed_finish_drops_operation_before_worker_claim_and_allows_retry() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding).unwrap().lease;
        reset_worker_drain_probe();
        assert_eq!(
            finish(lease, &[]).err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        assert_worker_payloads_drained_before_claim();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let retry = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        terminal_cancel(retry.terminal_cancel()).unwrap();
    }

    #[test]
    fn conceal_revokes_inflight_review_and_preserves_published_prefix_as_lost() {
        {
            let _guard = crate::lock_process_owner_for_test();
            let _selection = install_base_selection();
            let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
            let begun = prepare_round_zero(
                fixture.request,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            assert_eq!(
                conceal_request(begun.request_retire()),
                Err(VaultNativeStatus::Pending)
            );
            drop(snapshot);
            conceal_request(begun.request_retire()).unwrap();
        }
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
            let child = fixture.request.children()[0].request().clone();
            let future = SigningRequest::new(
                RequestId::new([0xcb; 32]),
                child.network,
                child.account_commitment,
                child.pczt().to_vec(),
            )
            .unwrap();
            let begun = prepare_round_zero(
                nonfinal_first_round(child, &future),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let response = finish(
                approve(begun.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            conceal_request(begun.request_retire()).unwrap();
            assert!(matches!(
                redisplay(response),
                Err(VaultNativeStatus::ViewingStale)
            ));
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert_eq!(accepted.delivery, RoundDeliveryState::DeliveryLost);
            assert!(accepted.selected_identity.is_none());
            drop(viewing);
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn expired_review_is_retired_and_cannot_be_reused() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        {
            let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &mut owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_mut() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Reviewing(value) = &mut round.phase else {
                panic!("reviewing phase")
            };
            value.lifetime.set_deadline_for_test(Instant::now());
        }
        assert!(matches!(
            review(begun.review()),
            Err(VaultNativeStatus::Expired)
        ));
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn signing_cancel_wins_before_publication_and_duplicate_lease_cannot_publish() {
        for invalidate in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
            let begun = prepare_round_zero(
                fixture.request,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let lease = approve(begun.review(), binding).unwrap().lease;
            let duplicate = RoundLease(Zeroizing::new(*lease.as_bytes()));
            let payload = selection.payload.to_vec();
            arm_signing_pause();
            let worker = std::thread::spawn(move || {
                reset_worker_drain_probe();
                let result = finish(lease, &payload);
                assert_worker_payloads_drained_before_claim();
                result
            });
            wait_for_signing_pause();
            assert!(matches!(
                finish(duplicate, selection.payload.as_slice()),
                Err(VaultNativeStatus::InvalidLease)
            ));
            if invalidate {
                assert_eq!(
                    crate::vault_viewing_invalidate(),
                    VaultNativeStatus::Pending
                );
            } else {
                assert_eq!(
                    conceal_request(begun.request_retire()),
                    Err(VaultNativeStatus::Pending)
                );
            }
            release_signing_pause();
            assert!(matches!(
                worker.join().unwrap(),
                Err(VaultNativeStatus::ViewingStale)
            ));
            assert!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .is_none()
            );
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            if invalidate {
                assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
            } else {
                conceal_request(begun.request_retire()).unwrap();
            }
        }
    }

    #[test]
    fn next_request_hidden_close_drains_the_retained_response_and_prefix() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_empty_hidden_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let child = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xcc; 32]),
            child.network,
            child.account_commitment,
            child.pczt().to_vec(),
        )
        .unwrap();
        let begun = prepare_round_zero(
            nonfinal_first_round(child, &future),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert!(redisplay(response).is_ok());
        let (prefix, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            (
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let context = selection.hidden_context.unwrap();
        arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close_worker = std::thread::spawn(|| crate::vault_passphrase_context_close_begin());
        wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert!(prefix.upgrade().is_some());
        assert!(identity.upgrade().is_some());
        assert_eq!(
            crate::vault_passphrase_context_close_commit(context),
            VaultNativeStatus::Pending
        );
        release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close = close_worker.join().unwrap();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
        assert!(prefix.upgrade().is_none());
        assert!(identity.upgrade().is_none());
        let reopened = install_empty_hidden_selection();
        assert_ne!(reopened.generation, selection.generation);
    }

    #[test]
    fn next_request_hidden_close_retires_promoted_continuation_and_anchors() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_empty_hidden_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(first.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(first.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let (expected_prefix, prefix, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let next = requests.later(expected_prefix);
        let _active = prepare_next_request_through_intake(&next);
        assert!(redisplay(response).is_err());
        let context = selection.hidden_context.unwrap();
        arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close_worker = std::thread::spawn(|| crate::vault_passphrase_context_close_begin());
        wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert!(prefix.upgrade().is_some());
        assert!(identity.upgrade().is_some());
        assert_eq!(
            crate::vault_passphrase_context_close_commit(context),
            VaultNativeStatus::Pending
        );
        release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close = close_worker.join().unwrap();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert!(prefix.upgrade().is_none());
        assert!(identity.upgrade().is_none());
        let reopened = install_empty_hidden_selection();
        assert_ne!(reopened.generation, selection.generation);
    }

    #[test]
    fn next_request_full_invalidation_drains_retained_response_and_prefix() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_empty_hidden_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let child = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xcd; 32]),
            child.network,
            child.account_commitment,
            child.pczt().to_vec(),
        )
        .unwrap();
        let begun = prepare_round_zero(
            nonfinal_first_round(child, &future),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert!(redisplay(response).is_ok());
        let (prefix, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            (
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let invalidation = std::thread::spawn(|| crate::vault_viewing_invalidate());
        wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert!(prefix.upgrade().is_some());
        assert!(identity.upgrade().is_some());
        assert_eq!(
            crate::vault_viewing_invalidate(),
            VaultNativeStatus::Pending
        );
        release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert_eq!(invalidation.join().unwrap(), VaultNativeStatus::Pending);
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert!(viewing.round.closing.is_none());
        drop(viewing);
        assert!(prefix.upgrade().is_none());
        assert!(identity.upgrade().is_none());
    }

    #[test]
    fn lifecycle_fault_preflight_preserves_base_and_hidden_selection() {
        let _guard = crate::lock_process_owner_for_test();
        let base = install_base_selection();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, base.generation);
            viewing.round.set_worker_fault_for_test(true);
        }
        assert_eq!(
            crate::vault_viewing_invalidate(),
            VaultNativeStatus::Internal
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, base.generation);
            assert_eq!(
                viewing_api::selected_origin(&viewing),
                Some(viewing_api::SelectedOrigin::Base)
            );
            assert!(!viewing_api::selection_mutation_pending(&viewing));
            assert!(viewing.round.closing.is_none());
            viewing.round.set_worker_fault_for_test(false);
        }
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);

        let hidden = install_empty_hidden_selection();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, hidden.generation);
            viewing.round.set_worker_fault_for_test(true);
        }
        assert_eq!(
            crate::vault_passphrase_context_close_begin().status,
            VaultNativeStatus::Internal
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, hidden.generation);
            assert_eq!(
                viewing_api::selected_origin(&viewing),
                Some(viewing_api::SelectedOrigin::Passphrase)
            );
            assert!(!viewing_api::selection_mutation_pending(&viewing));
            assert!(viewing.round.closing.is_none());
            viewing.round.set_worker_fault_for_test(false);
        }
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn full_invalidation_cannot_clear_a_marker_installed_after_payload_drop() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        let cleanup = std::thread::spawn(|| crate::vault_viewing_invalidate());
        wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        let replacement = ClosingRoundIdentity {
            request_retire: [0x31; HANDLE_BYTES],
            terminal_cancel: [0x32; HANDLE_BYTES],
            generation: viewing_api::owner().lock().unwrap().generation,
            owner: ClosingRoundOwner::Operation(
                vault_protocol::logical_manifest::LogicalOperationId::new([0x33; 32]),
            ),
            intent: ClosingIntent::Terminal,
        };
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.round.closing = Some(ClosingRoundMarker {
                request_retire: replacement.request_retire,
                terminal_cancel: replacement.terminal_cancel,
                generation: replacement.generation,
                owner: replacement.owner,
                intent: replacement.intent,
            });
        }
        release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        assert_eq!(cleanup.join().unwrap(), VaultNativeStatus::Pending);
        assert_eq!(
            closing_identity(&viewing_api::owner().lock().unwrap()),
            Some(replacement)
        );
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert!(viewing_api::owner().lock().unwrap().round.closing.is_none());
    }

    #[test]
    fn external_transparent_parent_cannot_be_deferred_to_a_later_round() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        assert_eq!(
            prepare_round_zero(
                linked_transparent_parent_split(),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert!(viewing.round.closing.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
    }

    #[test]
    fn owned_transparent_dependency_completes_two_base_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        run_owned_dependent_positive(
            &selection,
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            0x91,
        );
    }

    #[test]
    fn owned_transparent_dependency_completes_two_nfkd_hidden_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        run_owned_dependent_positive(&selection, &nfkd_seed(), 0x93);
    }

    #[test]
    fn owned_dependency_rejects_foreign_selection_and_stripped_parent() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        let base_seed = vault_test_host::fixture::SYNTHETIC_VAULT_SEED;

        let foreign_fixture = build_owned_round_tex_fixture_for_seed_and_network(
            &base_seed,
            crate::selected_network(),
        )
        .unwrap();
        let foreign_child = foreign_fixture.payment_pczt.clone();
        let foreign = owned_dependent_rounds(
            foreign_fixture,
            selection.account_commitment,
            &foreign_child,
            0x95,
        );
        assert_eq!(
            prepare_round_zero(
                foreign.round_zero,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.accepted.is_none());
            assert!(viewing.round.closing.is_none());
        }

        let mut stripped_parent = build_owned_round_tex_fixture_for_seed_and_network(
            &nfkd_seed(),
            crate::selected_network(),
        )
        .unwrap();
        stripped_parent.funding_pczt = stripped_parent.stripped_parent_pczt.clone();
        let child = stripped_parent.payment_pczt.clone();
        let stripped =
            owned_dependent_rounds(stripped_parent, selection.account_commitment, &child, 0x97);
        assert_eq!(
            prepare_round_zero(
                stripped.round_zero,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert!(viewing.round.closing.is_none());
    }

    #[test]
    fn next_request_committed_dependent_child_substitution_preserves_predecessor() {
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let fixture = build_owned_round_tex_fixture_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                crate::selected_network(),
            )
            .unwrap();
            let stripped_child = fixture.stripped_child_pczt.clone();
            let correct_child = fixture.payment_pczt.clone();
            let requests = owned_dependent_rounds(
                fixture,
                selection.account_commitment,
                &stripped_child,
                0x99,
            );
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let prior = exact_predecessor_snapshot();
            let digest = AcceptedPrefixDigest::new(prior.accepted.prefix.digest());

            assert_eq!(
                try_next_request_through_intake(&requests.later(digest)).err(),
                Some(VaultNativeStatus::BindingMismatch)
            );
            assert_exact_predecessor(&prior);

            let substituted = SigningRequest::new(
                requests.child.request_id,
                crate::selected_network(),
                selection.account_commitment,
                correct_child,
            )
            .unwrap();
            assert_eq!(
                try_next_request_through_intake(&requests.later_with(digest, substituted)).err(),
                Some(VaultNativeStatus::BindingMismatch)
            );
            assert_exact_predecessor(&prior);

            let accepted = Arc::downgrade(&prior.accepted);
            let response = Arc::downgrade(&prior.response);
            terminal_cancel(first.terminal_cancel()).unwrap();
            drop(prior);
            assert!(accepted.upgrade().is_none());
            assert!(response.upgrade().is_none());
        }

        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let fixture = build_owned_round_tex_fixture_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                crate::selected_network(),
            )
            .unwrap();
            let correct_child = fixture.payment_pczt.clone();
            let alternate_child = fixture.stripped_child_pczt.clone();
            let requests =
                owned_dependent_rounds(fixture, selection.account_commitment, &correct_child, 0x9b);
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let prior = exact_predecessor_snapshot();
            let digest = AcceptedPrefixDigest::new(prior.accepted.prefix.digest());
            let alternate = SigningRequest::new(
                requests.child.request_id,
                crate::selected_network(),
                selection.account_commitment,
                alternate_child,
            )
            .unwrap();
            assert_eq!(
                try_next_request_through_intake(&requests.later_with(digest, alternate)).err(),
                Some(VaultNativeStatus::BindingMismatch)
            );
            assert_exact_predecessor(&prior);

            let second_request = requests.later(digest);
            let RoundHiddenOutcome::Reviewed(second) =
                try_next_request_through_intake(&second_request).unwrap()
            else {
                panic!("committed child must prepare a successor")
            };
            let snapshot = review(second.review()).unwrap();
            let [intermediate] = snapshot.verified_intermediates() else {
                panic!("one owned transparent parent")
            };
            assert_eq!(intermediate.parent_ordinal(), 0);
            assert_eq!(intermediate.pool(), PoolId::Transparent);
            assert_eq!(
                intermediate.action_index(),
                requests.fixture.ephemeral_output_index
            );
            assert_eq!(
                intermediate.value_zat(),
                requests.fixture.ephemeral_value_zat
            );
            let binding = snapshot.review_binding();
            let approved = reviewing_owner_binding(second.review());
            drop(snapshot);
            let response = finish(
                approve(second.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            assert_response_locations(
                &second_request,
                approved,
                1,
                &requests.child,
                &requests.fixture.payment_signature_locations,
            );
            assert!(redisplay(response).is_ok());
            drop(prior);
            terminal_cancel(first.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn next_request_promoted_continuation_phase_fences_reject_stale_authority() {
        for action in 0..4 {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let (old_wrapper, old_response) = {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("round predecessor")
                };
                let RoundSession::Responded(responded) = round.as_ref() else {
                    panic!("responded predecessor")
                };
                (
                    Arc::downgrade(&accepted.accepted),
                    Arc::downgrade(&responded.value.response),
                )
            };
            let scan = scan_begin(
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let (request_retire, replacement, identity, generation, origin, terminal, delivery) = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("staged predecessor")
                };
                let RoundSession::Staging(staging) = round.as_ref() else {
                    panic!("staged predecessor")
                };
                let request_retire = stage_phase_request_retire(&staging.phase);
                let accepted = viewing.round.accepted.as_mut().unwrap();
                let replacement = Arc::new(AcceptedLogicalPrefix {
                    prefix: Arc::clone(&accepted.accepted.prefix),
                    binding: accepted.accepted.binding,
                });
                accepted.accepted = Arc::clone(&replacement);
                (
                    RoundRequestRetireToken(request_retire),
                    replacement,
                    Arc::clone(accepted.selected_identity.as_ref().unwrap()),
                    accepted.generation,
                    accepted.origin,
                    accepted.terminal_cancel,
                    accepted.delivery,
                )
            };
            match action {
                0 => {
                    arm_cleanup_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                    let worker = std::thread::spawn(move || cancel_intake(scan.scan));
                    wait_for_cleanup_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                    assert!(old_wrapper.upgrade().is_some());
                    assert!(old_response.upgrade().is_some());
                    assert!(viewing_api::owner().lock().unwrap().round.worker_count() > 0);
                    assert_eq!(
                        scan_begin(
                            SpendPolicy::provisional(crate::selected_network()),
                            limits(),
                        )
                        .err(),
                        Some(VaultNativeStatus::ViewingStale)
                    );
                    release_cleanup_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                    worker.join().unwrap().unwrap();
                }
                1 => conceal_request(request_retire).unwrap(),
                2 | 3 => {
                    assert_eq!(
                        scan_status(scan.scan).unwrap().phase,
                        RoundScanPhase::Collecting
                    );
                    assert!(old_wrapper.upgrade().is_some());
                    assert!(old_response.upgrade().is_some());
                    {
                        let viewing = viewing_api::owner().lock().unwrap();
                        let accepted = viewing.round.accepted.as_ref().unwrap();
                        assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
                        assert!(
                            accepted
                                .selected_identity
                                .as_ref()
                                .is_some_and(|selected| Arc::ptr_eq(selected, &identity))
                        );
                        assert_eq!(accepted.generation, generation);
                        assert_eq!(accepted.origin, origin);
                        assert_eq!(accepted.request_retire, first.request_retire().0);
                        assert_eq!(accepted.terminal_cancel, terminal);
                        assert_eq!(accepted.delivery, delivery);
                        assert!(viewing.round.closing.is_none());
                    }
                    {
                        let mut session = crate::OWNER.get().unwrap().lock().unwrap();
                        let SessionState::Round(round) = &mut session.state else {
                            panic!("staged predecessor")
                        };
                        let RoundSession::Staging(staging) = round.as_mut() else {
                            panic!("staged predecessor")
                        };
                        if action == 2 {
                            let RoundStagePhase::Intake(phase) = &mut staging.phase else {
                                panic!("collecting stage")
                            };
                            let RoundIntakePhase::Collecting(collecting) = phase.as_mut() else {
                                panic!("collecting stage")
                            };
                            collecting.context.deadline = Instant::now();
                            collecting
                                .context
                                .lifetime
                                .set_deadline_for_test(Instant::now());
                        } else {
                            staging.predecessor.value.deadline = Instant::now();
                            staging
                                .predecessor
                                .value
                                .lifetime
                                .set_deadline_for_test(Instant::now());
                        }
                    }
                    assert_eq!(
                        scan_status(scan.scan).err(),
                        Some(VaultNativeStatus::Expired)
                    );
                }
                _ => unreachable!(),
            }
            assert!(old_wrapper.upgrade().is_none());
            assert!(old_response.upgrade().is_none());
            {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
                assert!(
                    accepted
                        .selected_identity
                        .as_ref()
                        .is_some_and(|selected| Arc::ptr_eq(selected, &identity))
                );
                assert_eq!(accepted.generation, generation);
                assert_eq!(accepted.origin, origin);
                assert_eq!(accepted.request_retire, first.request_retire().0);
                assert_eq!(accepted.terminal_cancel, terminal);
                assert_eq!(accepted.delivery, delivery);
                assert!(viewing.round.closing.is_none());
                assert_eq!(viewing.round.worker_count(), 0);
            }
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            terminal_cancel(first.terminal_cancel()).unwrap();
            drop(replacement);
            drop(identity);
        }

        for preparing in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let (old_wrapper, old_response) = {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("round predecessor")
                };
                let RoundSession::Responded(responded) = round.as_ref() else {
                    panic!("responded predecessor")
                };
                (
                    Arc::downgrade(&accepted.accepted),
                    Arc::downgrade(&responded.value.response),
                )
            };
            let request = requests.later(AcceptedPrefixDigest::new(
                old_wrapper.upgrade().unwrap().prefix.digest(),
            ));
            let scan = scan_begin(
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let (worker, pause, request_retire) = if preparing {
                intake_tests::feed(scan.scan, &request);
                let hidden = camera_stopped(scan.scan).unwrap().hidden;
                arm_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
                let worker = std::thread::spawn(move || acknowledge_hidden(hidden).map(|_| ()));
                wait_for_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
                let request_retire = {
                    let session = crate::OWNER.get().unwrap().lock().unwrap();
                    let SessionState::Round(round) = &session.state else {
                        panic!("preparing successor")
                    };
                    let RoundSession::Staging(staging) = round.as_ref() else {
                        panic!("preparing successor")
                    };
                    RoundRequestRetireToken(stage_phase_request_retire(&staging.phase))
                };
                (worker, &PREPARE_FINAL_FENCE_PAUSE, request_retire)
            } else {
                let mut encoder =
                    UrFragmentEncoder::for_signing_round_request(&request, 80).unwrap();
                let fragment = encoder.next_fragment().unwrap();
                arm_cleanup_pause(&INTAKE_RECEIVE_PAUSE);
                let scan_handle = scan.scan;
                let worker =
                    std::thread::spawn(move || scan_frame(scan_handle, &fragment).map(|_| ()));
                wait_for_cleanup_pause(&INTAKE_RECEIVE_PAUSE);
                let request_retire = {
                    let session = crate::OWNER.get().unwrap().lock().unwrap();
                    let SessionState::Round(round) = &session.state else {
                        panic!("receiving successor")
                    };
                    let RoundSession::Staging(staging) = round.as_ref() else {
                        panic!("receiving successor")
                    };
                    RoundRequestRetireToken(stage_phase_request_retire(&staging.phase))
                };
                (worker, &INTAKE_RECEIVE_PAUSE, request_retire)
            };
            let (replacement, identity, generation, origin, terminal, delivery) = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_mut().unwrap();
                let replacement = Arc::new(AcceptedLogicalPrefix {
                    prefix: Arc::clone(&accepted.accepted.prefix),
                    binding: accepted.accepted.binding,
                });
                accepted.accepted = Arc::clone(&replacement);
                (
                    replacement,
                    Arc::clone(accepted.selected_identity.as_ref().unwrap()),
                    accepted.generation,
                    accepted.origin,
                    accepted.terminal_cancel,
                    accepted.delivery,
                )
            };
            assert!(viewing_api::owner().lock().unwrap().round.worker_count() > 0);
            assert_eq!(
                if preparing {
                    conceal_request(request_retire)
                } else {
                    cancel_intake(scan.scan)
                },
                Err(VaultNativeStatus::Pending)
            );
            assert!(old_wrapper.upgrade().is_some());
            if preparing {
                assert!(old_response.upgrade().is_some());
            } else {
                assert!(old_response.upgrade().is_none());
            }
            assert!(viewing_api::owner().lock().unwrap().round.worker_count() > 0);
            release_cleanup_pause(pause);
            assert_eq!(worker.join().unwrap(), Err(VaultNativeStatus::ViewingStale));
            assert!(old_wrapper.upgrade().is_none());
            assert!(old_response.upgrade().is_none());
            {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
                assert!(
                    accepted
                        .selected_identity
                        .as_ref()
                        .is_some_and(|selected| Arc::ptr_eq(selected, &identity))
                );
                assert_eq!(accepted.generation, generation);
                assert_eq!(accepted.origin, origin);
                assert_eq!(accepted.request_retire, first.request_retire().0);
                assert_eq!(accepted.terminal_cancel, terminal);
                assert_eq!(accepted.delivery, delivery);
                assert!(viewing.round.closing.is_none());
                assert_eq!(viewing.round.worker_count(), 0);
            }
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            terminal_cancel(first.terminal_cancel()).unwrap();
        }

        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let (digest, old_wrapper, old_response, delivery) = {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("round predecessor")
                };
                let RoundSession::Responded(responded) = round.as_ref() else {
                    panic!("responded predecessor")
                };
                (
                    AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                    Arc::downgrade(&accepted.accepted),
                    Arc::downgrade(&responded.value.response),
                    accepted.delivery,
                )
            };
            let request = requests.later(digest);
            let scan = scan_begin(
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            intake_tests::feed(scan.scan, &request);
            let hidden = camera_stopped(scan.scan).unwrap().hidden;
            arm_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
            wait_for_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            let replacement = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_mut().unwrap();
                let replacement = Arc::new(AcceptedLogicalPrefix {
                    prefix: Arc::clone(&accepted.accepted.prefix),
                    binding: accepted.accepted.binding,
                });
                assert_eq!(
                    replacement.prefix.digest(),
                    accepted.accepted.prefix.digest()
                );
                assert_eq!(replacement.binding, accepted.accepted.binding);
                accepted.accepted = Arc::clone(&replacement);
                replacement
            };
            let replacement_weak = Arc::downgrade(&replacement);
            drop(replacement);
            release_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            assert_eq!(
                worker.join().unwrap().err(),
                Some(VaultNativeStatus::ViewingStale)
            );
            assert!(old_wrapper.upgrade().is_none());
            assert!(old_response.upgrade().is_none());
            {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                assert!(Arc::ptr_eq(
                    &accepted.accepted,
                    &replacement_weak.upgrade().unwrap()
                ));
                assert_eq!(accepted.delivery, delivery);
                assert!(viewing.round.closing.is_none());
            }
            terminal_cancel(first.terminal_cancel()).unwrap();
            assert!(replacement_weak.upgrade().is_none());
        }

        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let fixture = build_owned_round_tex_fixture_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                crate::selected_network(),
            )
            .unwrap();
            let stripped_child = fixture.stripped_child_pczt.clone();
            let requests = owned_dependent_rounds(
                fixture,
                selection.account_commitment,
                &stripped_child,
                0x9d,
            );
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let (digest, old_wrapper, old_response) = {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("round predecessor")
                };
                let RoundSession::Responded(responded) = round.as_ref() else {
                    panic!("responded predecessor")
                };
                (
                    AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                    Arc::downgrade(&accepted.accepted),
                    Arc::downgrade(&responded.value.response),
                )
            };
            let request = requests.later(digest);
            let scan = scan_begin(
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            intake_tests::feed(scan.scan, &request);
            let hidden = camera_stopped(scan.scan).unwrap().hidden;
            arm_cleanup_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
            let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
            wait_for_cleanup_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(ref round)
                    if matches!(round.as_ref(), RoundSession::Staging(staging)
                        if matches!(staging.phase, RoundStagePhase::Closing(_)))
            ));
            let (
                replacement,
                replacement_identity,
                replacement_generation,
                replacement_origin,
                replacement_request_retire,
                replacement_terminal_cancel,
                replacement_delivery,
            ) = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_mut().unwrap();
                let replacement = Arc::new(AcceptedLogicalPrefix {
                    prefix: Arc::clone(&accepted.accepted.prefix),
                    binding: accepted.accepted.binding,
                });
                accepted.accepted = Arc::clone(&replacement);
                (
                    replacement,
                    Arc::clone(accepted.selected_identity.as_ref().unwrap()),
                    accepted.generation,
                    accepted.origin,
                    accepted.request_retire,
                    accepted.terminal_cancel,
                    accepted.delivery,
                )
            };
            release_cleanup_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
            assert_eq!(
                worker.join().unwrap().err(),
                Some(VaultNativeStatus::BindingMismatch)
            );
            assert!(old_wrapper.upgrade().is_none());
            assert!(old_response.upgrade().is_none());
            {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
                assert!(
                    accepted
                        .selected_identity
                        .as_ref()
                        .is_some_and(|identity| { Arc::ptr_eq(identity, &replacement_identity) })
                );
                assert_eq!(accepted.generation, replacement_generation);
                assert_eq!(accepted.origin, replacement_origin);
                assert_eq!(accepted.request_retire, replacement_request_retire);
                assert_eq!(accepted.terminal_cancel, replacement_terminal_cancel);
                assert_eq!(accepted.delivery, replacement_delivery);
                assert!(viewing.round.closing.is_none());
                assert_eq!(viewing.round.worker_count(), 0);
            }
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            terminal_cancel(first.terminal_cancel()).unwrap();
            drop(replacement);
            drop(replacement_identity);
        }

        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let mut prior = exact_predecessor_snapshot();
            let request = requests.later(AcceptedPrefixDigest::new(prior.accepted.prefix.digest()));
            let second = prepare_next_request_through_intake(&request);
            assert_eq!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .delivery,
                RoundDeliveryState::ContinuationEligible
            );
            prior.delivery = RoundDeliveryState::ContinuationEligible;
            let snapshot = review(second.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let review_handle = second.review();
            let request_retire = second.request_retire();
            arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
            let worker = std::thread::spawn(move || approve(review_handle, binding));
            wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                viewing.round.accepted.as_mut().unwrap().origin =
                    viewing_api::SelectedOrigin::Passphrase;
            }
            release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
            assert_eq!(
                worker.join().unwrap().err(),
                Some(VaultNativeStatus::ViewingStale)
            );
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .as_mut()
                .unwrap()
                .origin = prior.origin;
            assert_exact_accepted_owner(&prior);
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            assert_eq!(
                conceal_request(request_retire),
                Err(VaultNativeStatus::InvalidHandle)
            );
            terminal_cancel(first.terminal_cancel()).unwrap();
            drop(prior);
        }

        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let mut prior = exact_predecessor_snapshot();
            let request = requests.later(AcceptedPrefixDigest::new(prior.accepted.prefix.digest()));
            let second = prepare_next_request_through_intake(&request);
            assert_eq!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .delivery,
                RoundDeliveryState::ContinuationEligible
            );
            prior.delivery = RoundDeliveryState::ContinuationEligible;
            let selected = viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .as_mut()
                .unwrap()
                .selected_identity
                .take();
            assert_eq!(
                review(second.review()).err(),
                Some(VaultNativeStatus::ViewingStale)
            );
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .as_mut()
                .unwrap()
                .selected_identity = selected;
            assert_exact_accepted_owner(&prior);
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(ref round)
                    if matches!(round.as_ref(), RoundSession::Active(ActiveRoundSession {
                        phase: ActiveRoundPhase::Reviewing(_),
                        ..
                    }))
            ));
            conceal_request(second.request_retire()).unwrap();
            assert_exact_accepted_owner(&prior);
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            assert_eq!(
                conceal_request(second.request_retire()),
                Err(VaultNativeStatus::InvalidHandle)
            );
            terminal_cancel(first.terminal_cancel()).unwrap();
            drop(prior);
        }

        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, _response) =
                publish_round_zero_predecessor(&selection, requests.round_zero.clone());
            let mut prior = exact_predecessor_snapshot();
            let request = requests.later(AcceptedPrefixDigest::new(prior.accepted.prefix.digest()));
            let second = prepare_next_request_through_intake(&request);
            assert_eq!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .delivery,
                RoundDeliveryState::ContinuationEligible
            );
            prior.delivery = RoundDeliveryState::ContinuationEligible;
            let snapshot = review(second.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let approved = approve(second.review(), binding).unwrap();
            arm_signing_pause();
            let payload = selection.payload.to_vec();
            let worker = std::thread::spawn(move || finish(approved.lease, &payload));
            wait_for_signing_pause();
            let generation = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let generation = viewing.generation;
                viewing.generation = generation.wrapping_add(1);
                generation
            };
            release_signing_pause();
            assert_eq!(
                worker.join().unwrap().err(),
                Some(VaultNativeStatus::ViewingStale)
            );
            viewing_api::owner().lock().unwrap().generation = generation;
            assert_exact_accepted_owner(&prior);
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            assert_eq!(
                conceal_request(second.request_retire()),
                Err(VaultNativeStatus::InvalidHandle)
            );
            terminal_cancel(first.terminal_cancel()).unwrap();
            drop(prior);
        }
    }

    #[test]
    fn next_request_independent_requests_complete_as_two_native_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let first_review = review(first.review()).unwrap();
        let first_binding = first_review.review_binding();
        drop(first_review);
        let first_response = finish(
            approve(first.review(), first_binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let expected_prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert_eq!(accepted.accepted.binding.request.round_index, 0);
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
        };
        let second_request = requests.later(expected_prefix);
        let second = prepare_next_request_through_intake(&second_request);
        assert!(redisplay(first_response).is_err());
        assert_eq!(second.terminal_cancel(), first.terminal_cancel());
        assert_ne!(second.review(), first.review());
        assert_ne!(second.request_retire(), first.request_retire());
        let second_review = review(second.review()).unwrap();
        assert!(second_review.verified_intermediates().is_empty());
        let second_binding = second_review.review_binding();
        drop(second_review);
        let second_response = finish(
            approve(second.review(), second_binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        {
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round owner")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("responded phase")
            };
            let [child] = responded.value.response.response.response().children() else {
                panic!("one second-round child")
            };
            let compact = responded.value.response.response.response();
            assert_eq!(compact.round_index(), second_request.round_index());
            assert_eq!(compact.round_digest(), second_request.round_digest());
            assert!(!child.signatures().is_empty());
        }
        assert!(redisplay(second_response).is_ok());
        terminal_cancel(second.terminal_cancel()).unwrap();
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
    }

    #[test]
    fn next_request_three_distinct_requests_advance_through_two_continuations() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_three_round_requests();
        let mut next = Some(requests.round_zero.clone());
        for round_index in 0_u32..3 {
            let request = next.take().expect("each round installs its successor");
            let begun = if round_index == 0 {
                prepare_round_zero(
                    request.clone(),
                    SpendPolicy::provisional(crate::selected_network()),
                    limits(),
                )
            } else {
                Ok(prepare_next_request_through_intake(&request))
            }
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let response = finish(
                approve(begun.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            if round_index == 2 {
                terminal_cancel(begun.terminal_cancel()).unwrap();
                assert!(
                    viewing_api::owner()
                        .lock()
                        .unwrap()
                        .round
                        .accepted
                        .is_none()
                );
            } else {
                let prefix = {
                    let viewing = viewing_api::owner().lock().unwrap();
                    let accepted = viewing.round.accepted.as_ref().unwrap();
                    assert_eq!(accepted.accepted.binding.request.round_index, round_index);
                    AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
                };
                next = Some(requests.later(round_index + 1, prefix));
                assert!(redisplay(response).is_ok());
            }
        }
    }

    #[test]
    fn next_request_nfkd_hidden_selection_completes_distinct_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        let requests = nfkd_hidden_two_round_requests(&selection);
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let first_review = review(first.review()).unwrap();
        let first_binding = first_review.review_binding();
        drop(first_review);
        let first_response = finish(
            approve(first.review(), first_binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let expected_prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert_eq!(accepted.origin, viewing_api::SelectedOrigin::Passphrase);
            assert_eq!(accepted.generation, selection.generation);
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
        };
        let second_request = requests.later(expected_prefix);
        let second = prepare_next_request_through_intake(&second_request);
        assert!(redisplay(first_response).is_err());
        assert_eq!(second.terminal_cancel(), first.terminal_cancel());
        let second_review = review(second.review()).unwrap();
        let second_binding = second_review.review_binding();
        drop(second_review);
        let second_response = finish(
            approve(second.review(), second_binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert!(redisplay(second_response).is_ok());
        terminal_cancel(second.terminal_cancel()).unwrap();
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
    }

    #[test]
    fn published_successor_remains_counted_until_finish_releases_its_worker() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let begun = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review_snapshot = review(begun.review()).unwrap();
        let binding = review_snapshot.review_binding();
        drop(review_snapshot);
        let lease = approve(begun.review(), binding).unwrap().lease;
        let payload = selection.payload.to_vec();
        arm_cleanup_pause(&FINISH_PUBLICATION_PAUSE);
        let worker = std::thread::spawn(move || finish(lease, &payload));
        wait_for_cleanup_pause(&FINISH_PUBLICATION_PAUSE);

        let prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            Arc::downgrade(&viewing.round.accepted.as_ref().unwrap().accepted)
        };
        assert!(prefix.upgrade().is_some());
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::Pending)
        );
        assert!(prefix.upgrade().is_none());
        release_cleanup_pause(&FINISH_PUBLICATION_PAUSE);
        let _response = worker.join().unwrap().unwrap();
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn next_request_successor_swap_counts_old_anchor_until_off_lock_drop() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review_snapshot = review(first.review()).unwrap();
        let binding = review_snapshot.review_binding();
        drop(review_snapshot);
        let first_response = finish(
            approve(first.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let (expected_prefix, old_prefix, selected_identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let next = requests.later(expected_prefix);
        let second = prepare_next_request_through_intake(&next);
        assert!(redisplay(first_response).is_err());
        let review_snapshot = review(second.review()).unwrap();
        let binding = review_snapshot.review_binding();
        drop(review_snapshot);
        let lease = approve(second.review(), binding).unwrap().lease;
        let payload = selection.payload.to_vec();
        arm_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
        let worker = std::thread::spawn(move || finish(lease, &payload));
        wait_for_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);

        assert!(old_prefix.upgrade().is_some());
        assert!(selected_identity.upgrade().is_some());
        assert_eq!(
            crate::vault_viewing_invalidate(),
            VaultNativeStatus::Pending
        );
        assert!(old_prefix.upgrade().is_some());
        release_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
        let _response = worker.join().unwrap().unwrap();
        assert!(old_prefix.upgrade().is_none());
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert!(selected_identity.upgrade().is_none());
    }

    #[test]
    fn stale_request_loss_finalizer_cannot_clear_zero_count_terminal_escalation() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let begun = prepare_round_zero(
            requests.round_zero,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review_snapshot = review(begun.review()).unwrap();
        let binding = review_snapshot.review_binding();
        drop(review_snapshot);
        let _response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;

        arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        let request_token = begun.request_retire();
        let stale = std::thread::spawn(move || conceal_request(request_token));
        wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        assert_eq!(viewing_api::owner().lock().unwrap().round.worker_count(), 0);

        arm_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        let terminal_token = begun.terminal_cancel();
        let terminal = std::thread::spawn(move || terminal_cancel(terminal_token));
        wait_for_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        assert_eq!(
            closing_identity(&viewing_api::owner().lock().unwrap())
                .unwrap()
                .intent,
            ClosingIntent::Terminal
        );
        release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        assert_eq!(stale.join().unwrap(), Err(VaultNativeStatus::Pending));
        release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        terminal.join().unwrap().unwrap();
    }

    #[test]
    fn next_request_failed_successor_guard_preserves_prior_and_escalation() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(first.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(first.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        let (expected_prefix, prior, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let next = requests.later(expected_prefix);
        let second = prepare_next_request_through_intake(&next);
        assert!(redisplay(response).is_err());
        let snapshot = review(second.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(second.review(), binding).unwrap().lease;
        arm_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        let failed = std::thread::spawn(move || finish(lease, &[]));
        wait_for_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
            assert!(Arc::ptr_eq(&accepted.accepted, &prior.upgrade().unwrap()));
            assert!(Arc::ptr_eq(
                accepted.selected_identity.as_ref().unwrap(),
                &identity.upgrade().unwrap()
            ));
            assert_eq!(
                viewing.round.closing.as_ref().unwrap().intent,
                ClosingIntent::RequestLoss
            );
        }
        arm_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        let token = second.terminal_cancel();
        let terminal = std::thread::spawn(move || terminal_cancel(token));
        wait_for_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        release_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        assert_eq!(
            failed.join().unwrap().err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        assert_eq!(
            closing_identity(&viewing_api::owner().lock().unwrap())
                .unwrap()
                .intent,
            ClosingIntent::Terminal
        );
        release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        terminal.join().unwrap().unwrap();
        assert!(prior.upgrade().is_none());
        assert!(identity.upgrade().is_some());
    }

    #[test]
    fn cleanup_preflight_failures_leave_exact_owner_and_intent_unchanged() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.round.set_worker_fault_for_test(true);
        }
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Internal)
        );
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::Internal)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.closing.is_none());
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(_)
            ));
            viewing.round.set_worker_fault_for_test(false);
            viewing.round.set_worker_count_for_test(usize::MAX);
        }
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::ResourceLimit)
        );
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::ResourceLimit)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.closing.is_none());
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(_)
            ));
            viewing.round.set_worker_count_for_test(0);
        }

        let detached = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let mut session = OWNER.get().unwrap().lock().unwrap();
            retire_for_request_loss(&mut viewing, &mut session)
                .unwrap()
                .unwrap()
        };
        drop(detached);
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(
                viewing.round.closing.as_ref().unwrap().intent,
                ClosingIntent::RequestLoss
            );
            viewing.round.set_worker_fault_for_test(true);
        }
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::Internal)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(
                viewing.round.closing.as_ref().unwrap().intent,
                ClosingIntent::RequestLoss
            );
            viewing.round.set_worker_fault_for_test(false);
        }
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn publication_preflight_faults_leave_the_signing_owner_unpublished() {
        for fault in [true, false] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let begun = prepare_round_zero(
                requests.round_zero,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let lease = approve(begun.review(), binding).unwrap().lease;
            let payload = selection.payload.to_vec();
            arm_signing_pause();
            let worker = std::thread::spawn(move || finish(lease, &payload));
            wait_for_signing_pause();
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                if fault {
                    viewing.round.set_worker_fault_for_test(true);
                } else {
                    viewing.round.set_worker_count_for_test(usize::MAX);
                }
            }
            release_signing_pause();
            assert_eq!(
                worker.join().unwrap().err(),
                Some(if fault {
                    VaultNativeStatus::Internal
                } else {
                    VaultNativeStatus::ResourceLimit
                })
            );
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                assert!(viewing.round.accepted.is_none());
                assert!(viewing.round.closing.is_none());
                assert!(matches!(
                    OWNER.get().unwrap().lock().unwrap().state,
                    SessionState::Round(ref round)
                        if matches!(round.as_ref(), RoundSession::Active(ActiveRoundSession {
                            phase: ActiveRoundPhase::Signing(_),
                            ..
                        }))
                ));
                viewing.round.set_worker_fault_for_test(false);
                viewing.round.set_worker_count_for_test(0);
            }
            conceal_request(begun.request_retire()).unwrap();
        }
    }

    #[test]
    fn untimed_round_uses_one_finite_deadline_for_the_signing_action() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let begin_remaining = begun.remaining_ms();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        let review_remaining = snapshot.remaining_ms();
        drop(snapshot);
        arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let review = begun.review();
        let approving = std::thread::spawn(move || approve(review, binding));
        wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let action_deadline = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_ref() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Approving(value) = &round.phase else {
                panic!("approving phase")
            };
            let now = Instant::now();
            assert!(value.deadline > now);
            assert!(value.deadline <= now + SESSION_TIMEOUT);
            value.deadline
        };
        release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let approved = approving.join().unwrap().unwrap();
        let approve_remaining = approved.remaining_ms;
        {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_ref() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Authorizing(value) = &round.phase else {
                panic!("authorizing phase")
            };
            assert_eq!(value.deadline, action_deadline);
        }
        arm_signing_pause();
        let payload = selection.payload.to_vec();
        let signing = std::thread::spawn(move || finish(approved.lease, &payload));
        wait_for_signing_pause();
        {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_ref() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Signing(value) = &round.phase else {
                panic!("signing phase")
            };
            assert_eq!(value.deadline, action_deadline);
        }
        release_signing_pause();
        let finished = signing.join().unwrap().unwrap();
        let finish_remaining = finished.remaining_ms;
        {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Responded(value) = round.as_ref() else {
                panic!("responded phase")
            };
            assert_eq!(value.value.deadline, action_deadline);
        }
        let display = redisplay(finished.response).unwrap();
        let display_remaining = display.remaining_ms();

        assert_eq!(begin_remaining, 0);
        assert_eq!(review_remaining, 0);
        assert!(approve_remaining > 0);
        assert!(approve_remaining <= 120_000);
        assert_eq!(finish_remaining, 0);
        assert_eq!(display_remaining, 0);
        assert_eq!(remaining_ms(Instant::now()), 0);
        assert_eq!(
            positive_remaining_ms(Instant::now()),
            Err(VaultNativeStatus::Expired)
        );
        drop(display);
        assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
    }

    #[test]
    fn atomic_time_approval_expiry_exports_no_lease() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let short_deadline = Instant::now() + Duration::from_secs(1);
        {
            let mut owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &mut owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_mut() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Reviewing(value) = &mut round.phase else {
                panic!("reviewing phase")
            };
            value.lifetime.set_deadline_for_test(short_deadline);
        }
        arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let review = begun.review();
        let worker = std::thread::spawn(move || approve(review, binding));
        wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_ref() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Approving(value) = &round.phase else {
                panic!("approving phase")
            };
            assert_eq!(value.deadline, short_deadline);
        }
        std::thread::sleep(
            short_deadline.saturating_duration_since(Instant::now()) + Duration::from_millis(10),
        );
        release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::Expired)
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
    }

    #[test]
    fn atomic_time_finish_expiry_exports_no_response() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding).unwrap().lease;
        let short_deadline = Instant::now() + Duration::from_secs(1);
        {
            let mut owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &mut owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_mut() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Authorizing(value) = &mut round.phase else {
                panic!("authorizing phase")
            };
            value.deadline = short_deadline;
            value.lifetime.set_deadline_for_test(short_deadline);
        }
        let payload = selection.payload.to_vec();
        arm_signing_pause();
        let worker = std::thread::spawn(move || finish(lease, &payload));
        wait_for_signing_pause();
        {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_ref() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Signing(value) = &round.phase else {
                panic!("signing phase")
            };
            assert_eq!(value.deadline, short_deadline);
        }
        std::thread::sleep(
            short_deadline.saturating_duration_since(Instant::now()) + Duration::from_millis(10),
        );
        release_signing_pause();
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::Expired)
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
    }

    #[test]
    fn atomic_time_redisplay_expiry_exports_no_display() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let finished = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap();
        arm_redisplay_pause();
        let response = finished.response;
        let worker = std::thread::spawn(move || redisplay(response));
        wait_for_redisplay_pause();
        {
            let mut owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &mut owner.state else {
                panic!("round owner")
            };
            let RoundSession::Responded(value) = round.as_mut() else {
                panic!("responded phase")
            };
            value.value.deadline = Instant::now();
            value.value.lifetime.set_deadline_for_test(Instant::now());
        }
        release_redisplay_pause();
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::Expired)
        );
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
    #[test]
    fn reset_cannot_destroy_live_round_owner() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::MaximumNoChange);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let reply: serde_json::Value =
            serde_json::from_slice(&crate::reset_bytes(br#"{"op":"reset"}"#)).unwrap();
        assert_eq!(reply["error"], "session_pending");
        assert!(review(begun.review()).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}
