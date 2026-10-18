//! Rust-only owner for one native signing operation across ordered rounds.
//!
//! This module deliberately has no C ABI or global-message admission. Platform
//! activation remains separate later work.

use super::*;
use seal_core::{
    native_operation::{
        CompletedSigningRoundResponse, ComputedSigningPrefix, NativeSigningRoundLimits,
        NativeSigningRoundOperation, PreparedSigningRound, SigningRoundPoolReview,
        SigningRoundReviewBinding, SigningRoundVerifiedIntermediate,
    },
    native_vault::VaultProcessViewingIdentity,
    spend_v2::SpendPolicyV2,
};
use seal_protocol::{
    AccountCommitment, NetworkId,
    logical_manifest::{LogicalManifestDigest, LogicalOperationId},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundDigest, SigningRoundRequest,
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};
use std::sync::Arc;
use zeroize::Zeroizing;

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
static ACK_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> = OnceLock::new();

#[cfg(test)]
static REDISPLAY_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> = OnceLock::new();

#[cfg(test)]
static RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static RETIREMENT_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static ACK_RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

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
static APPROVE_FINAL_FENCE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static LIFECYCLE_RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

#[cfg(test)]
static INTAKE_RECEIVE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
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
fn pause_before_acknowledgement_fence_for_test() {
    let (state, wake) =
        ACK_PAUSE.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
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
    pub remaining_ms: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundResponseHandle {
    handle: [u8; HANDLE_BYTES],
    acknowledgement: [u8; HANDLE_BYTES],
}

pub struct RoundFinishResult {
    pub response: RoundResponseHandle,
    pub remaining_ms: u32,
}

pub struct RoundBegin {
    review: RoundReviewHandle,
    request_retire: RoundRequestRetireToken,
    terminal_cancel: RoundTerminalCancelToken,
    remaining_ms: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundScanHandle([u8; HANDLE_BYTES]);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundHiddenHandle([u8; HANDLE_BYTES]);

pub struct RoundScanBegin {
    pub scan: RoundScanHandle,
    pub remaining_ms: u32,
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
    pub remaining_ms: u32,
}

pub struct RoundHiddenResult {
    pub hidden: RoundHiddenHandle,
    pub remaining_ms: u32,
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
    remaining_ms: u32,
}

pub struct RoundResponseSnapshot {
    data: Option<Zeroizing<Vec<u8>>>,
    claim: Option<RoundWorkerClaim>,
    remaining_ms: u32,
}

impl RoundResponseSnapshot {
    pub fn display(&self) -> &[u8] {
        self.data.as_deref().map_or(&[], Vec::as_slice)
    }

    pub const fn remaining_ms(&self) -> u32 {
        self.remaining_ms
    }
}

impl Drop for RoundResponseSnapshot {
    fn drop(&mut self) {
        drop(self.data.take());
        drop(self.claim.take());
    }
}

impl RoundReviewSnapshot {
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
    fn from_request(request: &SigningRoundRequest) -> Result<Self, SealNativeStatus> {
        let first_ordinal = request
            .children()
            .first()
            .ok_or(SealNativeStatus::BindingMismatch)?
            .global_ordinal();
        let end_ordinal = request
            .children()
            .last()
            .ok_or(SealNativeStatus::BindingMismatch)?
            .global_ordinal()
            .checked_add(1)
            .ok_or(SealNativeStatus::ResourceLimit)?;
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
    request: RoundRequestIdentity,
    review: SigningRoundReviewBinding,
    prefix: AcceptedPrefixDigest,
    final_round: bool,
}

pub(super) enum RoundSession {
    Intake(Box<RoundIntakeSession>),
    Active(ActiveRoundSession),
    Responded(RoundRespondedSession),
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

struct RoundIntakeContext {
    scan: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Arc<VaultProcessViewingIdentity>,
    lineage: ActiveLineage,
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
    progress: RoundScanProgress,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct RoundScanProgress {
    unique: u32,
    expected: u32,
}

fn completed_progress(previous: RoundScanProgress) -> Result<RoundScanProgress, SealNativeStatus> {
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
                .ok_or(SealNativeStatus::ResourceLimit)?,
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
    generation: u64,
    preserves_eligible_prior: bool,
    progress: RoundScanProgress,
}

struct RoundIntakeDecoded {
    context: RoundIntakeContext,
    request: SigningRoundRequest,
    request_identity: RoundRequestIdentity,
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
    generation: u64,
    intake_scan: Option<[u8; HANDLE_BYTES]>,
    intake_progress: RoundScanProgress,
}

struct RoundReviewing {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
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
    generation: u64,
    binding: RoundOwnerBinding,
}

struct RoundAuthorizing {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
    generation: u64,
    binding: RoundOwnerBinding,
    operation: NativeSigningRoundOperation,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    expected_geometry: RoundResponseGeometry,
}

struct RoundSigning {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    deadline: Instant,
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
    generation: u64,
    binding: RoundOwnerBinding,
    response: Arc<RoundResponsePayload>,
}

struct RoundResponsePayload {
    response: CompletedSigningRoundResponse,
    display: Zeroizing<Vec<u8>>,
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

struct RoundWorkerClaim {
    authorization: Option<viewing_api::SelectedAuthorizationClaim>,
    identity: Option<Arc<VaultProcessViewingIdentity>>,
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
        if let Ok(mut viewing) = viewing_api::owner().lock() {
            match viewing.round_worker_claims.checked_sub(1) {
                Some(value) => viewing.round_worker_claims = value,
                None => viewing.round_worker_fault = true,
            }
        }
    }
}

fn arm_worker(
    viewing: &mut viewing_api::ViewingOwner,
    identity: Arc<VaultProcessViewingIdentity>,
    authorization: Option<viewing_api::SelectedAuthorizationClaim>,
) -> Result<RoundWorkerClaim, SealNativeStatus> {
    if viewing.round_worker_fault {
        return Err(SealNativeStatus::Internal);
    }
    viewing.round_worker_claims = viewing
        .round_worker_claims
        .checked_add(1)
        .ok_or(SealNativeStatus::ResourceLimit)?;
    Ok(RoundWorkerClaim {
        authorization,
        identity: Some(identity),
    })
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

fn deadline(opened_at: Instant) -> Result<Instant, SealNativeStatus> {
    opened_at
        .checked_add(SESSION_TIMEOUT)
        .ok_or(SealNativeStatus::ResourceLimit)
}

fn not_expired(value: Instant) -> Result<(), SealNativeStatus> {
    if Instant::now() >= value {
        Err(SealNativeStatus::Expired)
    } else {
        Ok(())
    }
}

fn expire_round_if_needed() -> Result<bool, SealNativeStatus> {
    let (retirement, expected) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let expired = match &session.state {
            SessionState::Round(round) => round.deadline() <= Instant::now(),
            _ => false,
        };
        if !expired {
            return Ok(false);
        }
        let retirement = retire_for_request_loss(&mut viewing, &mut session)?;
        let expected = viewing
            .closing_round
            .as_ref()
            .map(ClosingRoundIdentity::from);
        (retirement, expected)
    };
    drop(retirement);
    if let Some(expected) = expected
        && matches!(expected.owner, ClosingRoundOwner::Intake(_))
    {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.round_worker_claims == 0 && !viewing.round_worker_fault {
            let _ = finish_exact_retirement(&mut viewing, expected)?;
        }
    }
    Ok(true)
}

fn map_prepare(error: seal_core::native_operation::SigningRoundPrepareError) -> SealNativeStatus {
    use seal_core::native_operation::SigningRoundPrepareError;
    match error {
        SigningRoundPrepareError::ResourceLimit | SigningRoundPrepareError::Arithmetic => {
            SealNativeStatus::ResourceLimit
        }
        _ => SealNativeStatus::BindingMismatch,
    }
}

fn map_projection(
    error: seal_core::native_operation::SigningRoundProjectionError,
) -> SealNativeStatus {
    use seal_core::native_operation::SigningRoundProjectionError;
    match error {
        SigningRoundProjectionError::ResourceLimit => SealNativeStatus::ResourceLimit,
        SigningRoundProjectionError::Protocol => SealNativeStatus::ResponseLimit,
    }
}

fn map_finish(error: seal_core::native_operation::SigningRoundFinishError) -> SealNativeStatus {
    use seal_core::native_operation::SigningRoundFinishError;
    match error {
        SigningRoundFinishError::ResourceLimit => SealNativeStatus::ResourceLimit,
        SigningRoundFinishError::LeaseMismatch => SealNativeStatus::InvalidLease,
        SigningRoundFinishError::IdentityMismatch
        | SigningRoundFinishError::Revalidation
        | SigningRoundFinishError::BindingMismatch => SealNativeStatus::BindingMismatch,
        SigningRoundFinishError::Signing | SigningRoundFinishError::Protocol => {
            SealNativeStatus::SigningFailed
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
            let mut viewing = viewing_api::owner().lock().ok()?;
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
            let marker = ClosingRoundIdentity::from(viewing.closing_round.as_ref()?);
            Some((retirement, marker))
        })();
        let marker = retirement.as_ref().map(|(_, marker)| *marker);
        drop(retirement);
        drop(self.claim.take());
        #[cfg(test)]
        pause_cleanup_once_for_test(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        if let Some(marker) = marker
            && let Ok(mut viewing) = viewing_api::owner().lock()
            && finish_exact_retirement(&mut viewing, marker).unwrap_or(false)
        {}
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
                viewing.accepted_round.is_none()
                    && viewing.closing_round.is_none()
                    && !viewing_api::selection_mutation_pending(viewing)
            }
            Self::Continuation(anchor) => {
                viewing.generation == anchor.generation
                    && viewing.closing_round.is_none()
                    && !viewing_api::selection_mutation_pending(viewing)
                    && viewing_api::selected_origin(viewing) == Some(anchor.origin)
                    && viewing_api::selected_identity(viewing)
                        .is_some_and(|current| Arc::ptr_eq(&current, &anchor.selected_identity))
                    && viewing.accepted_round.as_ref().is_some_and(|current| {
                        current.generation == anchor.generation
                            && current.origin == anchor.origin
                            && current.delivery == RoundDeliveryState::ContinuationEligible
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

    fn validate_request(&self, request: RoundRequestIdentity) -> Result<(), SealNativeStatus> {
        match &self.lineage {
            ActiveLineage::RoundZero => {
                if request.round_index != 0 || request.expected_prefix.is_some() {
                    return Err(SealNativeStatus::BindingMismatch);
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
                            .ok_or(SealNativeStatus::ResourceLimit)?
                    || request.first_ordinal != prior.end_ordinal
                {
                    return Err(SealNativeStatus::BindingMismatch);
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

fn remaining_ms(deadline: Instant) -> u32 {
    u32::try_from(
        deadline
            .saturating_duration_since(Instant::now())
            .as_millis()
            .min(u128::from(u32::MAX)),
    )
    .unwrap_or(u32::MAX)
}

fn positive_remaining_ms(deadline: Instant) -> Result<u32, SealNativeStatus> {
    let remaining = remaining_ms(deadline);
    if remaining == 0 {
        Err(SealNativeStatus::Expired)
    } else {
        Ok(remaining)
    }
}

fn map_intake_transport(error: seal_protocol::Error) -> SealNativeStatus {
    use seal_protocol::Error;
    match error {
        Error::SessionTimedOut => SealNativeStatus::Expired,
        Error::PcztTooLarge(_)
        | Error::EnvelopeTooLarge(_)
        | Error::UrFragmentTooLarge(_)
        | Error::FragmentDataLimit(_)
        | Error::FragmentCountLimit(_)
        | Error::SequenceNumberLimit(_)
        | Error::ClaimedMessageLength(_)
        | Error::UniqueFragmentLimit
        | Error::IngestAttemptLimit
        | Error::CumulativeByteLimit => SealNativeStatus::ResourceLimit,
        _ => SealNativeStatus::BindingMismatch,
    }
}

struct IntakeReceiveWorker {
    scan: [u8; HANDLE_BYTES],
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
    ) -> Result<SigningRoundRequestReceiveStatus, SealNativeStatus> {
        let now = Instant::now().saturating_duration_since(self.context().opened_at);
        self.reassembler
            .as_mut()
            .expect("intake worker retains reassembler")
            .receive(fragment, now)
            .map_err(map_intake_transport)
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
        drop(self.context.take());
        drop(self.reassembler.take());
        drop(self.probe.take());
        drop(self.claim.take());
    }
}

impl Drop for IntakeReceiveWorker {
    fn drop(&mut self) {
        let retirement = if self.armed {
            (|| {
                let mut viewing = viewing_api::owner().lock().ok()?;
                let mut session = OWNER
                    .get_or_init(|| Mutex::new(SessionOwner::default()))
                    .lock()
                    .ok()?;
                let SessionState::Round(round) = &session.state else {
                    return None;
                };
                let RoundSession::Intake(intake) = round.as_ref() else {
                    return None;
                };
                let RoundIntakePhase::Receiving(receiving) = &intake.phase else {
                    return None;
                };
                if receiving.scan != self.scan {
                    return None;
                }
                retire_for_request_loss(&mut viewing, &mut session)
                    .ok()
                    .flatten()
            })()
        } else {
            None
        };
        drop(self.context.take());
        drop(self.reassembler.take());
        drop(self.probe.take());
        drop(self.claim.take());
        drop(retirement);
    }
}

/// Reserves the single native round owner for closed-codec camera intake.
pub fn scan_begin(
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
) -> Result<RoundScanBegin, SealNativeStatus> {
    let scan = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let request_retire = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let fresh_terminal = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let opened_at = Instant::now();
    let expires_at = deadline(opened_at)?;
    let viewing = viewing_api::owner()
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    if viewing.closing_round.is_some() || viewing_api::selection_mutation_pending(&viewing) {
        return Err(SealNativeStatus::Pending);
    }
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
    let origin = viewing_api::selected_origin(&viewing).ok_or(SealNativeStatus::ViewingStale)?;
    let generation = viewing.generation;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    if !matches!(session.state, SessionState::Idle) {
        return Err(SealNativeStatus::Pending);
    }
    let lineage = match viewing.accepted_round.as_ref() {
        None => ActiveLineage::RoundZero,
        Some(accepted) => {
            let selected = accepted
                .selected_identity
                .as_ref()
                .ok_or(SealNativeStatus::ViewingStale)?;
            if accepted.delivery != RoundDeliveryState::ContinuationEligible
                || accepted.generation != generation
                || accepted.origin != origin
                || !Arc::ptr_eq(selected, &identity)
            {
                return Err(SealNativeStatus::ViewingStale);
            }
            ActiveLineage::Continuation(ContinuationAnchor {
                accepted: Arc::clone(&accepted.accepted),
                selected_identity: Arc::clone(selected),
                generation,
                origin,
                terminal_cancel: accepted.terminal_cancel,
            })
        }
    };
    let terminal_cancel = lineage.terminal_cancel(fresh_terminal);
    session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
        RoundIntakeSession {
            phase: RoundIntakePhase::Collecting(RoundIntakeCollecting {
                context: RoundIntakeContext {
                    scan,
                    request_retire,
                    terminal_cancel,
                    opened_at,
                    deadline: expires_at,
                    generation,
                    origin,
                    identity,
                    lineage,
                    policy,
                    limits,
                    progress: RoundScanProgress::default(),
                },
                reassembler: SigningRoundRequestReassembler::new(),
            }),
        },
    ))));
    Ok(RoundScanBegin {
        scan: RoundScanHandle(scan),
        remaining_ms: remaining_ms(expires_at),
    })
}

pub fn scan_frame(
    scan: RoundScanHandle,
    fragment: &str,
) -> Result<RoundScanFrameResult, SealNativeStatus> {
    let (context, reassembler, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let identity =
            viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundSession::Intake(intake) = round.as_ref() else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundIntakePhase::Collecting(collecting) = &intake.phase else {
            return Err(SealNativeStatus::Pending);
        };
        if collecting.context.scan != scan.0 {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if not_expired(collecting.context.deadline).is_err() {
            let retirement = retire_for_request_loss(&mut viewing, &mut session)?;
            let expected = viewing
                .closing_round
                .as_ref()
                .map(ClosingRoundIdentity::from)
                .ok_or(SealNativeStatus::Internal)?;
            drop(session);
            drop(viewing);
            drop(retirement);
            let mut viewing = viewing_api::owner()
                .lock()
                .map_err(|_| SealNativeStatus::Internal)?;
            let _ = finish_exact_retirement(&mut viewing, expected)?;
            return Err(SealNativeStatus::Expired);
        }
        if !collecting.context.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, None)?;
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!("validated round intake")
        };
        let RoundSession::Intake(intake) = *round else {
            unreachable!("validated round intake")
        };
        let RoundIntakeSession { phase } = *intake;
        let RoundIntakePhase::Collecting(collecting) = phase else {
            unreachable!("validated collecting intake")
        };
        let receiving = RoundIntakeReceiving {
            scan: collecting.context.scan,
            request_retire: collecting.context.request_retire,
            terminal_cancel: collecting.context.terminal_cancel,
            deadline: collecting.context.deadline,
            generation: collecting.context.generation,
            preserves_eligible_prior: matches!(
                &collecting.context.lineage,
                ActiveLineage::Continuation(_)
            ),
            progress: collecting.context.progress,
        };
        session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
            RoundIntakeSession {
                phase: RoundIntakePhase::Receiving(receiving),
            },
        ))));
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
                u32::try_from(unique_fragments).map_err(|_| SealNativeStatus::ResourceLimit)?;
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
                u32::try_from(unique_fragments).map_err(|_| SealNativeStatus::ResourceLimit)?;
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
            context.validate_request(request_identity)?;
            (
                RoundScanFrameStatus::RequestReady {
                    unique_fragments: context.progress.unique,
                    expected_fragments: context.progress.expected,
                },
                RoundIntakePhase::AwaitingCameraStop(RoundIntakeDecoded {
                    context,
                    request: *request,
                    request_identity,
                }),
            )
        }
    };
    {
        let viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        not_expired(deadline)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundSession::Intake(intake) = round.as_ref() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundIntakePhase::Receiving(receiving) = &intake.phase else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if receiving.scan != scan.0
            || receiving.deadline != deadline
            || receiving.generation != viewing.generation
            || !next_phase
                .retained_context()
                .is_some_and(|context| context.is_current(&viewing))
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
            RoundIntakeSession { phase: next_phase },
        ))));
    }
    worker.finish();
    Ok(RoundScanFrameResult {
        status,
        remaining_ms: remaining_ms(deadline),
    })
}

pub fn scan_status(scan: RoundScanHandle) -> Result<RoundScanStatus, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    let SessionState::Round(round) = &session.state else {
        return Err(SealNativeStatus::InvalidHandle);
    };
    let (phase, deadline, progress) = match round.as_ref() {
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
            _ => return Err(SealNativeStatus::InvalidHandle),
        },
        RoundSession::Active(active) => match &active.phase {
            ActiveRoundPhase::Preparing(value) if value.intake_scan == Some(scan.0) => (
                RoundScanPhase::Preparing,
                value.deadline,
                value.intake_progress,
            ),
            _ => return Err(SealNativeStatus::InvalidHandle),
        },
        RoundSession::Responded(_) => return Err(SealNativeStatus::InvalidHandle),
    };
    Ok(RoundScanStatus {
        phase,
        unique_fragments: progress.unique,
        expected_fragments: progress.expected,
        remaining_ms: remaining_ms(deadline),
    })
}

pub fn camera_stopped(scan: RoundScanHandle) -> Result<RoundHiddenResult, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let viewing = viewing_api::owner()
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    let SessionState::Round(round) = &session.state else {
        return Err(SealNativeStatus::InvalidHandle);
    };
    let RoundSession::Intake(intake) = round.as_ref() else {
        return Err(SealNativeStatus::InvalidHandle);
    };
    let RoundIntakePhase::AwaitingCameraStop(decoded) = &intake.phase else {
        return Err(SealNativeStatus::Pending);
    };
    if decoded.context.scan != scan.0 {
        return Err(SealNativeStatus::InvalidHandle);
    }
    not_expired(decoded.context.deadline)?;
    if !decoded.context.is_current(&viewing) {
        return Err(SealNativeStatus::ViewingStale);
    }
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::Round(round) = state else {
        unreachable!("validated round intake")
    };
    let RoundSession::Intake(intake) = *round else {
        unreachable!("validated round intake")
    };
    let RoundIntakeSession { phase } = *intake;
    let RoundIntakePhase::AwaitingCameraStop(decoded) = phase else {
        unreachable!("validated decoded intake")
    };
    let deadline = decoded.context.deadline;
    session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
        RoundIntakeSession {
            phase: RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded),
        },
    ))));
    Ok(RoundHiddenResult {
        hidden: RoundHiddenHandle(scan.0),
        remaining_ms: remaining_ms(deadline),
    })
}

pub fn acknowledge_hidden(hidden: RoundHiddenHandle) -> Result<RoundBegin, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let handle = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let (decoded, claim, prior) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let identity =
            viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundSession::Intake(intake) = round.as_ref() else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = &intake.phase else {
            return Err(SealNativeStatus::Pending);
        };
        if decoded.context.scan != hidden.0 {
            return Err(SealNativeStatus::InvalidHandle);
        }
        not_expired(decoded.context.deadline)?;
        if !decoded.context.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, None)?;
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!("validated round intake")
        };
        let RoundSession::Intake(intake) = *round else {
            unreachable!("validated round intake")
        };
        let RoundIntakeSession { phase } = *intake;
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase else {
            unreachable!("validated hidden acknowledgement")
        };
        let prior = decoded.context.prior();
        session.state = SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
            lineage: decoded.context.lineage.clone(),
            phase: ActiveRoundPhase::Preparing(RoundPreparing {
                handle,
                request_retire: decoded.context.request_retire,
                terminal_cancel: decoded.context.terminal_cancel,
                request: decoded.request_identity,
                opened_at: decoded.context.opened_at,
                deadline: decoded.context.deadline,
                generation: decoded.context.generation,
                intake_scan: Some(hidden.0),
                intake_progress: decoded.context.progress,
            }),
        })));
        (decoded, claim, prior)
    };
    let RoundIntakeDecoded {
        context,
        request,
        request_identity,
    } = decoded;
    let RoundIntakeContext {
        scan: _,
        request_retire,
        terminal_cancel,
        opened_at,
        deadline,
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
    complete_preparation(
        PreparationWork {
            request,
            policy,
            limits,
            request_identity,
            handle,
            request_retire,
            terminal_cancel,
            opened_at,
            expires_at: deadline,
            generation,
            prior,
            intake_scan: Some(hidden.0),
        },
        claim,
    )
}

pub fn cancel_intake(scan: RoundScanHandle) -> Result<(), SealNativeStatus> {
    let (retirement, fault, expected) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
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
                    _ => return Err(SealNativeStatus::InvalidHandle),
                },
                RoundSession::Active(active) => match &active.phase {
                    ActiveRoundPhase::Preparing(value) if value.intake_scan == Some(scan.0) => {
                        value.request_retire
                    }
                    _ => return Err(SealNativeStatus::InvalidHandle),
                },
                RoundSession::Responded(_) => return Err(SealNativeStatus::InvalidHandle),
            },
            SessionState::Idle => {
                let closing = viewing
                    .closing_round
                    .as_ref()
                    .ok_or(SealNativeStatus::InvalidHandle)?;
                if closing.owner != ClosingRoundOwner::Intake(scan.0)
                    || closing.intent != ClosingIntent::RequestLoss
                {
                    return Err(SealNativeStatus::InvalidHandle);
                }
                closing.request_retire
            }
            _ => return Err(SealNativeStatus::InvalidHandle),
        };
        let retirement = match viewing.closing_round.as_ref() {
            Some(closing)
                if closing.owner == ClosingRoundOwner::Intake(scan.0)
                    && closing.request_retire == request_retire
                    && closing.intent == ClosingIntent::RequestLoss =>
            {
                None
            }
            Some(_) => return Err(SealNativeStatus::InvalidHandle),
            None => retire_for_request_loss(&mut viewing, &mut session)?,
        };
        let expected = viewing
            .closing_round
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(SealNativeStatus::Internal)?;
        (retirement, viewing.round_worker_fault, expected)
    };
    drop(retirement);
    if fault {
        return Err(SealNativeStatus::Internal);
    }
    let mut viewing = viewing_api::owner()
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    if finish_exact_retirement(&mut viewing, expected)? {
        Ok(())
    } else {
        Err(SealNativeStatus::Pending)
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
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
) -> Result<RoundBegin, SealNativeStatus> {
    prepare_round(request, policy, limits, PrepareMode::RoundZero)
}

/// Reserves and prepares the exact next round from the native-owned accepted
/// prefix. The caller cannot supply or import continuation authority.
pub fn prepare_continuation(
    request: SigningRoundRequest,
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
) -> Result<RoundBegin, SealNativeStatus> {
    prepare_round(request, policy, limits, PrepareMode::Continuation)
}

fn prepare_round(
    request: SigningRoundRequest,
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
    mode: PrepareMode,
) -> Result<RoundBegin, SealNativeStatus> {
    let handle = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let request_retire = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let fresh_terminal = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let request_identity = RoundRequestIdentity::from_request(&request)?;
    let opened_at = Instant::now();
    let expires_at = deadline(opened_at)?;
    let (generation, terminal_cancel, claim, prior) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.closing_round.is_some() {
            return Err(SealNativeStatus::Pending);
        }
        if viewing_api::selection_mutation_pending(&viewing) {
            return Err(SealNativeStatus::Pending);
        }
        let identity =
            viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
        let generation = viewing.generation;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if !matches!(session.state, SessionState::Idle) {
            return Err(SealNativeStatus::Pending);
        }
        let (lineage, prior) = match mode {
            PrepareMode::RoundZero => {
                if viewing.accepted_round.is_some() {
                    return Err(SealNativeStatus::Pending);
                }
                if request_identity.round_index != 0 || request_identity.expected_prefix.is_some() {
                    return Err(SealNativeStatus::BindingMismatch);
                }
                (ActiveLineage::RoundZero, None)
            }
            PrepareMode::Continuation => {
                let accepted = viewing
                    .accepted_round
                    .as_ref()
                    .ok_or(SealNativeStatus::ViewingStale)?;
                let selected = accepted
                    .selected_identity
                    .as_ref()
                    .ok_or(SealNativeStatus::ViewingStale)?;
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
                            .ok_or(SealNativeStatus::ResourceLimit)?
                    || request_identity.first_ordinal
                        != accepted.accepted.binding.request.end_ordinal
                {
                    return Err(SealNativeStatus::BindingMismatch);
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
                )
            }
        };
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
                generation,
                intake_scan: None,
                intake_progress: RoundScanProgress::default(),
            }),
        })));
        (generation, terminal_cancel, claim, prior)
    };
    complete_preparation(
        PreparationWork {
            request,
            policy,
            limits,
            request_identity,
            handle,
            request_retire,
            terminal_cancel,
            opened_at,
            expires_at,
            generation,
            prior,
            intake_scan: None,
        },
        claim,
    )
}

struct PreparationWork {
    request: SigningRoundRequest,
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
    request_identity: RoundRequestIdentity,
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    opened_at: Instant,
    expires_at: Instant,
    generation: u64,
    prior: Option<Arc<ComputedSigningPrefix>>,
    intake_scan: Option<[u8; HANDLE_BYTES]>,
}

fn complete_preparation(
    work: PreparationWork,
    claim: RoundWorkerClaim,
) -> Result<RoundBegin, SealNativeStatus> {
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
        generation,
        prior,
        intake_scan,
    } = work;
    let identity = phase_guard.claim().identity();

    let prepared = match prior {
        Some(prior) => identity.prepare_signing_round_continuation(policy, request, prior, limits),
        None => identity.prepare_signing_round_zero(policy, request, limits),
    }
    .map_err(map_prepare);
    let prepared = prepared?;
    let projection = prepared.response_projection(400).map_err(map_projection)?;
    let geometry = RoundResponseGeometry {
        canonical_bytes: projection.canonical_bytes(),
        fragment_count: projection.fragment_count(),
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
            operation_id: request_identity.operation_id.as_bytes(),
            manifest_digest: request_identity.manifest_digest.as_bytes(),
            round_index: request_identity.round_index,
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
            total_leaving_zat: prepared.review().total_leaving_zat(),
            projected_response_canonical_bytes: projection.canonical_bytes(),
            projected_response_fragment_count: projection.fragment_count(),
            pools: prepared.review().pools(),
            verified_intermediates: prepared.review().verified_intermediates(),
        },
        prepared.member_reviews_with_hashes(),
    )?;
    let mut pools = Vec::new();
    pools
        .try_reserve_exact(prepared.review().pools().len())
        .map_err(|_| SealNativeStatus::ResourceLimit)?;
    pools.extend_from_slice(prepared.review().pools());
    let mut verified_intermediates = Vec::new();
    verified_intermediates
        .try_reserve_exact(prepared.review().verified_intermediates().len())
        .map_err(|_| SealNativeStatus::ResourceLimit)?;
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
    let binding = RoundOwnerBinding {
        request: request_identity,
        review: review.binding,
        prefix: AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
        final_round: prepared.final_round(),
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_FINAL_FENCE_PAUSE);
    let begin_remaining_ms = {
        let viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        not_expired(expires_at)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if !round.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Preparing(current) = &round.phase else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if current.handle != handle
            || current.request != request_identity
            || current.generation != generation
            || current.opened_at != opened_at
            || current.deadline != expires_at
            || current.intake_scan != intake_scan
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        round.phase = ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
            handle,
            request_retire,
            terminal_cancel,
            opened_at,
            deadline: expires_at,
            generation,
            binding,
            prepared,
            review,
        }));
        remaining_ms(expires_at)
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
        remaining_ms: begin_remaining_ms,
    })
}

pub fn review(handle: RoundReviewHandle) -> Result<RoundReviewSnapshot, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let mut viewing = viewing_api::owner()
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    let SessionState::Round(round) = &mut session.state else {
        return Err(SealNativeStatus::InvalidHandle);
    };
    let RoundSession::Active(round) = round.as_mut() else {
        return Err(SealNativeStatus::Pending);
    };
    if !round.is_current(&viewing) {
        return Err(SealNativeStatus::ViewingStale);
    }
    let ActiveRoundPhase::Reviewing(value) = &round.phase else {
        return Err(SealNativeStatus::Pending);
    };
    if value.handle != handle.0 {
        return Err(SealNativeStatus::InvalidHandle);
    }
    not_expired(value.deadline)?;
    if value.generation != viewing.generation {
        return Err(SealNativeStatus::ViewingStale);
    }
    let data = Arc::clone(&value.review);
    let remaining_ms = remaining_ms(value.deadline);
    let claim = arm_worker(&mut viewing, identity, None)?;
    Ok(RoundReviewSnapshot {
        data: Some(data),
        claim: Some(claim),
        remaining_ms,
    })
}

pub fn approve(
    handle: RoundReviewHandle,
    observed: SigningRoundReviewBinding,
) -> Result<RoundApproveResult, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let reservation = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let (prepared, marker, geometry, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let identity =
            viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(SealNativeStatus::Pending);
        };
        if !round.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Reviewing(value) = &round.phase else {
            return Err(SealNativeStatus::Pending);
        };
        if value.handle != handle.0 {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if value.binding.review != observed {
            return Err(SealNativeStatus::BindingMismatch);
        }
        not_expired(value.deadline)?;
        if value.generation != viewing.generation {
            return Err(SealNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, None)?;
        let replacement = RoundApproving {
            reservation,
            handle: value.handle,
            request_retire: value.request_retire,
            terminal_cancel: value.terminal_cancel,
            opened_at: value.opened_at,
            deadline: value.deadline,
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
                value.deadline,
                value.generation,
                value.binding,
            ),
            value.review.geometry,
            claim,
        )
    };
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Approving(reservation), claim);
    let operation = prepared.approve(observed).map_err(|error| match error {
        seal_core::native_operation::SigningRoundApprovalError::BindingMismatch => {
            SealNativeStatus::BindingMismatch
        }
        seal_core::native_operation::SigningRoundApprovalError::EntropyUnavailable => {
            SealNativeStatus::Unavailable
        }
    });
    let operation = operation?;
    let lease = *operation.lease_bytes();
    #[cfg(test)]
    pause_cleanup_once_for_test(&APPROVE_FINAL_FENCE_PAUSE);
    let remaining_ms = {
        let viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.generation != marker.5 {
            return Err(SealNativeStatus::ViewingStale);
        }
        not_expired(marker.4)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if !round.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Approving(current) = &round.phase else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if current.reservation != reservation
            || current.handle != marker.0
            || current.opened_at != marker.3
            || current.deadline != marker.4
            || current.generation != marker.5
            || current.binding != marker.6
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        let remaining_ms = positive_remaining_ms(marker.4)?;
        round.phase = ActiveRoundPhase::Authorizing(Box::new(RoundAuthorizing {
            handle: marker.0,
            request_retire: marker.1,
            terminal_cancel: marker.2,
            opened_at: marker.3,
            deadline: marker.4,
            generation: marker.5,
            binding: marker.6,
            operation,
            lease: Zeroizing::new(lease),
            expected_geometry: geometry,
        }));
        remaining_ms
    };
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundApproveResult {
        lease: RoundLease(Zeroizing::new(lease)),
        remaining_ms,
    })
}

pub(crate) fn approve_observed(
    handle: RoundReviewHandle,
    observed: &[u8; 32],
) -> Result<RoundApproveResult, SealNativeStatus> {
    let snapshot = review(handle)?;
    let binding = snapshot.review_binding();
    if binding.as_bytes() != observed {
        return Err(SealNativeStatus::BindingMismatch);
    }
    drop(snapshot);
    approve(handle, binding)
}

pub fn finish(
    lease: RoundLease,
    protected_record: &[u8],
) -> Result<RoundFinishResult, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let acknowledgement = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let (operation, marker, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let authorization =
            viewing_api::selected_authorization_claim(&viewing, viewing.generation)?;
        let identity = authorization.identity_arc();
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::InvalidLease);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(SealNativeStatus::InvalidLease);
        };
        if !round.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Authorizing(value) = &round.phase else {
            return Err(SealNativeStatus::InvalidLease);
        };
        if *value.lease != *lease.0 {
            return Err(SealNativeStatus::InvalidLease);
        }
        not_expired(value.deadline)?;
        if value.generation != viewing.generation {
            return Err(SealNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, Some(authorization))?;
        let replacement = RoundSigning {
            handle: value.handle,
            request_retire: value.request_retire,
            terminal_cancel: value.terminal_cancel,
            opened_at: value.opened_at,
            deadline: value.deadline,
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
    let fresh_identity = match authorization.passphrase() {
        Some(passphrase) => material.process_viewing_identity_with_passphrase(passphrase),
        None => material.process_viewing_identity(),
    }
    .map_err(|_| SealNativeStatus::SigningFailed)?;
    if !authorization.matches_identity(&fresh_identity)
        || !viewing_api::selected_authorization_is_current(authorization)?
    {
        return Err(SealNativeStatus::BindingMismatch);
    }
    let completed = match authorization.passphrase() {
        Some(passphrase) => {
            material.finish_signing_round_with_passphrase(operation, lease.as_bytes(), passphrase)
        }
        None => material.finish_signing_round(operation, lease.as_bytes()),
    }
    .map_err(|error| match error {
        seal_core::native_vault::VaultSigningRoundFinishError::Material(_) => {
            SealNativeStatus::SigningFailed
        }
        seal_core::native_vault::VaultSigningRoundFinishError::Round(error) => map_finish(error),
    })?;
    drop(material);
    let geometry = map_geometry(
        display::signing_round_response_geometry(completed.response())
            .map_err(|_| SealNativeStatus::ResponseLimit)?,
    );
    if geometry.canonical_bytes != marker.6.canonical_bytes
        || geometry.fragment_count != marker.6.fragment_count
    {
        return Err(SealNativeStatus::ResponseLimit);
    }
    let display = display::signing_round_response_display(completed.response())
        .map_err(|_| SealNativeStatus::ResponseLimit)?;
    let (response, prefix) = completed.into_publication_parts();
    let response = Arc::new(RoundResponsePayload {
        response,
        display,
        geometry,
    });
    let accepted = Arc::new(AcceptedLogicalPrefix {
        prefix: Arc::new(prefix),
        binding: marker.5,
    });
    #[cfg(test)]
    pause_before_publication_for_test();
    let remaining_ms = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if !authorization.is_current(&viewing) || viewing.generation != marker.4 {
            return Err(SealNativeStatus::ViewingStale);
        }
        not_expired(marker.3)?;
        let selected_identity = authorization.identity_arc();
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundSession::Active(round) = round.as_mut() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if !round.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let ActiveRoundPhase::Signing(current) = &round.phase else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if current.handle != marker.0
            || *current.lease != *lease.0
            || current.binding != marker.5
            || current.opened_at >= current.deadline
            || current.deadline != marker.3
            || current.generation != marker.4
            || current.expected_geometry != marker.6
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        RoundRetirement::preflight(&viewing)?;
        let origin = authorization.origin();
        let responded = RoundSession::Responded(RoundRespondedSession {
            published: Arc::clone(&accepted),
            value: RoundResponded {
                handle: marker.0,
                request_retire: marker.1,
                terminal_cancel: marker.2,
                acknowledgement,
                deadline: marker.3,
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
        };
        let remaining_ms = positive_remaining_ms(marker.3)?;
        let retired_session =
            std::mem::replace(&mut session.state, SessionState::Round(Box::new(responded)));
        let retired_accepted = viewing.accepted_round.replace(accepted_owner);
        let retirement = RoundRetirement::new_preflighted(
            &mut viewing,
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
    drop(fresh_identity);
    drop(lease);
    drop(payload_probe);
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundFinishResult {
        response: RoundResponseHandle {
            handle: marker.0,
            acknowledgement,
        },
        remaining_ms,
    })
}

pub fn redisplay(handle: RoundResponseHandle) -> Result<RoundResponseSnapshot, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let (response, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let accepted = viewing
            .accepted_round
            .as_ref()
            .ok_or(SealNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement {
            return Err(SealNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let identity = Arc::clone(
            accepted
                .selected_identity
                .as_ref()
                .ok_or(SealNativeStatus::ViewingStale)?,
        );
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            return Err(SealNativeStatus::Pending);
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let value = &responded.value;
        if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement {
            return Err(SealNativeStatus::InvalidHandle);
        }
        not_expired(value.deadline)?;
        if value.generation != viewing.generation
            || value.response.geometry.canonical_bytes
                != value.response.response.canonical_response().len()
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        let response = Arc::clone(&value.response);
        let claim = arm_worker(&mut viewing, identity, None)?;
        (response, claim)
    };
    let worker = RedisplayWorker::new(response, claim);
    let mut bytes = Zeroizing::new(Vec::new());
    bytes
        .try_reserve_exact(worker.response().display.len())
        .map_err(|_| SealNativeStatus::ResourceLimit)?;
    bytes.extend_from_slice(&worker.response().display);
    #[cfg(test)]
    pause_before_redisplay_fence_for_test();
    let remaining_ms = {
        let viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let accepted = viewing
            .accepted_round
            .as_ref()
            .ok_or(SealNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement {
            return Err(SealNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let current = &responded.value;
        if current.handle != handle.handle
            || current.acknowledgement != handle.acknowledgement
            || !Arc::ptr_eq(&current.response, worker.response())
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        positive_remaining_ms(current.deadline)?
    };
    let claim = worker.into_claim();
    Ok(RoundResponseSnapshot {
        data: Some(bytes),
        claim: Some(claim),
        remaining_ms,
    })
}

pub fn acknowledge(handle: RoundResponseHandle) -> Result<RoundDeliveryState, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    #[cfg(test)]
    pause_before_acknowledgement_fence_for_test();
    enum Outcome {
        Expired,
        Nonfinal,
        Final,
    }
    let (retirement, outcome) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.round_worker_claims != 0 {
            return Err(SealNativeStatus::Pending);
        }
        let generation = viewing.generation;
        let accepted = viewing
            .accepted_round
            .as_ref()
            .ok_or(SealNativeStatus::ViewingStale)?;
        if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement {
            return Err(SealNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            return Err(SealNativeStatus::Pending);
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let value = &responded.value;
        if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if value.generation != generation
            || accepted.generation != generation
            || accepted.accepted.prefix.digest() != *value.binding.prefix.as_bytes()
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        RoundRetirement::preflight(&viewing)?;
        if not_expired(value.deadline).is_err() {
            let retired_session = std::mem::replace(&mut session.state, SessionState::Idle);
            let accepted = viewing
                .accepted_round
                .as_mut()
                .expect("validated accepted round");
            accepted.delivery = RoundDeliveryState::DeliveryLost;
            let retired_identity = accepted.selected_identity.take();
            let retirement = RoundRetirement::new_preflighted(
                &mut viewing,
                Some(retired_session),
                None,
                retired_identity,
            );
            (retirement, Outcome::Expired)
        } else {
            let final_round = value.binding.final_round;
            if !final_round {
                viewing
                    .accepted_round
                    .as_mut()
                    .expect("validated accepted round")
                    .delivery = RoundDeliveryState::ContinuationEligible;
            }
            let retired_session = std::mem::replace(&mut session.state, SessionState::Idle);
            let retired_prefix = final_round.then(|| viewing.accepted_round.take()).flatten();
            let retirement = RoundRetirement::new_preflighted(
                &mut viewing,
                Some(retired_session),
                retired_prefix,
                None,
            );
            (
                retirement,
                if final_round {
                    Outcome::Final
                } else {
                    Outcome::Nonfinal
                },
            )
        }
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&ACK_RETIREMENT_DROP_PAUSE);
    drop(retirement);
    match outcome {
        Outcome::Expired => Err(SealNativeStatus::Expired),
        Outcome::Nonfinal => Ok(RoundDeliveryState::ContinuationEligible),
        Outcome::Final => Ok(RoundDeliveryState::Completed),
    }
}

pub fn mark_delivery_lost(
    handle: RoundResponseHandle,
) -> Result<RoundDeliveryState, SealNativeStatus> {
    let (retirement, pending) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let generation = viewing.generation;
        let worker_pending = viewing.round_worker_claims != 0;
        let accepted = viewing
            .accepted_round
            .as_ref()
            .ok_or(SealNativeStatus::ViewingStale)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            return Err(SealNativeStatus::Pending);
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(SealNativeStatus::ViewingStale);
        }
        let value = &responded.value;
        if value.handle != handle.handle || value.acknowledgement != handle.acknowledgement {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if value.generation != generation || accepted.generation != generation {
            return Err(SealNativeStatus::ViewingStale);
        }
        if !matches!(
            accepted.delivery,
            RoundDeliveryState::AwaitingExplicitAcknowledgement | RoundDeliveryState::DeliveryLost
        ) {
            return Err(SealNativeStatus::ViewingStale);
        }
        if !accepted.is_current(&viewing) {
            return Err(SealNativeStatus::ViewingStale);
        }
        if viewing.round_worker_fault {
            return Err(SealNativeStatus::Internal);
        }
        if worker_pending {
            viewing
                .accepted_round
                .as_mut()
                .expect("validated accepted round")
                .delivery = RoundDeliveryState::DeliveryLost;
            (None, true)
        } else {
            RoundRetirement::preflight(&viewing)?;
            let retired_session = std::mem::replace(&mut session.state, SessionState::Idle);
            let accepted = viewing
                .accepted_round
                .as_mut()
                .expect("validated accepted round");
            accepted.delivery = RoundDeliveryState::DeliveryLost;
            let retired_identity = accepted.selected_identity.take();
            (
                Some(RoundRetirement::new_preflighted(
                    &mut viewing,
                    Some(retired_session),
                    None,
                    retired_identity,
                )),
                false,
            )
        }
    };
    if pending {
        return Err(SealNativeStatus::Pending);
    }
    #[cfg(test)]
    pause_cleanup_once_for_test(&ACK_RETIREMENT_DROP_PAUSE);
    drop(retirement);
    Ok(RoundDeliveryState::DeliveryLost)
}

/// Conceals the exact request on background, reset, or response loss without
/// treating an already-published prefix as unaccepted. Before publication this
/// retires the request; after publication it retains the prefix as
/// `DeliveryLost` until an explicit terminal logical-operation cancel.
pub fn conceal_request(token: RoundRequestRetireToken) -> Result<(), SealNativeStatus> {
    let (retirement, fault, expected) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let live_token = match &session.state {
            SessionState::Round(round) => Some(round.request_retire()),
            SessionState::Idle => viewing
                .closing_round
                .as_ref()
                .map(|closing| closing.request_retire),
            _ => None,
        };
        if live_token != Some(token.0) {
            return Err(SealNativeStatus::InvalidHandle);
        }
        let retirement = match viewing.closing_round.as_ref() {
            Some(closing)
                if closing.request_retire == token.0
                    && closing.intent == ClosingIntent::RequestLoss =>
            {
                None
            }
            Some(closing) if closing.request_retire == token.0 => {
                return Err(SealNativeStatus::Pending);
            }
            Some(_) => return Err(SealNativeStatus::InvalidHandle),
            None => retire_for_request_loss(&mut viewing, &mut session)?,
        };
        let expected = viewing
            .closing_round
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(SealNativeStatus::Internal)?;
        (retirement, viewing.round_worker_fault, expected)
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_DROP_PAUSE);
    drop(retirement);
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_FINAL_FENCE_PAUSE);
    if fault {
        return Err(SealNativeStatus::Internal);
    }
    let mut viewing = viewing_api::owner()
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    if finish_exact_retirement(&mut viewing, expected)? {
        Ok(())
    } else {
        Err(SealNativeStatus::Pending)
    }
}

pub fn terminal_cancel(token: RoundTerminalCancelToken) -> Result<(), SealNativeStatus> {
    let (retirement, fault, expected) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let already_closing = if let Some(closing) = viewing.closing_round.as_ref() {
            if closing.terminal_cancel != token.0 {
                return Err(SealNativeStatus::InvalidHandle);
            }
            true
        } else {
            let live_token = viewing
                .accepted_round
                .as_ref()
                .map(|owner| owner.terminal_cancel)
                .or_else(|| match &session.state {
                    SessionState::Round(round) => round.terminal_cancel(),
                    _ => None,
                });
            if live_token != Some(token.0) {
                return Err(SealNativeStatus::InvalidHandle);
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
                .closing_round
                .as_ref()
                .ok_or(SealNativeStatus::Internal)?;
            if let Some(accepted) = viewing.accepted_round.as_ref()
                && (accepted.terminal_cancel != token.0 || marker.generation != accepted.generation)
            {
                return Err(SealNativeStatus::InvalidHandle);
            }
            if viewing.round_worker_fault {
                return Err(SealNativeStatus::Internal);
            }
            if marker.intent == ClosingIntent::RequestLoss && viewing.accepted_round.is_some() {
                RoundRetirement::preflight(&viewing)?;
                let accepted = viewing
                    .accepted_round
                    .take()
                    .ok_or(SealNativeStatus::Internal)?;
                retirement = Some(RoundRetirement::new_preflighted(
                    &mut viewing,
                    None,
                    Some(accepted),
                    None,
                ));
            }
            viewing
                .closing_round
                .as_mut()
                .expect("validated closing marker")
                .intent = ClosingIntent::Terminal;
        }
        let expected = viewing
            .closing_round
            .as_ref()
            .map(ClosingRoundIdentity::from)
            .ok_or(SealNativeStatus::Internal)?;
        (retirement, viewing.round_worker_fault, expected)
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_DROP_PAUSE);
    drop(retirement);
    #[cfg(test)]
    pause_cleanup_once_for_test(&RETIREMENT_FINAL_FENCE_PAUSE);
    if fault {
        return Err(SealNativeStatus::Internal);
    }
    let mut viewing = viewing_api::owner()
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    if !finish_exact_retirement(&mut viewing, expected)? {
        return Err(SealNativeStatus::Pending);
    }
    Ok(())
}

impl RoundSession {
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
            Self::Responded(_) => false,
        }
    }

    fn deadline(&self) -> Instant {
        match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.deadline,
                RoundIntakePhase::Receiving(value) => value.deadline,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => value.context.deadline,
            },
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.deadline,
                ActiveRoundPhase::Reviewing(value) => value.deadline,
                ActiveRoundPhase::Approving(value) => value.deadline,
                ActiveRoundPhase::Authorizing(value) => value.deadline,
                ActiveRoundPhase::Signing(value) => value.deadline,
            },
            Self::Responded(value) => value.value.deadline,
        }
    }
}

pub(super) struct RoundRetirement {
    session: Option<SessionState>,
    accepted: Option<AcceptedPrefixOwner>,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    payload_probe: Option<WorkerPayloadProbe>,
    counted: bool,
}

impl RoundRetirement {
    fn preflight(viewing: &viewing_api::ViewingOwner) -> Result<(), SealNativeStatus> {
        if viewing.round_worker_fault {
            return Err(SealNativeStatus::Internal);
        }
        viewing
            .round_worker_claims
            .checked_add(1)
            .ok_or(SealNativeStatus::ResourceLimit)?;
        Ok(())
    }

    fn new_preflighted(
        viewing: &mut viewing_api::ViewingOwner,
        session: Option<SessionState>,
        accepted: Option<AcceptedPrefixOwner>,
        selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    ) -> Self {
        viewing.round_worker_claims = viewing
            .round_worker_claims
            .checked_add(1)
            .expect("retirement capacity was checked under the owner lock");
        Self {
            session,
            accepted,
            selected_identity,
            payload_probe: Some(WorkerPayloadProbe::new()),
            counted: true,
        }
    }
}

impl Drop for RoundRetirement {
    fn drop(&mut self) {
        drop(self.session.take());
        drop(self.accepted.take());
        drop(self.selected_identity.take());
        drop(self.payload_probe.take());
        if self.counted
            && let Ok(mut viewing) = viewing_api::owner().lock()
        {
            match viewing.round_worker_claims.checked_sub(1) {
                Some(value) => viewing.round_worker_claims = value,
                None => viewing.round_worker_fault = true,
            }
        }
    }
}

pub(super) fn retire_for_lifecycle(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<Option<RoundRetirement>, SealNativeStatus> {
    if viewing.closing_round.is_some() {
        if viewing.round_worker_fault {
            return Err(SealNativeStatus::Internal);
        }
        let has_session = matches!(session.state, SessionState::Round(_));
        let has_accepted = viewing.accepted_round.is_some();
        if has_session || has_accepted {
            RoundRetirement::preflight(viewing)?;
        }
        let retired_session =
            has_session.then(|| std::mem::replace(&mut session.state, SessionState::Idle));
        let accepted = viewing.accepted_round.take();
        viewing
            .closing_round
            .as_mut()
            .expect("checked closing marker")
            .intent = ClosingIntent::Terminal;
        return Ok((has_session || has_accepted)
            .then(|| RoundRetirement::new_preflighted(viewing, retired_session, accepted, None)));
    }
    retire_round(
        viewing,
        session,
        ClosingIntent::Terminal,
        AcceptedRetirement::Detach,
    )
}

pub(super) fn preflight_lifecycle_retirement(
    viewing: &viewing_api::ViewingOwner,
    session: &SessionOwner,
) -> Result<(), SealNativeStatus> {
    if viewing.closing_round.is_some()
        || viewing.accepted_round.is_some()
        || matches!(session.state, SessionState::Round(_))
    {
        RoundRetirement::preflight(viewing)?;
    } else if viewing.round_worker_fault {
        return Err(SealNativeStatus::Internal);
    }
    Ok(())
}

#[derive(Clone, Copy)]
enum AcceptedRetirement {
    PreserveEligible,
    RetainAsLost,
    Detach,
}

fn retire_for_request_loss(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<Option<RoundRetirement>, SealNativeStatus> {
    let preserve_eligible_prior = matches!(
        &session.state,
        SessionState::Round(round) if round.preserves_eligible_prior()
    );
    retire_round(
        viewing,
        session,
        ClosingIntent::RequestLoss,
        if preserve_eligible_prior {
            AcceptedRetirement::PreserveEligible
        } else {
            AcceptedRetirement::RetainAsLost
        },
    )
}

fn retire_round(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    intent: ClosingIntent,
    accepted_retirement: AcceptedRetirement,
) -> Result<Option<RoundRetirement>, SealNativeStatus> {
    let has_round =
        matches!(session.state, SessionState::Round(_)) || viewing.accepted_round.is_some();
    if !has_round {
        return Ok(None);
    }
    RoundRetirement::preflight(viewing)?;
    let (request_retire, terminal_cancel, owner) = match &session.state {
        SessionState::Round(round) => (
            round.request_retire(),
            round.terminal_cancel().ok_or(SealNativeStatus::Internal)?,
            round.owner_key(),
        ),
        _ => {
            let accepted = viewing
                .accepted_round
                .as_ref()
                .ok_or(SealNativeStatus::Internal)?;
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
            let selected_identity = viewing.accepted_round.as_mut().and_then(|accepted| {
                accepted.delivery = RoundDeliveryState::DeliveryLost;
                accepted.selected_identity.take()
            });
            (None, selected_identity)
        }
        AcceptedRetirement::Detach => (viewing.accepted_round.take(), None),
    };
    viewing.closing_round = Some(ClosingRoundMarker {
        request_retire,
        terminal_cancel,
        generation: viewing.generation,
        owner,
        intent,
    });
    Ok(Some(RoundRetirement::new_preflighted(
        viewing,
        retired_session,
        accepted,
        selected_identity,
    )))
}

pub(super) fn closing_identity(
    viewing: &viewing_api::ViewingOwner,
) -> Option<ClosingRoundIdentity> {
    viewing
        .closing_round
        .as_ref()
        .map(ClosingRoundIdentity::from)
}

pub(super) fn finish_lifecycle_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    expected: Option<ClosingRoundIdentity>,
) -> bool {
    if viewing.round_worker_claims != 0 || viewing.round_worker_fault {
        return false;
    }
    match expected {
        Some(expected) => finish_exact_retirement(viewing, expected).unwrap_or(false),
        None => viewing.closing_round.is_none(),
    }
}

fn finish_exact_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    expected: ClosingRoundIdentity,
) -> Result<bool, SealNativeStatus> {
    if viewing.round_worker_fault {
        return Err(SealNativeStatus::Internal);
    }
    let Some(current) = viewing.closing_round.as_ref() else {
        return Err(SealNativeStatus::InvalidHandle);
    };
    let actual = ClosingRoundIdentity::from(current);
    if actual.request_retire != expected.request_retire
        || actual.terminal_cancel != expected.terminal_cancel
        || actual.generation != expected.generation
        || actual.owner != expected.owner
    {
        return Err(SealNativeStatus::InvalidHandle);
    }
    if actual.intent != expected.intent {
        return Ok(false);
    }
    if viewing.round_worker_claims != 0 {
        return Ok(false);
    }
    let mut current = viewing.closing_round.take().expect("checked exact marker");
    current.request_retire.zeroize();
    current.terminal_cancel.zeroize();
    Ok(true)
}

#[cfg(test)]
mod fixture_tests;

#[cfg(test)]
pub(crate) mod intake_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use fixture_tests::{
        RetainedRoundCase, final_one_child_round, install_base_selection,
        install_empty_hidden_selection, install_nfkd_hidden_selection, nfkd_hidden_request,
        nonfinal_first_round, retained_round_fixture,
    };
    use seal_protocol::{
        PoolId, RequestId, ReviewHash, SigningRequest,
        logical_manifest::{
            LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
            LogicalSigningManifest,
        },
        signing_round::SigningRoundRequestChild,
    };
    use seal_test_host::linked_tex_fixture::{
        OwnedLinkedFixtureBuild, build_owned_linked_fixture_for_seed_and_network,
    };
    use sha2::{Digest, Sha256};

    fn limits() -> NativeSigningRoundLimits {
        NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
    }

    struct IndependentRoundPair {
        round_zero: SigningRoundRequest,
        operation_id: seal_protocol::logical_manifest::LogicalOperationId,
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
            crate::SIGNER_NETWORK,
            account,
            fixture.funding_pczt.clone(),
        )
        .unwrap();
        let child = SigningRequest::new(
            RequestId::new([operation_tag.wrapping_add(1); 32]),
            crate::SIGNER_NETWORK,
            account,
            committed_child.to_vec(),
        )
        .unwrap();
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([operation_tag; 32]),
            crate::SIGNER_NETWORK,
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

        fn later_with_request(
            &self,
            expected_prefix: AcceptedPrefixDigest,
            request: SigningRequest,
        ) -> SigningRoundRequest {
            SigningRoundRequest::later(
                self.operation_id,
                self.network,
                self.account,
                self.manifest_digest,
                1,
                expected_prefix,
                vec![SigningRoundRequestChild::new(1, request)],
            )
            .unwrap()
        }
    }

    fn independent_two_round_requests() -> IndependentRoundPair {
        let account = retained_round_fixture(RetainedRoundCase::Ordinary)
            .pairing
            .base_account
            .account_commitment;
        let requests = [0_usize, 1].map(|ordinal| {
            let fixture =
                seal_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                    &seal_test_host::fixture::SYNTHETIC_VAULT_SEED,
                    ordinal,
                    true,
                    crate::SIGNER_NETWORK,
                )
                .unwrap();
            SigningRequest::new(
                RequestId::new([0xe0 + u8::try_from(ordinal).unwrap(); 32]),
                crate::SIGNER_NETWORK,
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
            .pairing
            .base_account
            .account_commitment;
        let requests = [0_usize, 1, 2].map(|ordinal| {
            let fixture =
                seal_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                    &seal_test_host::fixture::SYNTHETIC_VAULT_SEED,
                    ordinal,
                    true,
                    crate::SIGNER_NETWORK,
                )
                .unwrap();
            SigningRequest::new(
                RequestId::new([0xd0 + u8::try_from(ordinal).unwrap(); 32]),
                crate::SIGNER_NETWORK,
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
                seal_protocol::logical_manifest::LogicalManifestChild::new(
                    0,
                    first.request_id,
                    first.request_digest,
                ),
                seal_protocol::logical_manifest::LogicalManifestChild::new(
                    1,
                    second.request_id,
                    second.request_digest,
                ),
                seal_protocol::logical_manifest::LogicalManifestChild::new(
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
            seal_protocol::logical_manifest::LogicalOperationId::new(*first.request_id.as_bytes()),
            first.network,
            first.account_commitment,
            vec![
                seal_protocol::logical_manifest::LogicalManifestChild::new(
                    0,
                    first.request_id,
                    first.request_digest,
                ),
                seal_protocol::logical_manifest::LogicalManifestChild::new(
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
        let fixture = seal_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &seed,
            1,
            true,
            crate::SIGNER_NETWORK,
        )
        .unwrap();
        let second = SigningRequest::new(
            RequestId::new([0xc9; 32]),
            crate::SIGNER_NETWORK,
            selection.account_commitment,
            fixture.signer_pczt,
        )
        .unwrap();
        independent_round_pair(first, second)
    }

    fn publish_eligible_prior(
        selection: &fixture_tests::InstalledSelection,
        requests: &IndependentRoundPair,
    ) -> (
        RoundBegin,
        AcceptedPrefixDigest,
        std::sync::Weak<AcceptedLogicalPrefix>,
        std::sync::Weak<VaultProcessViewingIdentity>,
    ) {
        let begun = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        (
            begun,
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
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
        locations: &[seal_core::spend_v2::SignatureLocationV2],
    ) -> Vec<(PoolId, u32)> {
        locations
            .iter()
            .map(|location| {
                let pool = match location.pool {
                    seal_core::spend_v2::ReviewPoolV2::Transparent => PoolId::Transparent,
                    seal_core::spend_v2::ReviewPoolV2::Sapling => PoolId::Sapling,
                    seal_core::spend_v2::ReviewPoolV2::Orchard => PoolId::Orchard,
                    seal_core::spend_v2::ReviewPoolV2::Ironwood => PoolId::Ironwood,
                };
                (pool, location.action_index)
            })
            .collect()
    }

    fn reviewed_child_hashes(payload: &[u8]) -> Vec<(u32, ReviewHash)> {
        assert!(payload.starts_with(b"SRVW\x01"));
        let count = u32::from_be_bytes(payload[5..9].try_into().unwrap()) as usize;
        let mut cursor = 9usize;
        let mut hashes = Vec::with_capacity(count);
        for _ in 0..count {
            let ordinal = u32::from_be_bytes(payload[cursor..cursor + 4].try_into().unwrap());
            cursor += 4;
            let length =
                u32::from_be_bytes(payload[cursor..cursor + 4].try_into().unwrap()) as usize;
            cursor += 4;
            let end = cursor.checked_add(length).unwrap();
            let review = &payload[cursor..end];
            // Native round validation carries the selected transparent context,
            // so these exact canonical member reviews are schema 3.
            assert!(review.starts_with(&[0x97, 0x03]));
            let mut hasher = Sha256::new();
            hasher.update(b"zcash-offline-signer/spend-review/v3\0");
            hasher.update(review);
            hashes.push((ordinal, ReviewHash::new(hasher.finalize().into())));
            cursor = end;
        }
        assert_eq!(cursor, payload.len());
        hashes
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
        reviewed_child_hashes: &[(u32, ReviewHash)],
        expected: &[seal_core::spend_v2::SignatureLocationV2],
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
                reviewed_child_hashes,
            )
            .unwrap();
        assert_eq!(child.global_ordinal(), global_ordinal);
        assert_eq!(child.response().request_id, child_request.request_id);
        assert_eq!(
            child.response().account_commitment,
            child_request.account_commitment
        );
        assert_eq!(
            child.response().request_digest,
            child_request.request_digest
        );
        let actual = child
            .response()
            .signatures
            .iter()
            .map(|signature| (signature.pool, signature.action_index))
            .collect::<Vec<_>>();
        assert_eq!(actual, protocol_signature_locations(expected));
        assert!(
            child
                .response()
                .signatures
                .iter()
                .all(|signature| signature.signature != [0; 64])
        );
    }

    struct EligiblePrior {
        accepted: Arc<AcceptedLogicalPrefix>,
        selected_identity: Arc<VaultProcessViewingIdentity>,
        digest: AcceptedPrefixDigest,
        generation: u64,
        origin: viewing_api::SelectedOrigin,
        terminal: [u8; HANDLE_BYTES],
    }

    fn eligible_prior() -> EligiblePrior {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
        assert!(viewing.closing_round.is_none());
        EligiblePrior {
            accepted: Arc::clone(&accepted.accepted),
            selected_identity: Arc::clone(accepted.selected_identity.as_ref().unwrap()),
            digest: AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            generation: accepted.generation,
            origin: accepted.origin,
            terminal: accepted.terminal_cancel,
        }
    }

    fn assert_eligible_prior_unchanged(expected: &EligiblePrior) {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        assert!(Arc::ptr_eq(&accepted.accepted, &expected.accepted));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &expected.selected_identity
        ));
        assert_eq!(
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            expected.digest
        );
        assert_eq!(accepted.generation, expected.generation);
        assert_eq!(accepted.origin, expected.origin);
        assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
        assert_eq!(accepted.terminal_cancel, expected.terminal);
        assert!(viewing.closing_round.is_none());
    }

    fn publish_owned_round_zero(
        selection: &fixture_tests::InstalledSelection,
        requests: &OwnedDependentRounds,
    ) -> (RoundBegin, EligiblePrior) {
        let request = requests.round_zero.clone();
        let begun = prepare_round_zero(
            request.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        let child_hashes = reviewed_child_hashes(snapshot.review_payload());
        let approved = reviewing_owner_binding(begun.review());
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert_response_locations(
            &request,
            approved,
            0,
            &requests.funding,
            &child_hashes,
            &requests.fixture.funding_signature_locations,
        );
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let prior = eligible_prior();
        (begun, prior)
    }

    fn run_owned_dependent_positive(
        selection: &fixture_tests::InstalledSelection,
        seed: &[u8],
        operation_tag: u8,
    ) {
        let generated =
            build_owned_linked_fixture_for_seed_and_network(seed, crate::SIGNER_NETWORK).unwrap();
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let first_review = review(first.review()).unwrap();
        assert!(first_review.verified_intermediates().is_empty());
        let first_binding = first_review.review_binding();
        let first_child_hashes = reviewed_child_hashes(first_review.review_payload());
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
            &first_child_hashes,
            &requests.fixture.funding_signature_locations,
        );
        assert_eq!(
            acknowledge(first_response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let prior = eligible_prior();
        assert_eq!(prior.accepted.binding.request.round_index, 0);
        assert_eq!(prior.generation, selection.generation);
        let second_request = requests.later(prior.digest);
        let second = prepare_continuation(
            second_request.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        assert_eq!(second.terminal_cancel().0, prior.terminal);
        assert_eligible_prior_unchanged(&prior);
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
        let second_binding = second_review.review_binding();
        let second_child_hashes = reviewed_child_hashes(second_review.review_payload());
        let second_approved = reviewing_owner_binding(second.review());
        drop(second_review);
        let second_lease = approve(second.review(), second_binding).unwrap().lease;
        assert_eligible_prior_unchanged(&prior);
        let second_response = finish(second_lease, selection.payload.as_slice())
            .unwrap()
            .response;
        assert_response_locations(
            &second_request,
            second_approved,
            1,
            &requests.child,
            &second_child_hashes,
            &requests.fixture.payment_signature_locations,
        );
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let successor = viewing.accepted_round.as_ref().unwrap();
            assert!(!Arc::ptr_eq(&successor.accepted, &prior.accepted));
            assert!(Arc::ptr_eq(
                successor.selected_identity.as_ref().unwrap(),
                &prior.selected_identity
            ));
            assert_eq!(successor.accepted.binding.request.round_index, 1);
            assert_eq!(successor.generation, prior.generation);
            assert_eq!(successor.origin, prior.origin);
            assert_eq!(successor.terminal_cancel, prior.terminal);
        }
        assert_eq!(
            acknowledge(second_response).unwrap(),
            RoundDeliveryState::Completed
        );
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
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

    fn arm_ack_pause() {
        let (state, _) = ACK_PAUSE
            .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
        *state.lock().unwrap() = SigningPauseState {
            armed: true,
            reached: false,
            released: false,
        };
    }

    fn wait_for_ack_pause() {
        let (state, wake) = ACK_PAUSE.get().unwrap();
        let mut state = state.lock().unwrap();
        while !state.reached {
            state = wake.wait(state).unwrap();
        }
    }

    fn release_ack_pause() {
        let (state, wake) = ACK_PAUSE.get().unwrap();
        state.lock().unwrap().released = true;
        wake.notify_all();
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
    fn final_round_publishes_typed_response_and_drains_on_acknowledgement() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert!(!redisplay(response).unwrap().display().is_empty());
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::Completed
        );
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        drop(viewing);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
    }

    #[test]
    fn nonfinal_ack_counts_detached_response_until_public_terminal_retry() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, weak) = publish_base_response(false);
        arm_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        let ack = std::thread::spawn(move || acknowledge(response));
        wait_for_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert!(weak.upgrade().is_some());
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Pending)
        );
        release_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert_eq!(
            ack.join().unwrap().unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        assert!(weak.upgrade().is_none());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn delivery_loss_counts_detached_response_until_public_terminal_retry() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, weak) = publish_base_response(false);
        arm_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        let lost = std::thread::spawn(move || mark_delivery_lost(response));
        wait_for_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert!(weak.upgrade().is_some());
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Pending)
        );
        release_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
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
                viewing.round_worker_fault = true;
            }
            let mut wrong = response;
            wrong.acknowledgement[0] ^= 1;
            assert_eq!(
                mark_delivery_lost(wrong),
                Err(SealNativeStatus::InvalidHandle)
            );
            assert_eq!(
                mark_delivery_lost(response),
                Err(SealNativeStatus::Internal)
            );
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                assert_eq!(
                    viewing.accepted_round.as_ref().unwrap().delivery,
                    RoundDeliveryState::AwaitingExplicitAcknowledgement
                );
                viewing.round_worker_fault = false;
            }
            if worker_pending {
                assert_eq!(mark_delivery_lost(response), Err(SealNativeStatus::Pending));
                assert_eq!(
                    viewing_api::owner()
                        .lock()
                        .unwrap()
                        .accepted_round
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
    fn final_ack_counts_session_and_prefix_until_public_invalidation_retry() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, weak) = publish_base_response(true);
        arm_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        let ack = std::thread::spawn(move || acknowledge(response));
        wait_for_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert!(weak.upgrade().is_some());
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
        release_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert_eq!(ack.join().unwrap().unwrap(), RoundDeliveryState::Completed);
        assert!(weak.upgrade().is_none());
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::InvalidHandle)
        );
    }

    #[test]
    fn acknowledgement_fault_and_wrong_capability_do_not_mutate_the_owner() {
        let _guard = crate::lock_process_owner_for_test();
        let (_begun, response, weak) = publish_base_response(true);
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.round_worker_fault = true;
        }
        assert_eq!(acknowledge(response), Err(SealNativeStatus::Internal));
        assert!(weak.upgrade().is_some());
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(_)
        ));
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(
                viewing.accepted_round.as_ref().unwrap().delivery,
                RoundDeliveryState::AwaitingExplicitAcknowledgement
            );
            viewing.round_worker_fault = false;
        }
        let mut wrong = response;
        wrong.acknowledgement[0] ^= 1;
        assert_eq!(acknowledge(wrong), Err(SealNativeStatus::InvalidHandle));
        assert!(weak.upgrade().is_some());
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::Completed
        );
        assert!(weak.upgrade().is_none());
    }

    #[test]
    fn nonfinal_ack_retains_prefix_and_blocks_legacy_signing_until_terminal_cancel() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let first = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xc9; 32]),
            first.network,
            first.account_commitment,
            first.pczt().to_vec(),
        )
        .unwrap();
        let request = nonfinal_first_round(first, &future);
        let begun = prepare_round_zero(
            request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding).unwrap().lease;
        let response = finish(lease, &selection.payload).unwrap().response;
        acknowledge(response).unwrap();
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(SealNativeStatus::InvalidHandle)
        );
        assert_eq!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .as_ref()
                .unwrap()
                .delivery,
            RoundDeliveryState::ContinuationEligible
        );
        assert!(
            !viewing_api::with_publication_fence(selection.generation, |_, current| current)
                .unwrap()
        );
        assert_eq!(
            crate::seal_vault_begin_review_scan().status,
            SealNativeStatus::ViewingStale
        );
        let address_owner = crate::seal_address_scan_begin();
        assert_eq!(address_owner.status, SealNativeStatus::Ok);
        let address =
            seal_core::derive_orchard_only_address(crate::SIGNER_NETWORK, &[1; 64], [0; 11])
                .unwrap();
        let verified = unsafe {
            crate::seal_vault_verify_address(address_owner.handle, address.as_ptr(), address.len())
        };
        assert_eq!(verified.status, SealNativeStatus::Ok);
        assert_eq!(
            crate::seal_native_cancel_handle(address_owner.handle),
            SealNativeStatus::Ok
        );
        let replacement = crate::seal_viewing_install_begin();
        assert_eq!(replacement.status, SealNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::seal_vault_viewing_install_prepare(
                    replacement.install,
                    selection.payload.as_ptr(),
                    selection.payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            crate::seal_viewing_install_commit(replacement.install),
            SealNativeStatus::Pending
        );
        assert_eq!(
            crate::seal_viewing_install_cancel(replacement.install),
            SealNativeStatus::Ok
        );
        assert!(matches!(
            viewing_api::take_selected_authorization(selection.generation, |_| ()),
            Err(SealNativeStatus::Pending)
        ));
        let address_owner = crate::seal_address_scan_begin();
        assert_eq!(address_owner.status, SealNativeStatus::Ok);
        let mut wrong_terminal = begun.terminal_cancel();
        wrong_terminal.0[0] ^= 1;
        assert_eq!(
            terminal_cancel(wrong_terminal),
            Err(SealNativeStatus::InvalidHandle)
        );
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Address(_)
        ));
        assert_eq!(
            crate::seal_native_cancel_handle(address_owner.handle),
            SealNativeStatus::Ok
        );
        assert!(viewing_api::take_selected_authorization(selection.generation, |_| ()).is_ok());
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(acknowledge(response), Err(SealNativeStatus::ViewingStale));
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn redisplay_snapshot_must_drain_before_delivery_loss_completes() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert!(!snapshot.display().is_empty());
        assert_eq!(mark_delivery_lost(response), Err(SealNativeStatus::Pending));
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Err(SealNativeStatus::Pending)
        );
        release_redisplay_pause();
        assert!(matches!(
            worker.join().unwrap(),
            Err(SealNativeStatus::ViewingStale)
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Err(SealNativeStatus::Pending)
        );
        let address = crate::seal_address_scan_begin();
        assert_eq!(address.status, SealNativeStatus::Ok);
        let mut wrong = begun.terminal_cancel();
        wrong.0[0] ^= 1;
        assert_eq!(terminal_cancel(wrong), Err(SealNativeStatus::InvalidHandle));
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .is_some()
        );
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Pending)
        );
        drop(display_snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.accepted_round.is_none());
            assert!(viewing.closing_round.is_none());
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Address(_)
        ));
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::InvalidHandle)
        );
        assert_eq!(
            crate::seal_native_cancel_handle(address.handle),
            SealNativeStatus::Ok
        );
        let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
        let retry = prepare_round_zero(
            retry.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        terminal_cancel(retry.terminal_cancel()).unwrap();
    }

    #[test]
    fn acknowledgement_rechecks_deadline_inside_the_exact_owner_fence() {
        let _guard = crate::lock_process_owner_for_test();
        let (begun, response, weak) = publish_base_response(true);
        arm_ack_pause();
        let waiter = std::thread::spawn(move || acknowledge(response));
        wait_for_ack_pause();
        {
            let mut session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &mut session.state else {
                panic!("round owner")
            };
            let RoundSession::Responded(value) = round.as_mut() else {
                panic!("responded phase")
            };
            value.value.deadline = Instant::now();
        }
        arm_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        release_ack_pause();
        wait_for_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert!(weak.upgrade().is_some());
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Pending)
        );
        release_cleanup_pause(&ACK_RETIREMENT_DROP_PAUSE);
        assert_eq!(waiter.join().unwrap(), Err(SealNativeStatus::Expired));
        assert!(weak.upgrade().is_none());
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn pending_hidden_selection_cannot_cross_round_admission() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let pending = crate::seal_passphrase_context_begin();
        assert_eq!(pending.status, SealNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::seal_passphrase_context_submit(
                    pending.context,
                    std::ptr::null(),
                    0,
                    std::ptr::null(),
                    0,
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                crate::seal_vault_passphrase_context_prepare(
                    pending.context,
                    selection.payload.as_ptr(),
                    selection.payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        assert!(matches!(
            prepare_round_zero(
                fixture.request,
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            ),
            Err(SealNativeStatus::Pending)
        ));
        assert_eq!(
            crate::seal_passphrase_context_cancel(pending.context),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn prepare_resource_limit_is_typed_and_releases_its_exact_owner() {
        reset_worker_drain_probe();
        assert_eq!(
            map_finish(seal_core::native_operation::SigningRoundFinishError::ResourceLimit),
            SealNativeStatus::ResourceLimit
        );
        assert_eq!(
            map_projection(seal_core::native_operation::SigningRoundProjectionError::ResourceLimit),
            SealNativeStatus::ResourceLimit
        );
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let tiny_review =
            NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 1, 64).unwrap();
        assert!(matches!(
            prepare_round_zero(
                fixture.request,
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                tiny_review,
            ),
            Err(SealNativeStatus::ResourceLimit)
        ));
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.closing_round.is_none());
        assert_eq!(viewing.round_worker_claims, 0);
        drop(viewing);
        assert_worker_payloads_drained_before_claim();

        let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            retry.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        assert_eq!(
            conceal_request(RoundRequestRetireToken(begun.terminal_cancel().0)),
            Err(SealNativeStatus::InvalidHandle)
        );
        assert_eq!(
            terminal_cancel(RoundTerminalCancelToken(begun.request_retire().0)),
            Err(SealNativeStatus::InvalidHandle)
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        assert_eq!(
            owner
                .dispatch(&Command::Reset {}, Instant::now())
                .unwrap_err()
                .code(),
            StableError::SessionPending.code()
        );
        drop(owner);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn final_helper_remains_a_real_round_zero_request() {
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let child = fixture.request.children()[0].request().clone();
        assert_eq!(final_one_child_round(child).round_index(), 0);
    }

    #[test]
    fn retained_base_fixtures_complete_with_exact_native_review_facts() {
        let mut cases = vec![
            RetainedRoundCase::Ordinary,
            RetainedRoundCase::SelfPayment,
            RetainedRoundCase::MaximumNoChange,
            RetainedRoundCase::OrdinaryTransparentInput,
            RetainedRoundCase::EphemeralRefundShielding,
            RetainedRoundCase::LinkedTransparentParent,
        ];
        if crate::SIGNER_NETWORK == NetworkId::Testnet {
            cases.push(RetainedRoundCase::LinkedShieldedParent);
        }
        for case in cases {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let fixture = retained_round_fixture(case);
            assert!(!fixture.label.is_empty());
            assert_eq!(fixture.network, crate::SIGNER_NETWORK);
            assert_eq!(
                fixture.pairing.base_account.account_commitment,
                selection.account_commitment
            );
            assert_eq!(
                selection.material.protected_payload().unwrap().as_slice(),
                selection.payload.as_slice()
            );
            let begun = prepare_round_zero(
                fixture.request,
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            assert!(!redisplay(response).unwrap().display().is_empty());
            acknowledge(response).unwrap();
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
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            acknowledge(response).unwrap();
        }
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_nfkd_hidden_selection();
            assert!(selection.hidden_context.is_some());
            let request = final_one_child_round(nfkd_hidden_request(&selection));
            let begun = prepare_round_zero(
                request,
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            acknowledge(response).unwrap();
        }
    }

    #[test]
    fn terminal_cancel_revokes_before_review_worker_drains() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Pending)
        );
        assert!(matches!(
            review(begun.review()),
            Err(SealNativeStatus::InvalidHandle)
        ));
        assert!(viewing_api::owner().lock().unwrap().closing_round.is_some());
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert!(viewing_api::owner().lock().unwrap().closing_round.is_none());
    }

    #[test]
    fn detached_retirement_blocks_other_cleanup_until_its_payload_drops() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        reset_worker_drain_probe();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Err(SealNativeStatus::Pending)
        );
        let mut wrong = begun.request_retire();
        wrong.0[0] ^= 1;
        assert_eq!(conceal_request(wrong), Err(SealNativeStatus::InvalidHandle));
        drop(detached);
        conceal_request(begun.request_retire()).unwrap();
        assert_worker_payloads_drained_before_claim();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        drop(review(begun.review()).unwrap());
        let detached = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let mut session = OWNER.get().unwrap().lock().unwrap();
            retire_for_lifecycle(&mut viewing, &mut session).unwrap()
        };
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
        drop(detached);
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert_worker_payloads_drained_before_claim();
    }

    #[test]
    fn public_cleanup_waits_for_detached_payload_and_cannot_clear_replacement_marker() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Err(SealNativeStatus::Pending)
        );
        let mut wrong = begun.request_retire();
        wrong.0[0] ^= 1;
        assert_eq!(conceal_request(wrong), Err(SealNativeStatus::InvalidHandle));
        release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        cleanup.join().unwrap().unwrap();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let old = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(stale.join().unwrap(), Err(SealNativeStatus::InvalidHandle));
        assert_eq!(
            conceal_request(replacement.request_retire()),
            Err(SealNativeStatus::Pending)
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Some(SealNativeStatus::InvalidInput)
        );
        assert_worker_payloads_drained_before_claim();

        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let retry = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            assert_eq!(
                conceal_request(begun.request_retire()),
                Err(SealNativeStatus::Pending)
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
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
                Err(SealNativeStatus::ViewingStale)
            ));
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            value.deadline = Instant::now();
        }
        assert!(matches!(
            review(begun.review()),
            Err(SealNativeStatus::Expired)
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
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
                Err(SealNativeStatus::InvalidLease)
            ));
            if invalidate {
                assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
            } else {
                assert_eq!(
                    conceal_request(begun.request_retire()),
                    Err(SealNativeStatus::Pending)
                );
            }
            release_signing_pause();
            assert!(matches!(
                worker.join().unwrap(),
                Err(SealNativeStatus::ViewingStale)
            ));
            assert!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .accepted_round
                    .is_none()
            );
            assert!(matches!(
                crate::OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            if invalidate {
                assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
            } else {
                conceal_request(begun.request_retire()).unwrap();
            }
        }
    }

    #[test]
    fn hidden_close_after_ack_drains_the_whole_logical_prefix() {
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let (prefix, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            (
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let context = selection.hidden_context.unwrap();
        arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close_worker = std::thread::spawn(|| crate::seal_passphrase_context_close_begin());
        wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert!(prefix.upgrade().is_some());
        assert!(identity.upgrade().is_some());
        assert_eq!(
            crate::seal_passphrase_context_close_commit(context),
            SealNativeStatus::Pending
        );
        release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close = close_worker.join().unwrap();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .is_none()
        );
        assert!(prefix.upgrade().is_none());
        assert!(identity.upgrade().is_none());
        let reopened = install_empty_hidden_selection();
        assert_ne!(reopened.generation, selection.generation);
    }

    #[test]
    fn hidden_close_retires_an_active_continuation_and_all_native_anchors() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_empty_hidden_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let (expected_prefix, prefix, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let _active = prepare_continuation(
            requests.later(expected_prefix),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let context = selection.hidden_context.unwrap();
        arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close_worker = std::thread::spawn(|| crate::seal_passphrase_context_close_begin());
        wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert!(prefix.upgrade().is_some());
        assert!(identity.upgrade().is_some());
        assert_eq!(
            crate::seal_passphrase_context_close_commit(context),
            SealNativeStatus::Pending
        );
        release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let close = close_worker.join().unwrap();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
        assert!(prefix.upgrade().is_none());
        assert!(identity.upgrade().is_none());
        let reopened = install_empty_hidden_selection();
        assert_ne!(reopened.generation, selection.generation);
    }

    #[test]
    fn full_invalidation_after_ack_drains_the_whole_logical_prefix() {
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let (prefix, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            (
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        let invalidation = std::thread::spawn(|| crate::seal_viewing_invalidate());
        wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert!(prefix.upgrade().is_some());
        assert!(identity.upgrade().is_some());
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
        release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
        assert_eq!(invalidation.join().unwrap(), SealNativeStatus::Pending);
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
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
            viewing.round_worker_fault = true;
        }
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Internal);
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, base.generation);
            assert_eq!(
                viewing_api::selected_origin(&viewing),
                Some(viewing_api::SelectedOrigin::Base)
            );
            assert!(!viewing_api::selection_mutation_pending(&viewing));
            assert!(viewing.closing_round.is_none());
            viewing.round_worker_fault = false;
        }
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);

        let hidden = install_empty_hidden_selection();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, hidden.generation);
            viewing.round_worker_fault = true;
        }
        assert_eq!(
            crate::seal_passphrase_context_close_begin().status,
            SealNativeStatus::Internal
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(viewing.generation, hidden.generation);
            assert_eq!(
                viewing_api::selected_origin(&viewing),
                Some(viewing_api::SelectedOrigin::Passphrase)
            );
            assert!(!viewing_api::selection_mutation_pending(&viewing));
            assert!(viewing.closing_round.is_none());
            viewing.round_worker_fault = false;
        }
        let close = crate::seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn full_invalidation_cannot_clear_a_marker_installed_after_payload_drop() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        let cleanup = std::thread::spawn(|| crate::seal_viewing_invalidate());
        wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        let replacement = ClosingRoundIdentity {
            request_retire: [0x31; HANDLE_BYTES],
            terminal_cancel: [0x32; HANDLE_BYTES],
            generation: viewing_api::owner().lock().unwrap().generation,
            owner: ClosingRoundOwner::Operation(
                seal_protocol::logical_manifest::LogicalOperationId::new([0x33; 32]),
            ),
            intent: ClosingIntent::Terminal,
        };
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.closing_round = Some(ClosingRoundMarker {
                request_retire: replacement.request_retire,
                terminal_cancel: replacement.terminal_cancel,
                generation: replacement.generation,
                owner: replacement.owner,
                intent: replacement.intent,
            });
        }
        release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
        assert_eq!(cleanup.join().unwrap(), SealNativeStatus::Pending);
        assert_eq!(
            closing_identity(&viewing_api::owner().lock().unwrap()),
            Some(replacement)
        );
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert!(viewing_api::owner().lock().unwrap().closing_round.is_none());
    }

    #[test]
    fn external_transparent_parent_cannot_be_deferred_to_a_later_round() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        assert_eq!(
            prepare_round_zero(
                linked_transparent_parent_split(),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
        assert_eq!(viewing.round_worker_claims, 0);
    }

    #[test]
    fn owned_transparent_dependency_completes_two_base_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        run_owned_dependent_positive(
            &selection,
            &seal_test_host::fixture::SYNTHETIC_VAULT_SEED,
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
        let base_seed = seal_test_host::fixture::SYNTHETIC_VAULT_SEED;

        let foreign_fixture =
            build_owned_linked_fixture_for_seed_and_network(&base_seed, crate::SIGNER_NETWORK)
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
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.accepted_round.is_none());
            assert!(viewing.closing_round.is_none());
        }

        let mut stripped_parent =
            build_owned_linked_fixture_for_seed_and_network(&nfkd_seed(), crate::SIGNER_NETWORK)
                .unwrap();
        stripped_parent.funding_pczt = stripped_parent.stripped_parent_pczt.clone();
        let child = stripped_parent.payment_pczt.clone();
        let stripped =
            owned_dependent_rounds(stripped_parent, selection.account_commitment, &child, 0x97);
        assert_eq!(
            prepare_round_zero(
                stripped.round_zero,
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
    }

    #[test]
    fn committed_stripped_child_cannot_be_replaced_after_round_zero() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = build_owned_linked_fixture_for_seed_and_network(
            &seal_test_host::fixture::SYNTHETIC_VAULT_SEED,
            crate::SIGNER_NETWORK,
        )
        .unwrap();
        let stripped_child = fixture.stripped_child_pczt.clone();
        let correct_child = fixture.payment_pczt.clone();
        let requests =
            owned_dependent_rounds(fixture, selection.account_commitment, &stripped_child, 0x99);
        let (first, prior) = publish_owned_round_zero(&selection, &requests);
        assert_eq!(
            prepare_continuation(
                requests.later(prior.digest),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        assert_eligible_prior_unchanged(&prior);

        let correct = SigningRequest::new(
            requests.child.request_id,
            crate::SIGNER_NETWORK,
            selection.account_commitment,
            correct_child,
        )
        .unwrap();
        assert_eq!(
            prepare_continuation(
                requests.later_with(prior.digest, correct),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        assert_eligible_prior_unchanged(&prior);
        terminal_cancel(first.terminal_cancel()).unwrap();
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
    }

    #[test]
    fn committed_correct_child_survives_alternate_failure_and_retries() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = build_owned_linked_fixture_for_seed_and_network(
            &seal_test_host::fixture::SYNTHETIC_VAULT_SEED,
            crate::SIGNER_NETWORK,
        )
        .unwrap();
        let correct_child = fixture.payment_pczt.clone();
        let alternate_child = fixture.stripped_child_pczt.clone();
        let requests =
            owned_dependent_rounds(fixture, selection.account_commitment, &correct_child, 0x9b);
        let (_first, prior) = publish_owned_round_zero(&selection, &requests);
        let alternate = SigningRequest::new(
            requests.child.request_id,
            crate::SIGNER_NETWORK,
            selection.account_commitment,
            alternate_child,
        )
        .unwrap();
        assert_eq!(
            prepare_continuation(
                requests.later_with(prior.digest, alternate),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        assert_eligible_prior_unchanged(&prior);

        let second_request = requests.later(prior.digest);
        let second = prepare_continuation(
            second_request.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        assert_eligible_prior_unchanged(&prior);
        let snapshot = review(second.review()).unwrap();
        let [intermediate] = snapshot.verified_intermediates() else {
            panic!("one owned intermediate")
        };
        assert_eq!(intermediate.parent_ordinal(), 0);
        assert_eq!(intermediate.pool(), PoolId::Transparent);
        assert_eq!(
            intermediate.value_zat(),
            requests.fixture.ephemeral_value_zat
        );
        let binding = snapshot.review_binding();
        let child_hashes = reviewed_child_hashes(snapshot.review_payload());
        let approved = reviewing_owner_binding(second.review());
        drop(snapshot);
        let lease = approve(second.review(), binding).unwrap().lease;
        assert_eligible_prior_unchanged(&prior);
        let response = finish(lease, selection.payload.as_slice())
            .unwrap()
            .response;
        assert_response_locations(
            &second_request,
            approved,
            1,
            &requests.child,
            &child_hashes,
            &requests.fixture.payment_signature_locations,
        );
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::Completed
        );
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
    }

    #[test]
    fn independent_requests_complete_as_two_native_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(first_response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let expected_prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            assert_eq!(accepted.accepted.binding.request.round_index, 0);
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
        };
        let second = prepare_continuation(
            requests.later(expected_prefix),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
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
            assert_eq!(child.global_ordinal(), 1);
        }
        assert_eq!(
            acknowledge(second_response).unwrap(),
            RoundDeliveryState::Completed
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .is_none()
        );
    }

    #[test]
    fn three_distinct_independent_requests_advance_through_two_continuations() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_three_round_requests();
        let mut next = Some(requests.round_zero.clone());
        for round_index in 0_u32..3 {
            let request = next.take().expect("each round installs its successor");
            let begun = if round_index == 0 {
                prepare_round_zero(
                    request,
                    SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                    limits(),
                )
            } else {
                prepare_continuation(
                    request,
                    SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                    limits(),
                )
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
            let delivery = acknowledge(response).unwrap();
            if round_index == 2 {
                assert_eq!(delivery, RoundDeliveryState::Completed);
                assert!(
                    viewing_api::owner()
                        .lock()
                        .unwrap()
                        .accepted_round
                        .is_none()
                );
            } else {
                assert_eq!(delivery, RoundDeliveryState::ContinuationEligible);
                let prefix = {
                    let viewing = viewing_api::owner().lock().unwrap();
                    let accepted = viewing.accepted_round.as_ref().unwrap();
                    assert_eq!(accepted.accepted.binding.request.round_index, round_index);
                    AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
                };
                next = Some(requests.later(round_index + 1, prefix));
            }
        }
    }

    #[test]
    fn nfkd_hidden_selection_completes_distinct_independent_rounds() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        let requests = nfkd_hidden_two_round_requests(&selection);
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(first_response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let expected_prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            assert_eq!(accepted.origin, viewing_api::SelectedOrigin::Passphrase);
            assert_eq!(accepted.generation, selection.generation);
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
        };
        let second = prepare_continuation(
            requests.later(expected_prefix),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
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
        assert_eq!(
            acknowledge(second_response).unwrap(),
            RoundDeliveryState::Completed
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .is_none()
        );
    }

    #[test]
    fn continuation_request_loss_preserves_the_exact_eligible_prefix() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(first_response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let (expected_prefix, accepted_weak, identity_weak) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let wrong_prefix = AcceptedPrefixDigest::new([0xa5; 32]);
        assert_eq!(
            prepare_continuation(
                requests.later(wrong_prefix),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        assert_eq!(
            prepare_continuation(
                requests.later_at(2, expected_prefix),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        let mut altered_pczt = requests.second.pczt().to_vec();
        *altered_pczt.last_mut().unwrap() ^= 1;
        let altered = SigningRequest::new(
            requests.second.request_id,
            requests.second.network,
            requests.second.account_commitment,
            altered_pczt,
        )
        .unwrap();
        assert_eq!(
            prepare_continuation(
                requests.later_with_request(expected_prefix, altered),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .err(),
            Some(SealNativeStatus::BindingMismatch)
        );
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
            assert!(Arc::ptr_eq(
                &accepted.accepted,
                &accepted_weak.upgrade().unwrap()
            ));
            assert!(Arc::ptr_eq(
                accepted.selected_identity.as_ref().unwrap(),
                &identity_weak.upgrade().unwrap()
            ));
            assert!(viewing.closing_round.is_none());
        }
        let second_request = requests.later(expected_prefix);
        let second = prepare_continuation(
            second_request.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        assert_eq!(conceal_request(second.request_retire()), Ok(()));
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
            assert!(Arc::ptr_eq(
                &accepted.accepted,
                &accepted_weak.upgrade().unwrap()
            ));
            assert!(Arc::ptr_eq(
                accepted.selected_identity.as_ref().unwrap(),
                &identity_weak.upgrade().unwrap()
            ));
            assert!(viewing.closing_round.is_none());
        }
        let retry = prepare_continuation(
            second_request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        assert_eq!(terminal_cancel(retry.terminal_cancel()), Ok(()));
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Arc::downgrade(&viewing.accepted_round.as_ref().unwrap().accepted)
        };
        assert!(prefix.upgrade().is_some());
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Pending)
        );
        assert!(prefix.upgrade().is_none());
        release_cleanup_pause(&FINISH_PUBLICATION_PAUSE);
        let _response = worker.join().unwrap().unwrap();
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn successor_swap_counts_the_real_old_anchor_until_off_lock_drop() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(first_response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let (expected_prefix, old_prefix, selected_identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let second = prepare_continuation(
            requests.later(expected_prefix),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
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
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
        assert!(old_prefix.upgrade().is_some());
        release_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
        let _response = worker.join().unwrap().unwrap();
        assert!(old_prefix.upgrade().is_none());
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert!(selected_identity.upgrade().is_none());
    }

    #[test]
    fn stale_request_loss_finalizer_cannot_clear_zero_count_terminal_escalation() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let begun = prepare_round_zero(
            requests.round_zero,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 0);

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
        assert_eq!(stale.join().unwrap(), Err(SealNativeStatus::Pending));
        release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
        terminal.join().unwrap().unwrap();
    }

    #[test]
    fn failed_continuation_guard_preserves_prior_and_cannot_clear_escalation() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let first = prepare_round_zero(
            requests.round_zero.clone(),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let (expected_prefix, prior, identity) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            )
        };
        let second = prepare_continuation(
            requests.later(expected_prefix),
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let snapshot = review(second.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(second.review(), binding).unwrap().lease;
        arm_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        let failed = std::thread::spawn(move || finish(lease, &[]));
        wait_for_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
            assert!(Arc::ptr_eq(&accepted.accepted, &prior.upgrade().unwrap()));
            assert!(Arc::ptr_eq(
                accepted.selected_identity.as_ref().unwrap(),
                &identity.upgrade().unwrap()
            ));
            assert_eq!(
                viewing.closing_round.as_ref().unwrap().intent,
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
            Some(SealNativeStatus::InvalidInput)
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
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.round_worker_fault = true;
        }
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(SealNativeStatus::Internal)
        );
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Internal)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.closing_round.is_none());
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(_)
            ));
            viewing.round_worker_fault = false;
            viewing.round_worker_claims = usize::MAX;
        }
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(SealNativeStatus::ResourceLimit)
        );
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::ResourceLimit)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.closing_round.is_none());
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(_)
            ));
            viewing.round_worker_claims = 0;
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
                viewing.closing_round.as_ref().unwrap().intent,
                ClosingIntent::RequestLoss
            );
            viewing.round_worker_fault = true;
        }
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::Internal)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(
                viewing.closing_round.as_ref().unwrap().intent,
                ClosingIntent::RequestLoss
            );
            viewing.round_worker_fault = false;
        }
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }

    #[test]
    fn continuation_escalation_and_lifecycle_preflights_preserve_real_prior() {
        for lifecycle in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, prefix, prior, identity) = publish_eligible_prior(&selection, &requests);
            let second = prepare_continuation(
                requests.later(prefix),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .unwrap();
            if lifecycle {
                for capacity in [false, true] {
                    {
                        let mut viewing = viewing_api::owner().lock().unwrap();
                        if capacity {
                            viewing.round_worker_claims = usize::MAX;
                        } else {
                            viewing.round_worker_fault = true;
                        }
                    }
                    assert_eq!(
                        crate::seal_viewing_invalidate(),
                        if capacity {
                            SealNativeStatus::ResourceLimit
                        } else {
                            SealNativeStatus::Internal
                        }
                    );
                    {
                        let mut viewing = viewing_api::owner().lock().unwrap();
                        let accepted = viewing.accepted_round.as_ref().unwrap();
                        assert!(Arc::ptr_eq(&accepted.accepted, &prior.upgrade().unwrap()));
                        assert!(Arc::ptr_eq(
                            accepted.selected_identity.as_ref().unwrap(),
                            &identity.upgrade().unwrap()
                        ));
                        assert!(viewing.closing_round.is_none());
                        assert!(matches!(
                            OWNER.get().unwrap().lock().unwrap().state,
                            SessionState::Round(_)
                        ));
                        viewing.round_worker_fault = false;
                        viewing.round_worker_claims = 0;
                    }
                }
                terminal_cancel(second.terminal_cancel()).unwrap();
                continue;
            }

            let retirement = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let mut session = OWNER.get().unwrap().lock().unwrap();
                retire_for_request_loss(&mut viewing, &mut session)
                    .unwrap()
                    .unwrap()
            };
            drop(retirement);
            let expected = closing_identity(&viewing_api::owner().lock().unwrap()).unwrap();
            assert_eq!(expected.intent, ClosingIntent::RequestLoss);
            for capacity in [false, true] {
                {
                    let mut viewing = viewing_api::owner().lock().unwrap();
                    if capacity {
                        viewing.round_worker_claims = usize::MAX;
                    } else {
                        viewing.round_worker_fault = true;
                    }
                }
                assert_eq!(
                    terminal_cancel(first.terminal_cancel()),
                    Err(if capacity {
                        SealNativeStatus::ResourceLimit
                    } else {
                        SealNativeStatus::Internal
                    })
                );
                {
                    let mut viewing = viewing_api::owner().lock().unwrap();
                    let accepted = viewing.accepted_round.as_ref().unwrap();
                    assert!(Arc::ptr_eq(&accepted.accepted, &prior.upgrade().unwrap()));
                    assert!(Arc::ptr_eq(
                        accepted.selected_identity.as_ref().unwrap(),
                        &identity.upgrade().unwrap()
                    ));
                    assert_eq!(closing_identity(&viewing).unwrap(), expected);
                    viewing.round_worker_fault = false;
                    viewing.round_worker_claims = 0;
                }
            }
            terminal_cancel(first.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn publication_preflight_faults_leave_the_signing_owner_unpublished() {
        for fault in [true, false] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let begun = prepare_round_zero(
                requests.round_zero,
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
                    viewing.round_worker_fault = true;
                } else {
                    viewing.round_worker_claims = usize::MAX;
                }
            }
            release_signing_pause();
            assert_eq!(
                worker.join().unwrap().err(),
                Some(if fault {
                    SealNativeStatus::Internal
                } else {
                    SealNativeStatus::ResourceLimit
                })
            );
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                assert!(viewing.accepted_round.is_none());
                assert!(viewing.closing_round.is_none());
                assert!(matches!(
                    OWNER.get().unwrap().lock().unwrap().state,
                    SessionState::Round(ref round)
                        if matches!(round.as_ref(), RoundSession::Active(ActiveRoundSession {
                            phase: ActiveRoundPhase::Signing(_),
                            ..
                        }))
                ));
                viewing.round_worker_fault = false;
                viewing.round_worker_claims = 0;
            }
            conceal_request(begun.request_retire()).unwrap();
        }
    }

    #[test]
    fn continuation_phase_fences_reject_stale_native_authority() {
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, prefix, prior, identity) = publish_eligible_prior(&selection, &requests);
            arm_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            let request = requests.later(prefix);
            let worker = std::thread::spawn(move || {
                prepare_continuation(
                    request,
                    SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                    limits(),
                )
            });
            wait_for_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            let (original_wrapper, replacement_wrapper) = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.accepted_round.as_mut().unwrap();
                let original = Arc::downgrade(&accepted.accepted);
                let replacement = Arc::new(AcceptedLogicalPrefix {
                    prefix: Arc::clone(&accepted.accepted.prefix),
                    binding: accepted.accepted.binding,
                });
                assert_eq!(
                    replacement.prefix.digest(),
                    accepted.accepted.prefix.digest()
                );
                let replacement_weak = Arc::downgrade(&replacement);
                accepted.accepted = replacement;
                (original, replacement_weak)
            };
            release_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            assert_eq!(
                worker.join().unwrap().err(),
                Some(SealNativeStatus::ViewingStale)
            );
            assert!(original_wrapper.upgrade().is_none());
            assert!(replacement_wrapper.upgrade().is_some());
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.accepted_round.as_ref().unwrap();
            assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
            assert!(Arc::ptr_eq(
                &accepted.accepted,
                &replacement_wrapper.upgrade().unwrap()
            ));
            drop(viewing);
            assert!(prior.upgrade().is_none());
            assert!(identity.upgrade().is_some());
            terminal_cancel(first.terminal_cancel()).unwrap();
            assert!(replacement_wrapper.upgrade().is_none());
        }
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, prefix, prior, identity) = publish_eligible_prior(&selection, &requests);
            let second = prepare_continuation(
                requests.later(prefix),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .unwrap();
            let snapshot = review(second.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
            let worker = std::thread::spawn(move || approve(second.review(), binding));
            wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
            {
                let mut viewing = viewing_api::owner().lock().unwrap();
                viewing.accepted_round.as_mut().unwrap().origin =
                    viewing_api::SelectedOrigin::Passphrase;
            }
            release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
            assert_eq!(
                worker.join().unwrap().err(),
                Some(SealNativeStatus::ViewingStale)
            );
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .as_mut()
                .unwrap()
                .origin = viewing_api::SelectedOrigin::Base;
            assert!(prior.upgrade().is_some());
            assert!(identity.upgrade().is_some());
            terminal_cancel(first.terminal_cancel()).unwrap();
        }
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, prefix, prior, identity) = publish_eligible_prior(&selection, &requests);
            let second = prepare_continuation(
                requests.later(prefix),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .unwrap();
            let selected = {
                let mut viewing = viewing_api::owner().lock().unwrap();
                viewing
                    .accepted_round
                    .as_mut()
                    .unwrap()
                    .selected_identity
                    .take()
            };
            assert_eq!(
                review(second.review()).err(),
                Some(SealNativeStatus::ViewingStale)
            );
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .as_mut()
                .unwrap()
                .selected_identity = selected;
            assert!(prior.upgrade().is_some());
            assert!(identity.upgrade().is_some());
            terminal_cancel(first.terminal_cancel()).unwrap();
        }
        {
            let _guard = crate::lock_process_owner_for_test();
            let selection = install_base_selection();
            let requests = independent_two_round_requests();
            let (first, prefix, prior, identity) = publish_eligible_prior(&selection, &requests);
            let second = prepare_continuation(
                requests.later(prefix),
                SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
                limits(),
            )
            .unwrap();
            let snapshot = review(second.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let lease = approve(second.review(), binding).unwrap().lease;
            let payload = selection.payload.to_vec();
            arm_signing_pause();
            let worker = std::thread::spawn(move || finish(lease, &payload));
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
                Some(SealNativeStatus::ViewingStale)
            );
            viewing_api::owner().lock().unwrap().generation = generation;
            assert!(prior.upgrade().is_some());
            assert!(identity.upgrade().is_some());
            terminal_cancel(first.terminal_cancel()).unwrap();
        }
    }

    #[test]
    fn atomic_time_preserves_original_deadline_across_round_transitions() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
            limits(),
        )
        .unwrap();
        let begin_remaining = begun.remaining_ms();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        let review_remaining = snapshot.remaining_ms();
        drop(snapshot);
        let original_deadline = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round owner")
            };
            let RoundSession::Active(round) = round.as_ref() else {
                panic!("active round")
            };
            let ActiveRoundPhase::Reviewing(value) = &round.phase else {
                panic!("reviewing phase")
            };
            value.deadline
        };
        arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let review = begun.review();
        let approving = std::thread::spawn(move || approve(review, binding));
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
            assert_eq!(value.deadline, original_deadline);
        }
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
            assert_eq!(value.deadline, original_deadline);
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
            assert_eq!(value.deadline, original_deadline);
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
            assert_eq!(value.value.deadline, original_deadline);
        }
        let display = redisplay(finished.response).unwrap();
        let display_remaining = display.remaining_ms();

        assert!(display_remaining > 0);
        assert!(display_remaining <= finish_remaining);
        assert!(finish_remaining <= approve_remaining);
        assert!(approve_remaining <= review_remaining);
        assert!(review_remaining <= begin_remaining);
        assert_eq!(remaining_ms(Instant::now()), 0);
        assert_eq!(
            positive_remaining_ms(Instant::now()),
            Err(SealNativeStatus::Expired)
        );
        drop(display);
        assert_eq!(
            acknowledge(finished.response).unwrap(),
            RoundDeliveryState::Completed
        );
    }

    #[test]
    fn atomic_time_approval_expiry_exports_no_lease() {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            value.deadline = short_deadline;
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
            Some(SealNativeStatus::Expired)
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .is_none()
        );
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::InvalidHandle)
        );
    }

    #[test]
    fn atomic_time_finish_expiry_exports_no_response() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
            Some(SealNativeStatus::Expired)
        );
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .accepted_round
                .is_none()
        );
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            terminal_cancel(begun.terminal_cancel()),
            Err(SealNativeStatus::InvalidHandle)
        );
    }

    #[test]
    fn atomic_time_redisplay_expiry_exports_no_display() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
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
        }
        release_redisplay_pause();
        assert_eq!(
            worker.join().unwrap().err(),
            Some(SealNativeStatus::Expired)
        );
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}
