use super::*;

enum GuardedPhase {
    Preparing(VaultNativeToken),
    Approving(VaultNativeToken),
    Signing(VaultNativeToken),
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
            let exact = match (&active.phase, &self.phase) {
                (ActiveRoundPhase::Preparing(value), GuardedPhase::Preparing(handle)) => {
                    &value.handle == handle
                }
                (ActiveRoundPhase::Approving(value), GuardedPhase::Approving(reservation)) => {
                    &value.reservation == reservation
                }
                (ActiveRoundPhase::Signing(value), GuardedPhase::Signing(handle)) => {
                    &value.handle == handle
                }
                _ => false,
            };
            if !exact {
                return None;
            }
            let retirement = retire_for_request_loss(&mut viewing, &mut session)
                .ok()
                .flatten()?;
            let marker = ClosingRoundIdentity::from(viewing.scans.round.closing.as_ref()?);
            Some((retirement, marker))
        })();
        let marker = retirement.map(|(retirement, marker)| {
            drop(retirement);
            marker
        });
        drop(self.claim.take());
        #[cfg(test)]
        pause_cleanup_once_for_test(&EXACT_GUARD_FINAL_FENCE_PAUSE);
        if let Some(marker) = marker
            && let Ok(mut viewing) = viewing_api::healthy_lock()
            && finish_exact_retirement(&mut viewing, marker).unwrap_or(false)
        {}
    }
}

/// Reserves and prepares one independent request. This performs no
/// authentication and grants no signing or publication authority.
pub fn prepare_request(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: SigningRoundLimits,
) -> Result<RoundBegin, VaultNativeStatus> {
    prepare_round(request, policy, limits)
}

fn prepare_round(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: SigningRoundLimits,
) -> Result<RoundBegin, VaultNativeStatus> {
    let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let request_retire = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let fresh_terminal = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let request_identity = RoundRequestIdentity::from_request(&request)?;
    let opened_at = Instant::now();
    let (generation, origin, terminal_cancel, claim) = {
        let mut viewing = viewing_api::healthy_lock()?;
        if viewing.scans.round.closing.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        if viewing_api::selection_mutation_pending(&viewing) {
            return Err(VaultNativeStatus::Pending);
        }
        let identity = viewing_api::selected_identity(&viewing)
            .ok_or(VaultNativeStatus::ViewingUnavailable)?;
        let generation = viewing.selection.generation;
        let origin =
            viewing_api::selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        if !session.is_idle() {
            return Err(VaultNativeStatus::Pending);
        }
        if viewing.scans.round.accepted.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let account = identity.signing_account().account_context();
        if request_identity.network != account.network() {
            return Err(VaultNativeStatus::NetworkMismatch);
        }
        if request_identity.account_commitment != account.account_commitment() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let terminal_cancel = fresh_terminal;
        let claim = arm_worker(&mut viewing, Arc::clone(&identity), None)?;
        viewing.scans.round.commit_receipt = None;
        viewing.scans.round.abort_receipt = None;
        session.state = SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
            phase: ActiveRoundPhase::Preparing(RoundPreparing {
                handle: handle.clone(),
                request_retire: request_retire.clone(),
                terminal_cancel: terminal_cancel.clone(),
                request: request_identity,
                opened_at,
                generation,
                intake_scan: None,
                intake_progress: RoundScanProgress::default(),
                candidate: None,
            }),
        })));
        (generation, origin, terminal_cancel, claim)
    };
    complete_preparation(
        PreparationWork {
            request: Box::new(request),
            policy: crate::branch_admission::RoundAdmission::Exact(policy),
            limits,
            request_identity,
            handle,
            request_retire,
            terminal_cancel,
            opened_at,
            generation,
            origin,
            intake_scan: None,
        },
        claim,
    )
}

pub(super) struct PreparationWork {
    pub(super) request: RoundRequest,
    pub(super) policy: crate::branch_admission::RoundAdmission,
    pub(super) limits: SigningRoundLimits,
    pub(super) request_identity: RoundRequestIdentity,
    pub(super) handle: VaultNativeToken,
    pub(super) request_retire: VaultNativeToken,
    pub(super) terminal_cancel: VaultNativeToken,
    pub(super) opened_at: Instant,
    pub(super) generation: u64,
    pub(super) origin: viewing_api::SelectedOrigin,
    pub(super) intake_scan: Option<VaultNativeToken>,
}

struct ReviewedRequest {
    prepared: RoundPrepared,
    review: Arc<RoundReviewData>,
    binding: RoundOwnerBinding,
}

/// Checks one independent request and builds what the user will approve.
fn review_request(
    identity: &VaultProcessViewingIdentity,
    request: SigningRoundRequest,
    policy: crate::branch_admission::RoundAdmission,
    limits: SigningRoundLimits,
    request_identity: RoundRequestIdentity,
) -> Result<ReviewedRequest, VaultNativeStatus> {
    if request.network() != policy.network() {
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    if request.format() != vizor_vault_protocol::RequestFormat::Pczt {
        return review_hwks(identity, request, limits, request_identity);
    }
    let policy = policy.resolve(&request)?;
    let prepared = identity
        .prepare_signing_request(policy, request, limits)
        .map_err(map_prepare)?;
    let projection = prepared
        .response_projection(display::SPEND_RESPONSE_FRAGMENT_BYTES)
        .map_err(map_projection)?;
    let (projected_response_canonical_bytes, projected_response_fragment_count) =
        projected_response_geometry(projection.canonical_bytes(), projection.fragment_count());
    let geometry = review_geometry(
        projected_response_canonical_bytes,
        projected_response_fragment_count,
        projection.limit(),
    )?;
    let payload = prepared
        .encode_member_review_payload()
        .map_err(map_projection)?;
    let aggregate_review_hash = *prepared.review().binding().as_bytes();
    #[cfg(test)]
    pause_before_round_projection_for_test();
    let review_json = spend_api::encode_round_review_json(
        spend_api::RoundReviewProjectionFacts {
            voting: prepared.review().voting_delegation(),
            operation_id: request_identity.operation_id.as_bytes(),
            request_digest: request_identity.request_digest.as_bytes(),
            network: request_identity.network,
            account_commitment: request_identity.account_commitment.as_bytes(),
            member_count: request_identity.member_count,
            review_binding: &aggregate_review_hash,
            fee_zat: prepared.review().fee_zat(),
            fee_above_standard: prepared.review().fee_above_standard(),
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
    let experimental = crate::one_time_policy::POLICY
        .capture(prepared.requires_one_time_address_verification())?;
    let binding = RoundOwnerBinding {
        experimental,
        request: request_identity,
        review: review.binding,
    };
    Ok(ReviewedRequest {
        prepared: RoundPrepared::Pczt(Box::new(prepared)),
        review,
        binding,
    })
}

fn review_hwks(
    identity: &VaultProcessViewingIdentity,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
    request_identity: RoundRequestIdentity,
) -> Result<ReviewedRequest, VaultNativeStatus> {
    use vizor_vault_core::shielded_pq::{KeySwitchError as Error, ReviewedRequest as Hwks};
    use vizor_vault_protocol::{
        BONSAI_LITE_SIGNATURE_BYTES, ReviewHash,
        signing_limits::PQ_RESPONSE,
        signing_round::{SigningRoundResponse, SigningRoundResponseItem},
    };
    let prepared = identity
        .prepare_hwks_request(request)
        .map_err(|error| match error {
            Error::HybridNotSupported => VaultNativeStatus::HybridNotSupported,
            Error::ExternalRecipient | Error::UnsupportedCoins => {
                VaultNativeStatus::UnsupportedRequest
            }
            Error::UnsupportedConsensusBranch => VaultNativeStatus::UnsupportedVersion,
            Error::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
            Error::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
            Error::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
            Error::InvalidKey | Error::WrongAccount | Error::ReviewChanged => {
                VaultNativeStatus::BindingMismatch
            }
            Error::TooLarge => VaultNativeStatus::ResourceLimit,
            Error::InvalidMemo | Error::NonEmptyMemo => VaultNativeStatus::UnreviewableMemo,
            _ => VaultNativeStatus::InvalidInput,
        })?;
    let (purpose, fee_zat, total_leaving_zat, bytes) = match prepared.review() {
        Hwks::KeySwitch(r) => (
            2,
            r.summary().fee,
            r.summary().total_leaving_zat,
            PQ_RESPONSE.bytes,
        ),
        Hwks::PqShielded(r) => {
            let item = SigningRoundResponseItem::pq_shielded(vec![0; BONSAI_LITE_SIGNATURE_BYTES])
                .map_err(|_| VaultNativeStatus::ResponseLimit)?;
            let size = SigningRoundResponse::new(
                prepared.request(),
                ReviewHash::new(*prepared.binding().as_bytes()),
                vec![item],
            )
            .and_then(|response| response.encode_sensitive())
            .map_err(|_| VaultNativeStatus::ResponseLimit)?
            .len();
            (3, r.summary().fee, r.summary().total_leaving_zat, size)
        }
    };
    let geometry = review_geometry(
        bytes,
        bytes.div_ceil(display::SPEND_RESPONSE_FRAGMENT_BYTES),
        PQ_RESPONSE,
    )?;
    let member = prepared
        .review()
        .canonical_review_bytes()
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    let size = member
        .len()
        .checked_add(18)
        .filter(|n| *n <= limits.max_review_bytes())
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    let mut payload = Zeroizing::new(Vec::with_capacity(size));
    payload.extend_from_slice(b"SRVW\x02");
    payload.extend_from_slice(&1u32.to_be_bytes());
    payload.extend_from_slice(&prepared.request().children()[0].ordinal().to_be_bytes());
    payload.push(purpose);
    payload.extend_from_slice(&(member.len() as u32).to_be_bytes());
    payload.extend_from_slice(&member);
    let review_json = spend_api::encode_hwks_review(&prepared, bytes, geometry.fragment_count)?;
    let binding = RoundOwnerBinding {
        experimental: crate::one_time_policy::POLICY.capture(false)?,
        request: request_identity,
        review: prepared.binding(),
    };
    Ok(ReviewedRequest {
        review: Arc::new(RoundReviewData {
            payload,
            review_json,
            binding: prepared.binding(),
            fee_zat,
            total_leaving_zat,
            pools: vec![],
            verified_intermediates: vec![],
            geometry,
        }),
        prepared: RoundPrepared::Hwks(Box::new(prepared)),
        binding,
    })
}

/// The response a request will produce, refused here if it could not be shown under the
/// limit of its kind of round.
fn review_geometry(
    canonical_bytes: usize,
    fragment_count: usize,
    limit: display::ResponseLimit,
) -> Result<RoundResponseGeometry, VaultNativeStatus> {
    validate_projected_response_geometry(canonical_bytes, fragment_count, limit)?;
    Ok(RoundResponseGeometry {
        canonical_bytes,
        fragment_count,
        max_qr_side: None,
        qr_payload_bytes: None,
    })
}

fn preparation_identity(
    viewing: &viewing_api::ViewingOwner,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    identity: &Arc<VaultProcessViewingIdentity>,
) -> Result<Arc<VaultProcessViewingIdentity>, VaultNativeStatus> {
    let selected =
        viewing_api::selected_identity(viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    if viewing.selection.generation != generation
        || viewing_api::selected_origin(viewing) != Some(origin)
        || !Arc::ptr_eq(&selected, identity)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    Ok(selected)
}

pub(super) fn complete_preparation(
    work: PreparationWork,
    claim: RoundWorkerClaim,
) -> Result<RoundBegin, VaultNativeStatus> {
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Preparing(work.handle.clone()), claim);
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
        generation,
        origin,
        intake_scan,
    } = work;
    let identity = phase_guard.claim().identity();
    let ReviewedRequest {
        prepared,
        review,
        binding,
    } = review_request(identity, *request, policy, limits, request_identity)?;
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_FINAL_FENCE_PAUSE);
    {
        let viewing = viewing_api::healthy_lock()?;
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
            || current.intake_scan != intake_scan
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        preparation_identity(&viewing, generation, origin, identity)?;
        binding.experimental.check()?;
        round.phase = ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
            handle: handle.clone(),
            request_retire: request_retire.clone(),
            terminal_cancel: terminal_cancel.clone(),
            opened_at,
            generation,
            binding,
            prepared,
            review,
        }));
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
    })
}

pub(super) fn complete_staged_preparation(
    work: PreparationWork,
    classification: RoundRequestClassification,
    claim: RoundWorkerClaim,
) -> Result<RoundBegin, VaultNativeStatus> {
    let scan = work
        .intake_scan
        .clone()
        .ok_or(VaultNativeStatus::Internal)?;
    let stage_guard = ExactStageGuard::new(scan, work.handle.clone(), claim)?;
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
        generation,
        origin,
        intake_scan,
    } = work;
    if !matches!(classification, RoundRequestClassification::Replacement) {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    let identity = stage_guard.claim().identity();
    let ReviewedRequest {
        prepared,
        review,
        binding,
    } = review_request(identity, *request, policy, limits, request_identity)?;
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_FINAL_FENCE_PAUSE);
    let (predecessor, retired_accepted) = {
        let mut viewing = viewing_api::healthy_lock()?;
        preparation_identity(&viewing, generation, origin, identity)?;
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
            || current.intake_scan != intake_scan
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let accepted = viewing
            .scans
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
        if terminal_cancel == staging.predecessor.value.terminal_cancel
            || request_identity.operation_id
                == staging.predecessor.value.binding.request.operation_id
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        binding.experimental.check()?;
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!()
        };
        let RoundSession::Staging(staging) = *round else {
            unreachable!()
        };
        let predecessor = staging.predecessor;
        let retired_accepted = viewing.scans.round.accepted.take();
        session.state = SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
            phase: ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
                handle: handle.clone(),
                request_retire: request_retire.clone(),
                terminal_cancel: terminal_cancel.clone(),
                opened_at,
                generation,
                binding,
                prepared,
                review,
            })),
        })));
        (predecessor, retired_accepted)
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
    })
}

enum DeferredGuard {
    Initial(ExactPhaseGuard),
    Staged(Box<ExactStageGuard>),
}

impl DeferredGuard {
    fn claim(&self) -> &RoundWorkerClaim {
        match self {
            Self::Initial(value) => value.claim(),
            Self::Staged(value) => value.claim(),
        }
    }

    fn disarm(self) -> RoundWorkerClaim {
        match self {
            Self::Initial(mut value) => value.disarm(),
            Self::Staged(value) => value.disarm(),
        }
    }
}

// Payload ownership is established before guard construction or random-token
// allocation. Every early exit destroys the actual request first, then
// the guard's payloads, and only then releases the counted worker.
struct DeferredPreparationWorker {
    work: Option<PreparationWork>,
    guard: Option<DeferredGuard>,
    claim: Option<RoundWorkerClaim>,
    probe: Option<WorkerPayloadProbe>,
}

impl DeferredPreparationWorker {
    fn new(work: PreparationWork, claim: RoundWorkerClaim) -> Self {
        Self {
            work: Some(work),
            guard: None,
            claim: Some(claim),
            probe: Some(WorkerPayloadProbe::new()),
        }
    }

    fn claim(&self) -> &RoundWorkerClaim {
        self.guard
            .as_ref()
            .expect("constructed preparation guard")
            .claim()
    }

    fn disarm(mut self) -> RoundWorkerClaim {
        drop(self.work.take());
        drop(self.probe.take());
        self.guard
            .take()
            .expect("constructed preparation guard")
            .disarm()
    }
}

impl Drop for DeferredPreparationWorker {
    fn drop(&mut self) {
        drop(self.work.take());
        drop(self.probe.take());
        drop(self.guard.take());
        drop(self.claim.take());
    }
}

pub(super) fn complete_deferred_preparation(
    work: PreparationWork,
    classification: RoundRequestClassification,
    staged: bool,
    claim: RoundWorkerClaim,
) -> Result<RoundPreparedBegin, VaultNativeStatus> {
    let mut worker = DeferredPreparationWorker::new(work, claim);
    let work = worker.work.as_ref().expect("owned preparation work");
    let guard = if staged {
        let guard_handle = work.handle.clone();
        #[cfg(test)]
        let guard_handle = if take_deferred_preparation_fault(1) {
            VaultNativeToken {
                bytes: [0; HANDLE_BYTES],
            }
        } else {
            guard_handle
        };
        DeferredGuard::Staged(Box::new(ExactStageGuard::new_retaining_claim(
            work.intake_scan
                .clone()
                .ok_or(VaultNativeStatus::Internal)?,
            guard_handle,
            &mut worker.claim,
        )?))
    } else {
        DeferredGuard::Initial(ExactPhaseGuard::new(
            GuardedPhase::Preparing(work.handle.clone()),
            worker.claim.take().expect("owned preparation claim"),
        ))
    };
    worker.guard = Some(guard);
    #[cfg(test)]
    if take_deferred_preparation_fault(2) {
        return Err(VaultNativeStatus::Unavailable);
    }
    let candidate_token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let PreparationWork {
        request,
        policy,
        limits,
        request_identity,
        handle,
        request_retire,
        terminal_cancel,
        opened_at,
        generation,
        origin,
        intake_scan,
    } = worker.work.take().expect("owned preparation work");
    let ReviewedRequest {
        prepared,
        review,
        binding,
    } = review_request(
        worker.claim().identity(),
        *request,
        policy,
        limits,
        request_identity,
    )?;
    let result = RoundPreparedBegin {
        candidate: RoundCandidateHandle(candidate_token.clone()),
        request_retire: RoundRequestRetireToken(request_retire.clone()),
        terminal_cancel: RoundTerminalCancelToken(terminal_cancel.clone()),
        binding: binding.review,
        review_bytes: review.review_json.len(),
        replacement: classification == RoundRequestClassification::Replacement,
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_FINAL_FENCE_PAUSE);
    {
        let viewing = viewing_api::healthy_lock()?;
        let selected =
            preparation_identity(&viewing, generation, origin, worker.claim().identity())?;
        if viewing.scans.round.closing.is_some()
            || viewing_api::selection_mutation_pending(&viewing)
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        binding.experimental.check()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let (current, predecessor) = match round.as_mut() {
            RoundSession::Active(active) if !staged && active.is_current(&viewing) => {
                let ActiveRoundPhase::Preparing(current) = &mut active.phase else {
                    return Err(VaultNativeStatus::ViewingStale);
                };
                (current, None)
            }
            RoundSession::Staging(staging) if staged => {
                prepared::check_predecessor(
                    &viewing,
                    staging,
                    classification,
                    &terminal_cancel,
                    request_identity,
                )?;
                let anchor = RoundFramePredecessorAnchor::new(&staging.predecessor);
                let RoundStagePhase::Preparing(current) = &mut staging.phase else {
                    return Err(VaultNativeStatus::ViewingStale);
                };
                (current, Some(anchor))
            }
            _ => return Err(VaultNativeStatus::ViewingStale),
        };
        if current.handle != handle
            || current.request != request_identity
            || current.generation != generation
            || current.opened_at != opened_at
            || current.intake_scan != intake_scan
            || current.request_retire != request_retire
            || current.terminal_cancel != terminal_cancel
            || current.candidate.is_some()
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        current.candidate = Some(Box::new(RoundPreparedCandidate {
            token: candidate_token,
            prepared,
            review,
            binding,
            classification,
            identity: selected,
            origin,
            predecessor,
        }));
    }
    #[cfg(test)]
    pause_cleanup_once_for_test(&PREPARE_REPLY_PAUSE);
    drop(worker.disarm());
    Ok(result)
}

pub fn review(handle: &RoundReviewHandle) -> Result<RoundReviewSnapshot, VaultNativeStatus> {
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
    if value.generation != viewing.selection.generation {
        return Err(VaultNativeStatus::ViewingStale);
    }
    value.binding.experimental.check()?;
    let data = Arc::clone(&value.review);
    let claim = arm_worker(&mut viewing, identity, None)?;
    Ok(RoundReviewSnapshot {
        data: Some(data),
        claim: Some(claim),
    })
}

/// Opens one approval window at `now_ms`, native's sleep-inclusive clock.
pub fn approve(
    handle: &RoundReviewHandle,
    observed: RoundReviewBinding,
    now_ms: u64,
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
        value.binding.experimental.check()?;
        if value.generation != viewing.selection.generation {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let action_deadline = viewing.scans.round.clock.window(now_ms)?;
        let claim = arm_worker(&mut viewing, identity, None)?;
        let replacement = RoundApproving {
            reservation: reservation.clone(),
            handle: value.handle.clone(),
            request_retire: value.request_retire.clone(),
            terminal_cancel: value.terminal_cancel.clone(),
            opened_at: value.opened_at,
            deadline: action_deadline,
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
            ),
            value.review,
            claim,
        )
    };
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Approving(reservation.clone()), claim);
    let (operation, lease) = prepared.approve(observed)?;
    #[cfg(test)]
    pause_cleanup_once_for_test(&APPROVE_FINAL_FENCE_PAUSE);
    {
        let mut viewing = viewing_api::healthy_lock()?;
        if viewing.selection.generation != marker.5 {
            return Err(VaultNativeStatus::ViewingStale);
        }
        viewing.scans.round.clock.check(marker.4)?;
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
        let expected_geometry = review.geometry;
        let mut held = VaultNativeToken::default();
        lease.copy_into(&mut held.bytes);
        round.phase = ActiveRoundPhase::Authorizing(Box::new(RoundAuthorizing {
            handle: marker.0,
            request_retire: marker.1,
            terminal_cancel: marker.2,
            opened_at: marker.3,
            deadline: marker.4,
            generation: marker.5,
            binding: marker.6,
            operation,
            review,
            lease: held,
            expected_geometry,
        }));
        drop(session);
        flow::approval_started(&mut viewing);
    };
    let claim = phase_guard.disarm();
    drop(claim);
    let mut exported = VaultNativeToken::default();
    lease.copy_into(&mut exported.bytes);
    Ok(RoundApproveResult {
        lease: RoundLease(exported),
    })
}

pub fn rollback_authorization(lease: RoundLease) -> Result<(), VaultNativeStatus> {
    let viewing = viewing_api::healthy_lock()?;
    rollback_locked(&viewing, lease)
}

/// Exact rollback is cleanup, including after the action deadline. It consumes
/// the lease without granting a read or extending authorization.
pub(super) fn rollback_locked(
    viewing: &viewing_api::ViewingOwner,
    lease: RoundLease,
) -> Result<(), VaultNativeStatus> {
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
    if !round.is_current(viewing) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let ActiveRoundPhase::Authorizing(value) = &round.phase else {
        return Err(VaultNativeStatus::InvalidLease);
    };
    if value.lease != lease.0 {
        return Err(VaultNativeStatus::InvalidLease);
    }
    if value.generation != viewing.selection.generation {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let placeholder = RoundApproving {
        reservation: VaultNativeToken::default(),
        handle: VaultNativeToken::default(),
        request_retire: VaultNativeToken::default(),
        terminal_cancel: VaultNativeToken::default(),
        opened_at: value.opened_at,
        deadline: value.deadline,
        generation: value.generation,
        binding: value.binding,
    };
    let ActiveRoundPhase::Authorizing(value) =
        std::mem::replace(&mut round.phase, ActiveRoundPhase::Approving(placeholder))
    else {
        unreachable!()
    };
    let value = *value;
    round.phase = ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
        handle: value.handle,
        request_retire: value.request_retire,
        terminal_cancel: value.terminal_cancel,
        opened_at: value.opened_at,
        generation: value.generation,
        binding: value.binding,
        prepared: value.operation.into_prepared(),
        review: value.review,
    }));
    Ok(())
}

pub(crate) fn approve_observed(
    handle: &RoundReviewHandle,
    observed: &[u8; 32],
    now_ms: u64,
) -> Result<RoundApproveResult, VaultNativeStatus> {
    let snapshot = review(handle)?;
    let binding = snapshot.review_binding();
    if binding.as_bytes() != observed {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    drop(snapshot);
    approve(handle, binding, now_ms)
}

/// Signs once inside the approval window. `now_ms` is native's clock at this call.
pub fn finish(
    lease: RoundLease,
    protected_record: &[u8],
    now_ms: u64,
) -> Result<RoundFinishResult, VaultNativeStatus> {
    validate_now_ms(now_ms)?;
    let acknowledgement = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    let (operation, marker, claim) = {
        let mut viewing = viewing_api::healthy_lock()?;
        viewing.scans.round.clock.observe(now_ms);
        let authorization =
            viewing_api::selected_authorization_claim(&viewing, viewing.selection.generation)?;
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
        if value.lease != lease.0 {
            return Err(VaultNativeStatus::InvalidLease);
        }
        // Leave an expired, unusable lease available only for exact rollback.
        viewing.scans.round.clock.check(value.deadline)?;
        value.binding.experimental.check()?;
        if value.generation != viewing.selection.generation {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let claim = arm_worker(&mut viewing, identity, Some(authorization))?;
        let replacement = RoundSigning {
            handle: value.handle.clone(),
            request_retire: value.request_retire.clone(),
            terminal_cancel: value.terminal_cancel.clone(),
            deadline: value.deadline,
            generation: value.generation,
            binding: value.binding,
            lease: lease.0.clone(),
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
    let mut phase_guard = ExactPhaseGuard::new(GuardedPhase::Signing(marker.0.clone()), claim);
    let payload_probe = WorkerPayloadProbe::new();
    let operation = operation;
    let lease = lease;
    let authorization = phase_guard.claim().authorization();

    #[cfg(test)]
    test_activity::protected_material();
    let material = vault_api::selected_material(protected_record)?;
    #[cfg(test)]
    pause_cleanup_once_for_test(&FINISH_AUTHORIZATION_PAUSE);
    if !viewing_api::selected_authorization_is_current(authorization)? {
        return Err(VaultNativeStatus::ViewingStale);
    }
    #[cfg(test)]
    test_activity::signing();
    let completed = operation.finish(material, lease.as_bytes(), authorization)?;
    let geometry = map_geometry(
        completed
            .response
            .geometry()
            .map_err(|_| VaultNativeStatus::ResponseLimit)?,
    );
    // Hinoki proof length varies with prover randomness. Only this format
    // reserves a ceiling. Every other response must match its exact projection.
    let fits = if marker.5.request.format == vizor_vault_protocol::RequestFormat::HwksKeySwitch {
        geometry.canonical_bytes <= marker.6.canonical_bytes
            && geometry.fragment_count <= marker.6.fragment_count
    } else {
        geometry.canonical_bytes == marker.6.canonical_bytes
            && geometry.fragment_count == marker.6.fragment_count
    };
    if !fits {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    let metadata = completed
        .response
        .metadata(display::SigningRoundResponseGeometry {
            canonical_bytes: geometry.canonical_bytes,
            fragment_count: geometry.fragment_count,
            max_side: geometry
                .max_qr_side
                .ok_or(VaultNativeStatus::ResponseLimit)?,
            qr_payload_bytes: geometry
                .qr_payload_bytes
                .ok_or(VaultNativeStatus::ResponseLimit)?,
        })
        .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    let response = Arc::new(RoundResponsePayload {
        response: completed.response,
        metadata,
        geometry,
    });
    let accepted = Arc::new(PublishedRequest { binding: marker.5 });
    #[cfg(test)]
    pause_before_publication_for_test();
    {
        let mut viewing = viewing_api::healthy_lock()?;
        if !authorization.is_current(&viewing) || viewing.selection.generation != marker.4 {
            return Err(VaultNativeStatus::ViewingStale);
        }
        marker.5.experimental.check()?;
        viewing.scans.round.clock.check(marker.3)?;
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
            || current.lease != lease.0
            || current.binding != marker.5
            || current.deadline != marker.3
            || current.generation != marker.4
            || current.expected_geometry != marker.6
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        RoundRetirement::preflight(&viewing.scans.round)?;
        let origin = authorization.origin();
        let responded = RoundSession::Responded(RoundRespondedSession {
            published: Arc::clone(&accepted),
            value: RoundResponded {
                handle: marker.0.clone(),
                request_retire: marker.1.clone(),
                terminal_cancel: marker.2.clone(),
                acknowledgement: acknowledgement.clone(),
                generation: marker.4,
                binding: marker.5,
                response,
                undisplayed: Some(marker.3),
            },
        });
        let accepted_owner = PublishedRequestOwner {
            accepted,
            generation: marker.4,
            origin,
            selected_identity: Some(selected_identity),
            request_retire: marker.1,
            terminal_cancel: marker.2,
            delivery: RoundDeliveryState::AwaitingExplicitAcknowledgement,
        };
        let retired_session =
            std::mem::replace(&mut session.state, SessionState::Round(Box::new(responded)));
        let retired_accepted = viewing
            .scans
            .round
            .accepted
            .replace(Box::new(accepted_owner));
        let retirement = RoundRetirement::new_preflighted(
            &mut viewing.scans.round,
            Some(retired_session),
            retired_accepted,
            None,
        );
        drop(session);
        drop(viewing);
        #[cfg(test)]
        pause_cleanup_once_for_test(&PUBLICATION_RETIREMENT_DROP_PAUSE);
        drop(retirement);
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
    })
}

#[test]
fn preparation_identity_requires_the_same_origin_and_instance() {
    use viewing_api::SelectedOrigin::{Base, Passphrase};

    let _guard = crate::lock_process_owner_for_test();
    let selection = fixture_tests::install_base_selection();
    let generation = selection.generation;
    let other = Arc::new(selection.material.into_process_viewing_identity().unwrap());
    let viewing = viewing_api::healthy_lock().unwrap();
    let current = viewing_api::selected_identity(&viewing).unwrap();
    assert!(preparation_identity(&viewing, generation, Base, &current).is_ok());
    assert!(matches!(
        preparation_identity(&viewing, generation, Passphrase, &current),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert!(matches!(
        preparation_identity(&viewing, generation, Base, &other),
        Err(VaultNativeStatus::ViewingStale)
    ));
}
