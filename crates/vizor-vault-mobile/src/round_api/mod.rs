//! Native owner for independently reviewed signing requests.
//!
//! This module deliberately has no C ABI or global-message admission. Platform
//! activation remains separate later work.

use super::*;
use std::sync::{Arc, Weak};
use vizor_vault_core::{
    signing_round_verification::SigningRoundLimits,
    signing_round_verification::SigningRoundPoolReview,
    signing_round_verification::SigningRoundReviewBinding,
    signing_round_verification::SigningRoundVerifiedIntermediate, spend::SpendPolicy,
};
use vizor_vault_protocol::{
    AccountCommitment, NetworkId,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundDigest, SigningRoundRequest, SigningRoundRequestReassembler,
        SigningRoundRequestReceiveStatus,
    },
};
use vizor_vault_store::{
    native_operation::CompletedSigningRoundResponse, native_operation::NativeSigningRoundOperation,
    native_operation::PreparedSigningRound, native_vault::VaultProcessViewingIdentity,
};
use zeroize::Zeroizing;

#[cfg(test)]
use vizor_vault_protocol::signing_round::SigningRoundResponse;

mod carrier;
mod clock;
pub(crate) mod flow;
mod intake;
mod lifecycle;
mod prepared;
mod projection;
mod response;
mod retirement;
mod rollback;
mod signing;
mod snapshots;
#[cfg(test)]
mod test_hooks;

use lifecycle::*;
pub(crate) use lifecycle::{approval_expired, approval_wake, can_retain_display};
use projection::*;
use rollback::*;
pub use snapshots::*;
#[cfg(test)]
use test_hooks::*;
#[cfg(test)]
pub(crate) use test_hooks::{
    pause_before_lifecycle_final_fence_for_test, pause_before_lifecycle_retirement_drop_for_test,
};

/// What native's clock reads when a test does not move it.
#[cfg(test)]
pub(crate) const NOW_MS: u64 = 1_000;

pub use carrier::RoundReviewBinding;
use carrier::{
    RoundOperation, RoundPrepared, RoundReassembler, RoundReceived, RoundRequest, RoundResponse,
};
#[cfg(test)]
pub(crate) use clock::freeze_elapsed_time_for_test;
pub(crate) use clock::validate_now_ms;
pub(crate) use intake::adopt_unified_ticket_supported_locked;
pub(crate) use intake::camera_stopped_locked;
pub(super) use intake::replay_unified_first_fragment;
pub(crate) use intake::scan_begin_supported;
pub(crate) use intake::scan_frame_for_epoch;
pub use intake::{
    acknowledge_hidden, camera_stopped, cancel_intake, scan_begin, scan_frame, scan_status,
};
pub use prepared::{
    abort_prepared, commit_prepared, prepare_hidden, prepared_review, prepared_state,
};
pub use response::{
    conceal_request, mark_delivery_lost, redisplay, response_frame, terminal_cancel,
};
#[cfg(test)]
pub(super) use retirement::closing_identity;
pub(super) use retirement::{
    begin_lifecycle_retirement, preflight_lifecycle_retirement, retire_for_lifecycle,
};
pub(crate) use signing::approve_observed;
pub use signing::{approve, finish, prepare_request, review, rollback_authorization};

#[cfg(test)]
use intake::classify_staged_request;
use retirement::{finish_exact_retirement, retire_for_request_loss};
use signing::{PreparationWork, complete_preparation, complete_staged_preparation};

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
    format: vizor_vault_protocol::RequestFormat,
    family: vizor_vault_protocol::MessageKind,
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    request_digest: SigningRoundDigest,
    member_count: u32,
}
impl RoundRequestIdentity {
    fn from_request(request: &SigningRoundRequest) -> Result<Self, VaultNativeStatus> {
        Ok(Self {
            format: request.format(),
            family: vizor_vault_protocol::MessageKind::RoundRequest,
            operation_id: request.operation_id(),
            network: request.network(),
            account_commitment: request.account_commitment(),
            request_digest: request.round_digest(),
            member_count: u32::try_from(request.children().len())
                .map_err(|_| VaultNativeStatus::ResourceLimit)?,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct RoundOwnerBinding {
    experimental: crate::experimental_policy::Claim,
    request: RoundRequestIdentity,
    review: RoundReviewBinding,
}

pub(super) enum RoundSession {
    Intake(Box<RoundIntakeSession>),
    Staging(Box<RoundStagingSession>),
    Active(ActiveRoundSession),
    Responded(RoundRespondedSession),
}

pub(super) struct RoundStagingSession {
    predecessor: RoundRespondedSession,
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

struct RoundIntakeContext {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Arc<VaultProcessViewingIdentity>,
    policy: crate::branch_admission::RoundAdmission,
    limits: SigningRoundLimits,
    progress: RoundScanProgress,
}

struct RoundFramePredecessorAnchor {
    published: Weak<PublishedRequest>,
    response: Weak<RoundResponsePayload>,
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    acknowledgement: VaultNativeToken,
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
            && self.generation == predecessor.value.generation
            && self.binding == predecessor.value.binding
    }
}

struct RoundFramePublicationAnchor {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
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

fn completed_progress(previous: RoundScanProgress) -> RoundScanProgress {
    // Recovery verifies all K shards, including when the final QR supplied
    // multiple rows. A one-frame request has no prior pending event.
    let total = previous.expected.max(1);
    RoundScanProgress {
        unique: total,
        expected: total,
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
    generation: u64,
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
    Replacement,
}

pub(super) struct ActiveRoundSession {
    phase: ActiveRoundPhase,
}

enum ActiveRoundPhase {
    Preparing(RoundPreparing),
    Reviewing(Box<RoundReviewing>),
    Approving(RoundApproving),
    Authorizing(Box<RoundAuthorizing>),
    Signing(RoundSigning),
}

pub(super) struct RoundRespondedSession {
    published: Arc<PublishedRequest>,
    value: RoundResponded,
}

struct RoundPreparing {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    request: RoundRequestIdentity,
    opened_at: Instant,
    generation: u64,
    intake_scan: Option<VaultNativeToken>,
    intake_progress: RoundScanProgress,
    // The same preparing owner retains the immutable projection until native
    // decode accepts it. Existing retirement/rollback paths detach this payload.
    candidate: Option<Box<RoundPreparedCandidate>>,
}

struct RoundPreparedCandidate {
    token: VaultNativeToken,
    prepared: RoundPrepared,
    review: Arc<RoundReviewData>,
    binding: RoundOwnerBinding,
    classification: RoundRequestClassification,
    identity: Arc<VaultProcessViewingIdentity>,
    origin: viewing_api::SelectedOrigin,
    predecessor: Option<RoundFramePredecessorAnchor>,
}

// A single transient handoff receipt, never an authorization or a journal.
struct RoundCommitReceipt {
    candidate: VaultNativeToken,
    scan: VaultNativeToken,
    review: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    binding: RoundOwnerBinding,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Weak<VaultProcessViewingIdentity>,
    settled: bool,
}

struct RoundAbortReceipt {
    candidate: VaultNativeToken,
    scan: VaultNativeToken,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: Weak<VaultProcessViewingIdentity>,
    predecessor: Option<RoundFramePredecessorAnchor>,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    terminal: bool,
}

struct RoundReviewing {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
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
    deadline: u64,
    generation: u64,
    binding: RoundOwnerBinding,
}

struct RoundAuthorizing {
    handle: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    deadline: u64,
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
    deadline: u64,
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
    generation: u64,
    binding: RoundOwnerBinding,
    response: Arc<RoundResponsePayload>,
    /// The approval deadline, until the first display proves signing met it.
    undisplayed: Option<u64>,
}

struct RoundResponsePayload {
    response: RoundResponse,
    metadata: Zeroizing<Vec<u8>>,
    geometry: RoundResponseGeometry,
}

pub(super) struct PublishedRequest {
    binding: RoundOwnerBinding,
}

#[cfg(test)]
mod test_activity;

pub(super) struct PublishedRequestOwner {
    accepted: Arc<PublishedRequest>,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    delivery: RoundDeliveryState,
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
/// sessions. Retained response identity, terminal retirement and work drain
/// accounting follow the selected viewing generation in this runtime.
#[derive(Default)]
pub(super) struct RoundRuntime {
    // Retirement moves this owner out of process-wide storage.
    pub(super) accepted: Option<Box<PublishedRequestOwner>>,
    pub(super) closing: Option<ClosingRoundMarker>,
    work: RoundWorkLedger,
    clock: clock::ActionClock,
    flow: flow::RoundFlow,
    commit_receipt: Option<RoundCommitReceipt>,
    abort_receipt: Option<RoundAbortReceipt>,
}

impl RoundRuntime {
    /// Every lifecycle report carries native's sleep-inclusive clock.
    pub(super) fn observe_clock(&mut self, now_ms: u64) -> u64 {
        self.clock.observe(now_ms)
    }

    #[cfg(any(test, feature = "native-test-isolation"))]
    pub(super) fn reset_clock_for_native_test(&mut self) {
        self.clock = clock::ActionClock::default();
    }

    pub(super) fn reported_ms(&self) -> u64 {
        self.clock.reported_ms
    }

    pub(crate) fn now_ms(&self) -> u64 {
        self.clock.now()
    }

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
        // Native still waits for its answers, and time never moves back.
        self.clock = std::mem::take(&mut retired.clock);
        self.flow = std::mem::take(&mut retired.flow);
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

impl PublishedRequestOwner {
    fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.generation == viewing.selection.generation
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
        viewing.scans.round.work.acquire()?;
        Ok(Self)
    }

    fn acquire_preflighted(runtime: &mut RoundRuntime) -> Self {
        runtime.work.acquire_preflighted();
        Self
    }
}

impl Drop for RoundDrainClaim {
    fn drop(&mut self) {
        viewing_api::cleanup_lock().scans.round.work.release();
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

pub(super) struct RoundRetirement {
    session: Option<SessionState>,
    accepted: Option<Box<PublishedRequestOwner>>,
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
mod byte_budget_tests;
#[cfg(test)]
mod fixture_tests;
#[cfg(test)]
mod hwks_tests;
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
mod request_kind_budget_tests;

#[cfg(test)]
pub(crate) mod intake_tests;

#[cfg(test)]
mod tests;
