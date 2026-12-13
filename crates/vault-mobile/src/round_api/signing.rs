use super::*;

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

/// Reserves and prepares one round-zero unit. This performs no authentication
/// and grants no signing or prefix-publication authority.
pub fn prepare_round_zero(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: SigningRoundLimits,
) -> Result<RoundBegin, VaultNativeStatus> {
    prepare_round(request, policy, limits, PrepareMode::RoundZero)
}

/// Reserves and prepares the exact next round from the native-owned accepted
/// prefix. The caller cannot supply or import continuation authority.
pub fn prepare_continuation(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: SigningRoundLimits,
) -> Result<RoundBegin, VaultNativeStatus> {
    prepare_round(request, policy, limits, PrepareMode::Continuation)
}

fn prepare_round(
    request: SigningRoundRequest,
    policy: SpendPolicy,
    limits: SigningRoundLimits,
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

pub(super) struct PreparationWork {
    pub(super) request: SigningRoundRequest,
    pub(super) policy: crate::branch_admission::RoundAdmission,
    pub(super) limits: SigningRoundLimits,
    pub(super) request_identity: RoundRequestIdentity,
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) request_retire: [u8; HANDLE_BYTES],
    pub(super) terminal_cancel: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) expires_at: Instant,
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) generation: u64,
    pub(super) prior: Option<Arc<ComputedSigningPrefix>>,
    pub(super) intake_scan: Option<[u8; HANDLE_BYTES]>,
}

pub(super) fn complete_preparation(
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

pub(super) fn complete_staged_preparation(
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
        vault_store::native_operation::SigningRoundApprovalError::BindingMismatch => {
            VaultNativeStatus::BindingMismatch
        }
        vault_store::native_operation::SigningRoundApprovalError::EntropyUnavailable => {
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
    #[cfg(test)]
    pause_cleanup_once_for_test(&FINISH_AUTHORIZATION_PAUSE);
    if !viewing_api::selected_authorization_is_current(authorization)? {
        return Err(VaultNativeStatus::ViewingStale);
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
        vault_store::native_vault::VaultSigningRoundFinishError::Material(_) => {
            VaultNativeStatus::SigningFailed
        }
        vault_store::native_vault::VaultSigningRoundFinishError::Round(error) => map_finish(error),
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
