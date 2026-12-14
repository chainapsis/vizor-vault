use super::*;

impl RoundIntakeContext {
    pub(super) fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.generation == viewing.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && viewing_api::selected_identity(viewing)
                .is_some_and(|current| Arc::ptr_eq(&current, &self.identity))
            && self.lineage.is_current(viewing)
    }

    pub(super) fn validate_request(
        &self,
        request: RoundRequestIdentity,
    ) -> Result<(), VaultNativeStatus> {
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
            ActiveLineage::Continuation(anchor) => anchor.accepted.prefix.continuation(),
        }
    }
}

pub(super) fn classify_staged_request(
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

pub(super) fn map_receive(fragment: &str, error: vault_protocol::Error) -> VaultNativeStatus {
    if matches!(
        error,
        vault_protocol::Error::InvalidUrType | vault_protocol::Error::UnsupportedRequest
    ) && crate::native_ur_message_type(fragment.as_bytes()) == 8
    {
        VaultNativeStatus::UnsupportedVersion
    } else {
        map_intake_transport(error)
    }
}

struct IntakeReceiveWorker {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    deadline: Instant,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    preserves_eligible_prior: bool,
    progress: RoundScanProgress,
    context: Option<RoundIntakeContext>,
    reassembler: Option<RoundReassembler>,
    probe: Option<WorkerPayloadProbe>,
    claim: Option<RoundWorkerClaim>,
    armed: bool,
}

impl IntakeReceiveWorker {
    fn new(
        context: RoundIntakeContext,
        reassembler: RoundReassembler,
        claim: RoundWorkerClaim,
    ) -> Self {
        let scan = context.scan.clone();
        Self {
            scan,
            request_retire: context.request_retire.clone(),
            terminal_cancel: context.terminal_cancel.clone(),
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

    fn receive(&mut self, fragment: &str) -> Result<RoundReceived, VaultNativeStatus> {
        let now = Instant::now().saturating_duration_since(self.context().opened_at);
        self.reassembler
            .as_mut()
            .expect("intake worker retains reassembler")
            .receive(fragment, now)
    }

    fn take_payload(&mut self) -> (RoundIntakeContext, RoundReassembler) {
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
            .then(|| expected.clone())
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
                        if stage_phase_scan(&staging.phase) != Some(&self.scan)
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
                                    expected: expected.clone(),
                                })
                            }
                            RoundStagePhase::Intake(phase) => match phase.as_ref() {
                                RoundIntakePhase::Receiving(receiving)
                                    if self.matches_receiving(receiving) =>
                                {
                                    begin_stage_rollback_locked(
                                        &mut viewing,
                                        &mut session,
                                        self.scan.clone(),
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
    limits: SigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    scan_begin_admission(
        crate::branch_admission::RoundAdmission::Exact(policy),
        limits,
    )
}

pub(crate) fn scan_begin_supported(
    network: vault_core::NetworkId,
    limits: SigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    scan_begin_admission(
        crate::branch_admission::RoundAdmission::Supported(network),
        limits,
    )
}

fn scan_begin_admission(
    policy: crate::branch_admission::RoundAdmission,
    limits: SigningRoundLimits,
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
                        terminal_cancel: accepted.terminal_cancel.clone(),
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
                    terminal_cancel: accepted.terminal_cancel.clone(),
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
    let reassembler = RoundReassembler::new(lifetime);
    let collecting = RoundIntakePhase::Collecting(RoundIntakeCollecting {
        context: RoundIntakeContext {
            scan: scan.clone(),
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

pub(crate) fn adopt_unified_supported_locked(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    neutral: VaultNativeToken,
    limits: SigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    let now = Instant::now();
    unified_scan_api::validate_transfer_locked(viewing, session, &neutral, now)?;
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let scan = unified_scan_api::fresh_handle_distinct_from(&[&neutral])?;
    let request_retire = unified_scan_api::fresh_handle_distinct_from(&[&neutral, &scan])?;
    let terminal_cancel =
        unified_scan_api::fresh_handle_distinct_from(&[&neutral, &scan, &request_retire])?;
    let unified = unified_scan_api::take_transfer_locked(session, neutral);
    let reassembler = RoundReassembler::new(unified.lifetime);
    let lifetime = unified.lifetime;
    let selection = unified.selection;
    let collecting = RoundIntakePhase::Collecting(RoundIntakeCollecting {
        context: RoundIntakeContext {
            scan: scan.clone(),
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
pub(crate) fn replay_unified_first_fragment(
    scan: &RoundScanHandle,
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
    scan: &RoundScanHandle,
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
                let cleanup =
                    begin_stage_rollback_locked(&mut viewing, &mut session, scan.0.clone())?;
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
            scan: collecting.context.scan.clone(),
            request_retire: collecting.context.request_retire.clone(),
            terminal_cancel: collecting.context.terminal_cancel.clone(),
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
        RoundReceived::Pending {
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
        RoundReceived::Duplicate {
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
        RoundReceived::Complete(request) => {
            context.progress = completed_progress(context.progress)?;
            let request_identity = request.identity()?;
            (
                RoundScanFrameStatus::RequestReady {
                    unique_fragments: context.progress.unique,
                    expected_fragments: context.progress.expected,
                },
                RoundIntakePhase::AwaitingCameraStop(RoundIntakeDecoded {
                    context,
                    request,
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

pub fn scan_status(scan: &RoundScanHandle) -> Result<RoundScanStatus, VaultNativeStatus> {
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
            RoundStagePhase::Preparing(value) if value.intake_scan.as_ref() == Some(&scan.0) => (
                RoundScanPhase::Preparing,
                value.deadline.min(staging.predecessor.value.deadline),
                value.intake_progress,
            ),
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Active(active) => match &active.phase {
            ActiveRoundPhase::Preparing(value) if value.intake_scan.as_ref() == Some(&scan.0) => (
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

pub fn camera_stopped(scan: &RoundScanHandle) -> Result<RoundHiddenResult, VaultNativeStatus> {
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
        let scan = decoded.context.scan.clone();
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
        hidden: RoundHiddenHandle(scan.0.clone()),
        lifetime_kind: selected_lifetime.kind(),
        remaining_ms: selected_lifetime.remaining_ms(),
    })
}

pub fn acknowledge_hidden(
    hidden: &RoundHiddenHandle,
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
            let scan = decoded.context.scan.clone();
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
        let replay_scan = decoded.context.scan.clone();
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
                handle: predecessor.value.handle.clone(),
                acknowledgement: predecessor.value.acknowledgement.clone(),
            };
            session.state = SessionState::Round(Box::new(RoundSession::Responded(predecessor)));
            return Ok(RoundHiddenOutcome::Replay(RoundReplayResult {
                response,
                lifetime_kind: predecessor_lifetime.kind(),
                remaining_ms: predecessor_lifetime.remaining_ms(),
            }));
        }
        let preparing = RoundPreparing {
            handle: handle.clone(),
            request_retire: decoded.context.request_retire.clone(),
            terminal_cancel: decoded.context.terminal_cancel.clone(),
            request: decoded.request_identity,
            opened_at: decoded.context.opened_at,
            deadline: decoded.context.deadline,
            lifetime: decoded.context.lifetime,
            generation: decoded.context.generation,
            intake_scan: Some(hidden.0.clone()),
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
        intake_scan: Some(hidden.0.clone()),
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

pub fn cancel_intake(scan: &RoundScanHandle) -> Result<(), VaultNativeStatus> {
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
                RoundStagePhase::Preparing(value) => value.intake_scan.as_ref() == Some(&scan.0),
                RoundStagePhase::Closing(value) => value.scan == scan.0,
            })
        );
        if is_exact_stage {
            let workers_pending = viewing.round.worker_count() != 0;
            Some((
                begin_stage_rollback_locked(&mut viewing, &mut session, scan.0.clone())?,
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
                        &value.context.request_retire
                    }
                    RoundIntakePhase::Receiving(value) if value.scan == scan.0 => {
                        &value.request_retire
                    }
                    RoundIntakePhase::AwaitingCameraStop(value)
                    | RoundIntakePhase::AwaitingHiddenAcknowledgement(value)
                        if value.context.scan == scan.0 =>
                    {
                        &value.context.request_retire
                    }
                    _ => return Err(VaultNativeStatus::InvalidHandle),
                },
                RoundSession::Active(active) => match &active.phase {
                    ActiveRoundPhase::Preparing(value)
                        if value.intake_scan.as_ref() == Some(&scan.0) =>
                    {
                        &value.request_retire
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
                if !matches!(&closing.owner, ClosingRoundOwner::Intake(current) if current == &scan.0)
                    || closing.intent != ClosingIntent::RequestLoss
                {
                    return Err(VaultNativeStatus::InvalidHandle);
                }
                &closing.request_retire
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        let retirement = match viewing.round.closing.as_ref() {
            Some(closing)
                if matches!(&closing.owner, ClosingRoundOwner::Intake(current) if current == &scan.0)
                    && &closing.request_retire == request_retire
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

#[cfg(test)]
mod qr_boundary_vectors {
    use super::*;

    #[test]
    fn shared_combined_pczt_and_child_vectors_keep_resource_status() {
        let fixture = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/qr-transport-boundaries.tsv"
        ))
        .unwrap();
        let mut checked = 0;
        for line in fixture.lines().filter(|line| !line.starts_with('#')) {
            let fields: Vec<_> = line.split('\t').collect();
            assert_eq!(fields.len(), 7);
            if !matches!(fields[1], "combined_pczt" | "children") {
                continue;
            }
            let body = hex::decode(fields[6]).unwrap();
            let result = SigningRoundRequest::decode(&body);
            if fields[4] == "complete" {
                assert!(result.is_ok(), "{}", fields[0]);
            } else {
                assert_eq!(fields[4], "resource_limit");
                assert_eq!(
                    map_receive("ur:vv-round-request/", result.unwrap_err()),
                    VaultNativeStatus::ResourceLimit,
                    "{}",
                    fields[0]
                );
            }
            checked += 1;
        }
        assert_eq!(checked, 4);
    }
}
