//! Rust-only owner for one complete round-zero signing unit.
//!
//! This module deliberately has no C ABI or global-message admission. Platform
//! activation and accepted-prefix continuation are separate later work.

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
    signing_round::{AcceptedPrefixDigest, SigningRoundDigest, SigningRoundRequest},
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

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundReviewHandle([u8; HANDLE_BYTES]);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundTerminalCancelToken([u8; HANDLE_BYTES]);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundRequestRetireToken([u8; HANDLE_BYTES]);

#[derive(Debug)]
pub struct RoundLease(Zeroizing<[u8; HANDLE_BYTES]>);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoundResponseHandle {
    handle: [u8; HANDLE_BYTES],
    acknowledgement: [u8; HANDLE_BYTES],
}

pub struct RoundBegin {
    review: RoundReviewHandle,
    request_retire: RoundRequestRetireToken,
    terminal_cancel: RoundTerminalCancelToken,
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
}

impl RoundLease {
    pub fn as_bytes(&self) -> &[u8; HANDLE_BYTES] {
        &self.0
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
}

pub struct RoundResponseSnapshot {
    data: Option<Zeroizing<Vec<u8>>>,
    claim: Option<RoundWorkerClaim>,
}

impl RoundResponseSnapshot {
    pub fn display(&self) -> &[u8] {
        self.data.as_deref().map_or(&[], Vec::as_slice)
    }
}

impl Drop for RoundResponseSnapshot {
    fn drop(&mut self) {
        drop(self.data.take());
        drop(self.claim.take());
    }
}

impl RoundReviewSnapshot {
    pub fn review_payload(&self) -> &[u8] {
        &self.data.as_ref().expect("live review snapshot").payload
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
    round_digest: SigningRoundDigest,
    final_round: bool,
}

impl RoundRequestIdentity {
    fn from_request(request: &SigningRoundRequest) -> Self {
        Self {
            operation_id: request.operation_id(),
            network: request.network(),
            account_commitment: request.account_commitment(),
            manifest_digest: request.manifest_digest(),
            round_index: request.round_index(),
            round_digest: request.round_digest(),
            final_round: request
                .manifest()
                .is_some_and(|manifest| manifest.rounds().len() == 1),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct RoundOwnerBinding {
    request: RoundRequestIdentity,
    review: SigningRoundReviewBinding,
    prefix: AcceptedPrefixDigest,
    final_round: bool,
}

pub(super) struct RoundSession {
    phase: RoundPhase,
}

enum RoundPhase {
    Preparing(RoundPreparing),
    Reviewing(Box<RoundReviewing>),
    Approving(RoundApproving),
    Authorizing(Box<RoundAuthorizing>),
    Signing(RoundSigning),
    Responded(RoundResponded),
}

struct RoundPreparing {
    handle: [u8; HANDLE_BYTES],
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    request: RoundRequestIdentity,
    opened_at: Instant,
    deadline: Instant,
    generation: u64,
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
    prefix: ComputedSigningPrefix,
    binding: RoundOwnerBinding,
}

pub(super) struct AcceptedPrefixOwner {
    accepted: Arc<AcceptedLogicalPrefix>,
    generation: u64,
    selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    delivery: RoundDeliveryState,
}

pub(super) struct ClosingRoundMarker {
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    generation: u64,
    operation_id: LogicalOperationId,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ClosingRoundIdentity {
    request_retire: [u8; HANDLE_BYTES],
    terminal_cancel: [u8; HANDLE_BYTES],
    generation: u64,
    operation_id: LogicalOperationId,
}

impl From<&ClosingRoundMarker> for ClosingRoundIdentity {
    fn from(value: &ClosingRoundMarker) -> Self {
        Self {
            request_retire: value.request_retire,
            terminal_cancel: value.terminal_cancel,
            generation: value.generation,
            operation_id: value.operation_id,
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
    let retirement = {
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
        retire_for_request_loss(&mut viewing, &mut session)
    };
    drop(retirement);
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
            let exact = match (&round.phase, self.phase) {
                (RoundPhase::Preparing(value), GuardedPhase::Preparing(handle)) => {
                    value.handle == handle
                }
                (RoundPhase::Approving(value), GuardedPhase::Approving(reservation)) => {
                    value.reservation == reservation
                }
                (RoundPhase::Signing(value), GuardedPhase::Signing(handle)) => {
                    value.handle == handle
                }
                _ => false,
            };
            if !exact {
                return None;
            }
            let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
            let marker = viewing.closing_round.as_ref()?;
            Some((
                retirement,
                (
                    marker.request_retire,
                    marker.terminal_cancel,
                    marker.generation,
                    marker.operation_id,
                ),
            ))
        })();
        let marker = retirement.as_ref().map(|(_, marker)| *marker);
        drop(retirement);
        drop(self.claim.take());
        if let Some(marker) = marker
            && let Ok(mut viewing) = viewing_api::owner().lock()
            && viewing.round_worker_claims == 0
            && !viewing.round_worker_fault
            && viewing.closing_round.as_ref().is_some_and(|current| {
                current.request_retire == marker.0
                    && current.terminal_cancel == marker.1
                    && current.generation == marker.2
                    && current.operation_id == marker.3
            })
            && let Some(mut current) = viewing.closing_round.take()
        {
            current.request_retire.zeroize();
            current.terminal_cancel.zeroize();
        }
    }
}

/// Reserves and prepares one round-zero unit. This performs no authentication
/// and grants no signing or prefix-publication authority.
pub fn prepare_round_zero(
    request: SigningRoundRequest,
    policy: SpendPolicyV2,
    limits: NativeSigningRoundLimits,
) -> Result<RoundBegin, SealNativeStatus> {
    let handle = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let request_retire = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let terminal_cancel = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let request_identity = RoundRequestIdentity::from_request(&request);
    let opened_at = Instant::now();
    let expires_at = deadline(opened_at)?;
    let (generation, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.accepted_round.is_some() || viewing.closing_round.is_some() {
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
        let claim = arm_worker(&mut viewing, Arc::clone(&identity), None)?;
        session.state = SessionState::Round(Box::new(RoundSession {
            phase: RoundPhase::Preparing(RoundPreparing {
                handle,
                request_retire,
                terminal_cancel,
                request: request_identity,
                opened_at,
                deadline: expires_at,
                generation,
            }),
        }));
        (generation, claim)
    };
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Preparing(handle), claim);
    let payload_probe = WorkerPayloadProbe::new();
    let identity = phase_guard.claim().identity();

    let prepared = identity
        .prepare_signing_round_zero(policy, request, limits)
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
        final_round: request_identity.final_round,
    };
    {
        let viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.generation != generation
            || viewing.accepted_round.is_some()
            || viewing.closing_round.is_some()
            || !viewing_api::selected_identity(&viewing)
                .is_some_and(|current| Arc::ptr_eq(&current, identity))
        {
            drop(viewing);
            return Err(SealNativeStatus::ViewingStale);
        }
        not_expired(expires_at)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundPhase::Preparing(current) = &round.phase else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if current.handle != handle
            || current.request != request_identity
            || current.generation != generation
            || current.opened_at != opened_at
            || current.deadline != expires_at
        {
            return Err(SealNativeStatus::ViewingStale);
        }
        round.phase = RoundPhase::Reviewing(Box::new(RoundReviewing {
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
    }
    drop(payload_probe);
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundBegin {
        review: RoundReviewHandle(handle),
        request_retire: RoundRequestRetireToken(request_retire),
        terminal_cancel: RoundTerminalCancelToken(terminal_cancel),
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
    let RoundPhase::Reviewing(value) = &round.phase else {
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
    let claim = arm_worker(&mut viewing, identity, None)?;
    Ok(RoundReviewSnapshot {
        data: Some(data),
        claim: Some(claim),
    })
}

pub fn approve(
    handle: RoundReviewHandle,
    observed: SigningRoundReviewBinding,
) -> Result<RoundLease, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let reservation = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let (prepared, marker, geometry, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.accepted_round.is_some() || viewing.closing_round.is_some() {
            return Err(SealNativeStatus::Pending);
        }
        let identity =
            viewing_api::selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundPhase::Reviewing(value) = &round.phase else {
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
        let RoundPhase::Reviewing(value) =
            std::mem::replace(&mut round.phase, RoundPhase::Approving(replacement))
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
    {
        let viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.generation != marker.5
            || viewing.accepted_round.is_some()
            || viewing.closing_round.is_some()
        {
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
        let RoundPhase::Approving(current) = &round.phase else {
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
        round.phase = RoundPhase::Authorizing(Box::new(RoundAuthorizing {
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
    }
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundLease(Zeroizing::new(lease)))
}

pub fn finish(
    lease: RoundLease,
    protected_record: &[u8],
) -> Result<RoundResponseHandle, SealNativeStatus> {
    if expire_round_if_needed()? {
        return Err(SealNativeStatus::Expired);
    }
    let acknowledgement = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
    let (operation, marker, claim) = {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if viewing.accepted_round.is_some() || viewing.closing_round.is_some() {
            return Err(SealNativeStatus::Pending);
        }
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
        let RoundPhase::Authorizing(value) = &round.phase else {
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
        let RoundPhase::Authorizing(value) =
            std::mem::replace(&mut round.phase, RoundPhase::Signing(replacement))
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
        prefix,
        binding: marker.5,
    });
    #[cfg(test)]
    pause_before_publication_for_test();
    {
        let mut viewing = viewing_api::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if !authorization.is_current(&viewing)
            || viewing.generation != marker.4
            || viewing.accepted_round.is_some()
            || viewing.closing_round.is_some()
        {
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
        let RoundPhase::Signing(current) = &round.phase else {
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
        viewing.accepted_round = Some(AcceptedPrefixOwner {
            accepted,
            generation: marker.4,
            selected_identity: Some(selected_identity),
            request_retire: marker.1,
            terminal_cancel: marker.2,
            delivery: RoundDeliveryState::AwaitingExplicitAcknowledgement,
        });
        round.phase = RoundPhase::Responded(RoundResponded {
            handle: marker.0,
            request_retire: marker.1,
            terminal_cancel: marker.2,
            acknowledgement,
            deadline: marker.3,
            generation: marker.4,
            binding: marker.5,
            response,
        });
    }
    drop(fresh_identity);
    drop(lease);
    drop(payload_probe);
    let claim = phase_guard.disarm();
    drop(claim);
    Ok(RoundResponseHandle {
        handle: marker.0,
        acknowledgement,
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
        let RoundPhase::Responded(value) = &round.phase else {
            return Err(SealNativeStatus::Pending);
        };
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
    {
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
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::ViewingStale);
        };
        let RoundPhase::Responded(current) = &round.phase else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if current.handle != handle.handle
            || current.acknowledgement != handle.acknowledgement
            || !Arc::ptr_eq(&current.response, worker.response())
        {
            return Err(SealNativeStatus::ViewingStale);
        }
    }
    let claim = worker.into_claim();
    Ok(RoundResponseSnapshot {
        data: Some(bytes),
        claim: Some(claim),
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
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundPhase::Responded(value) = &round.phase else {
            return Err(SealNativeStatus::Pending);
        };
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
            .as_mut()
            .ok_or(SealNativeStatus::ViewingStale)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let SessionState::Round(round) = &session.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        let RoundPhase::Responded(value) = &round.phase else {
            return Err(SealNativeStatus::Pending);
        };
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
        let already_closing = viewing
            .closing_round
            .as_ref()
            .is_some_and(|closing| closing.request_retire == token.0);
        let retirement = if already_closing {
            None
        } else {
            retire_for_request_loss(&mut viewing, &mut session)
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
        let already_closing = viewing
            .closing_round
            .as_ref()
            .is_some_and(|closing| closing.terminal_cancel == token.0);
        if viewing.closing_round.is_some() && !already_closing {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if !already_closing {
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
        }
        let mut retirement = if already_closing {
            None
        } else {
            retire_for_lifecycle(&mut viewing, &mut session)
        };
        if let Some(accepted) = viewing.accepted_round.as_ref() {
            let marker_matches = viewing.closing_round.as_ref().is_none_or(|closing| {
                closing.generation == accepted.generation
                    && closing.operation_id == accepted.accepted.binding.request.operation_id
            });
            if accepted.terminal_cancel != token.0 || !marker_matches {
                return Err(SealNativeStatus::InvalidHandle);
            }
        }
        if let Some(accepted) = viewing.accepted_round.take() {
            let operation_id = accepted.accepted.binding.request.operation_id;
            let request_retire = accepted.request_retire;
            if let Some(retirement) = retirement.as_mut() {
                retirement.accepted = Some(accepted);
            } else {
                retirement = Some(RoundRetirement::new(
                    &mut viewing,
                    None,
                    Some(accepted),
                    None,
                ));
            }
            viewing.closing_round = Some(ClosingRoundMarker {
                request_retire,
                terminal_cancel: token.0,
                generation: viewing.generation,
                operation_id,
            });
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
        match &self.phase {
            RoundPhase::Preparing(value) => value.request_retire,
            RoundPhase::Reviewing(value) => value.request_retire,
            RoundPhase::Approving(value) => value.request_retire,
            RoundPhase::Authorizing(value) => value.request_retire,
            RoundPhase::Signing(value) => value.request_retire,
            RoundPhase::Responded(value) => value.request_retire,
        }
    }

    fn terminal_cancel(&self) -> Option<[u8; HANDLE_BYTES]> {
        Some(match &self.phase {
            RoundPhase::Preparing(value) => value.terminal_cancel,
            RoundPhase::Reviewing(value) => value.terminal_cancel,
            RoundPhase::Approving(value) => value.terminal_cancel,
            RoundPhase::Authorizing(value) => value.terminal_cancel,
            RoundPhase::Signing(value) => value.terminal_cancel,
            RoundPhase::Responded(value) => value.terminal_cancel,
        })
    }

    fn operation_id(&self) -> LogicalOperationId {
        match &self.phase {
            RoundPhase::Preparing(value) => value.request.operation_id,
            RoundPhase::Reviewing(value) => value.binding.request.operation_id,
            RoundPhase::Approving(value) => value.binding.request.operation_id,
            RoundPhase::Authorizing(value) => value.binding.request.operation_id,
            RoundPhase::Signing(value) => value.binding.request.operation_id,
            RoundPhase::Responded(value) => value.binding.request.operation_id,
        }
    }

    fn deadline(&self) -> Instant {
        match &self.phase {
            RoundPhase::Preparing(value) => value.deadline,
            RoundPhase::Reviewing(value) => value.deadline,
            RoundPhase::Approving(value) => value.deadline,
            RoundPhase::Authorizing(value) => value.deadline,
            RoundPhase::Signing(value) => value.deadline,
            RoundPhase::Responded(value) => value.deadline,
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

    fn new(
        viewing: &mut viewing_api::ViewingOwner,
        session: Option<SessionState>,
        accepted: Option<AcceptedPrefixOwner>,
        selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    ) -> Self {
        let counted = match viewing.round_worker_claims.checked_add(1) {
            Some(value) => {
                viewing.round_worker_claims = value;
                true
            }
            None => {
                viewing.round_worker_fault = true;
                false
            }
        };
        Self {
            session,
            accepted,
            selected_identity,
            payload_probe: Some(WorkerPayloadProbe::new()),
            counted,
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
) -> Option<RoundRetirement> {
    retire_round(viewing, session, false)
}

fn retire_for_request_loss(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Option<RoundRetirement> {
    retire_round(viewing, session, true)
}

fn retire_round(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    retain_accepted_prefix: bool,
) -> Option<RoundRetirement> {
    let has_round =
        matches!(session.state, SessionState::Round(_)) || viewing.accepted_round.is_some();
    if !has_round {
        return None;
    }
    let (request_retire, terminal_cancel, operation_id) = match &session.state {
        SessionState::Round(round) => (
            round.request_retire(),
            round.terminal_cancel().unwrap_or([0; HANDLE_BYTES]),
            round.operation_id(),
        ),
        _ => viewing
            .accepted_round
            .as_ref()
            .map(|owner| {
                (
                    owner.request_retire,
                    owner.terminal_cancel,
                    owner.accepted.binding.request.operation_id,
                )
            })
            .unwrap_or((
                [0; HANDLE_BYTES],
                [0; HANDLE_BYTES],
                LogicalOperationId::new([0; 32]),
            )),
    };
    let retired_session = matches!(session.state, SessionState::Round(_))
        .then(|| std::mem::replace(&mut session.state, SessionState::Idle));
    let (accepted, selected_identity) = if retain_accepted_prefix {
        let selected_identity = viewing.accepted_round.as_mut().and_then(|accepted| {
            accepted.delivery = RoundDeliveryState::DeliveryLost;
            accepted.selected_identity.take()
        });
        viewing.closing_round = Some(ClosingRoundMarker {
            request_retire,
            terminal_cancel,
            generation: viewing.generation,
            operation_id,
        });
        (None, selected_identity)
    } else {
        let accepted = viewing.accepted_round.take();
        viewing.closing_round = Some(ClosingRoundMarker {
            request_retire,
            terminal_cancel,
            generation: viewing.generation,
            operation_id,
        });
        (accepted, None)
    };
    Some(RoundRetirement::new(
        viewing,
        retired_session,
        accepted,
        selected_identity,
    ))
}

pub(super) fn finish_lifecycle_retirement(viewing: &mut viewing_api::ViewingOwner) -> bool {
    if viewing.round_worker_claims == 0 && !viewing.round_worker_fault {
        if let Some(mut closing) = viewing.closing_round.take() {
            // Read and wipe the exact marker before permitting replacement.
            let _same_generation = closing.generation == viewing.generation;
            let _operation_id = closing.operation_id;
            closing.request_retire.zeroize();
            closing.terminal_cancel.zeroize();
        }
        true
    } else {
        false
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
    if ClosingRoundIdentity::from(current) != expected {
        return Err(SealNativeStatus::InvalidHandle);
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
mod tests {
    use super::*;
    use fixture_tests::{
        RetainedRoundCase, final_one_child_round, install_base_selection,
        install_empty_hidden_selection, install_nfkd_hidden_selection, nfkd_hidden_request,
        nonfinal_first_round, retained_round_fixture,
    };
    use seal_protocol::{RequestId, SigningRequest};

    fn limits() -> NativeSigningRoundLimits {
        NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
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
            approve(begun.review(), binding).unwrap(),
            selection.payload.as_slice(),
        )
        .unwrap();
        let weak = {
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round owner")
            };
            let RoundPhase::Responded(value) = &round.phase else {
                panic!("responded phase")
            };
            Arc::downgrade(&value.response)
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
        let lease = approve(begun.review(), binding).unwrap();
        let response = finish(lease, &selection.payload).unwrap();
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
        let lease = approve(begun.review(), binding).unwrap();
        let response = finish(lease, &selection.payload).unwrap();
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
            approve(begun.review(), binding).unwrap(),
            &selection.payload,
        )
        .unwrap();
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
            approve(begun.review(), binding).unwrap(),
            selection.payload.as_slice(),
        )
        .unwrap();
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
            approve(begun.review(), binding).unwrap(),
            selection.payload.as_slice(),
        )
        .unwrap();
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
            approve(begun.review(), binding).unwrap(),
            selection.payload.as_slice(),
        )
        .unwrap();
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
            let RoundPhase::Responded(value) = &mut round.phase else {
                panic!("responded phase")
            };
            value.deadline = Instant::now();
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
                approve(begun.review(), binding).unwrap(),
                selection.payload.as_slice(),
            )
            .unwrap();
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
                approve(begun.review(), binding).unwrap(),
                selection.payload.as_slice(),
            )
            .unwrap();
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
                approve(begun.review(), binding).unwrap(),
                selection.payload.as_slice(),
            )
            .unwrap();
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
        let lease = approve(begun.review(), binding).unwrap();
        reset_worker_drain_probe();
        assert_eq!(finish(lease, &[]), Err(SealNativeStatus::InvalidInput));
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
                approve(begun.review(), binding).unwrap(),
                selection.payload.as_slice(),
            )
            .unwrap();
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
            let RoundPhase::Reviewing(value) = &mut round.phase else {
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
            let lease = approve(begun.review(), binding).unwrap();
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
            approve(begun.review(), binding).unwrap(),
            selection.payload.as_slice(),
        )
        .unwrap();
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        let close = crate::seal_passphrase_context_close_begin();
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
    }

    #[test]
    fn full_invalidation_after_ack_drains_the_whole_logical_prefix() {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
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
            approve(begun.review(), binding).unwrap(),
            selection.payload.as_slice(),
        )
        .unwrap();
        assert_eq!(
            acknowledge(response).unwrap(),
            RoundDeliveryState::ContinuationEligible
        );
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
        assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
    }
}
