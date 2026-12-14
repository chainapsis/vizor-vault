//! Decode-before-commit handoff in the existing round owner. Native consumers
//! switch to this boundary together; the automatic entry remains during stacking.

use super::*;

/// Stops at an immutable candidate after the existing camera/hidden fences.
/// Neither this capability nor its snapshot grants review/approval authority.
pub fn prepare_hidden(
    hidden: &RoundHiddenHandle,
) -> Result<RoundPreparationOutcome, VaultNativeStatus> {
    match intake::acknowledge_hidden_mode(hidden, true)? {
        intake::HiddenCompletion::Prepared(value) => Ok(RoundPreparationOutcome::Prepared(value)),
        intake::HiddenCompletion::Replay(value) => Ok(RoundPreparationOutcome::Replay(value)),
        intake::HiddenCompletion::Committed(_, _) => unreachable!("deferred commit entry"),
    }
}

pub(super) fn check_predecessor(
    viewing: &viewing_api::ViewingOwner,
    staging: &RoundStagingSession,
    classification: RoundRequestClassification,
    terminal: &VaultNativeToken,
    request: RoundRequestIdentity,
) -> Result<(), VaultNativeStatus> {
    let accepted = viewing
        .round
        .accepted
        .as_ref()
        .ok_or(VaultNativeStatus::ViewingStale)?;
    let predecessor = &staging.predecessor;
    if accepted.delivery != RoundDeliveryState::AwaitingExplicitAcknowledgement
        || !accepted.is_current(viewing)
        || !Arc::ptr_eq(&accepted.accepted, &predecessor.published)
        || accepted.request_retire != predecessor.value.request_retire
        || accepted.terminal_cancel != predecessor.value.terminal_cancel
        || predecessor.value.generation != viewing.generation
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if intake::classify_staged_request(predecessor, request)? != classification {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    match classification {
        RoundRequestClassification::Successor if terminal == &predecessor.value.terminal_cancel => {
            Ok(())
        }
        RoundRequestClassification::Replacement
            if terminal != &predecessor.value.terminal_cancel =>
        {
            Ok(())
        }
        _ => Err(VaultNativeStatus::BindingMismatch),
    }
}

fn preparing(round: &RoundSession) -> Result<&RoundPreparing, VaultNativeStatus> {
    match round {
        RoundSession::Active(active) => match &active.phase {
            ActiveRoundPhase::Preparing(value) => Ok(value),
            ActiveRoundPhase::Reviewing(_)
            | ActiveRoundPhase::Approving(_)
            | ActiveRoundPhase::Authorizing(_)
            | ActiveRoundPhase::Signing(_) => Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Staging(stage) => match &stage.phase {
            RoundStagePhase::Preparing(value) => Ok(value),
            RoundStagePhase::Closing(_) => Err(VaultNativeStatus::Pending),
            RoundStagePhase::Intake(_) => Err(VaultNativeStatus::InvalidHandle),
        },
        _ => Err(VaultNativeStatus::InvalidHandle),
    }
}

fn current_candidate<'a>(
    viewing: &viewing_api::ViewingOwner,
    round: &'a RoundSession,
    token: &RoundCandidateHandle,
) -> Result<(&'a RoundPreparing, &'a RoundPreparedCandidate), VaultNativeStatus> {
    let value = preparing(round)?;
    let candidate = value
        .candidate
        .as_deref()
        .ok_or(VaultNativeStatus::Pending)?;
    if candidate.token != token.0 {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    if viewing
        .round
        .abort_receipt
        .as_ref()
        .is_some_and(|receipt| receipt.candidate == token.0)
    {
        return Err(VaultNativeStatus::Pending);
    }
    if value.generation != viewing.generation
        || viewing.round.closing.is_some()
        || viewing_api::selection_mutation_pending(viewing)
        || viewing_api::selected_origin(viewing) != Some(candidate.origin)
        || !viewing_api::selected_identity(viewing)
            .is_some_and(|identity| Arc::ptr_eq(&identity, &candidate.identity))
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    candidate.binding.experimental.check()?;
    if candidate.binding.request != value.request
        || candidate.review.binding != candidate.binding.review
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    match round {
        RoundSession::Active(active)
            if candidate.predecessor.is_none()
                && candidate.classification == RoundRequestClassification::Ordinary
                && active.is_current(viewing) => {}
        RoundSession::Staging(stage) => {
            check_predecessor(
                viewing,
                stage,
                candidate.classification,
                &value.terminal_cancel,
                value.request,
            )?;
            if !candidate
                .predecessor
                .as_ref()
                .is_some_and(|anchor| anchor.matches(&stage.predecessor))
            {
                return Err(VaultNativeStatus::ViewingStale);
            }
        }
        _ => return Err(VaultNativeStatus::ViewingStale),
    }
    Ok((value, candidate))
}

/// Borrows the exact validated bytes under the same counted-worker lifetime as
/// committed review snapshots. Commit waits for the borrow's actual drop.
pub fn prepared_review(
    token: &RoundCandidateHandle,
) -> Result<RoundReviewSnapshot, VaultNativeStatus> {
    let mut viewing = viewing_api::healthy_lock()?;
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let SessionState::Round(round) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    let (_, candidate) = current_candidate(&viewing, round, token)?;
    let data = Arc::clone(&candidate.review);
    let identity = Arc::clone(&candidate.identity);
    let claim = arm_worker(&mut viewing, identity, None)?;
    Ok(RoundReviewSnapshot {
        data: Some(data),
        claim: Some(claim),
    })
}

impl RoundCommitReceipt {
    fn begin(&self) -> RoundBegin {
        RoundBegin {
            review: RoundReviewHandle(self.review.clone()),
            request_retire: RoundRequestRetireToken(self.request_retire.clone()),
            terminal_cancel: RoundTerminalCancelToken(self.terminal_cancel.clone()),
        }
    }

    fn is_current(&self, viewing: &viewing_api::ViewingOwner, session: &SessionOwner) -> bool {
        if self.generation != viewing.generation
            || viewing.round.closing.is_some()
            || viewing_api::selection_mutation_pending(viewing)
            || viewing_api::selected_origin(viewing) != Some(self.origin)
            || !viewing_api::selected_identity(viewing)
                .is_some_and(|selected| self.identity.ptr_eq(&Arc::downgrade(&selected)))
        {
            return false;
        }
        // Once another stage starts, its predecessor receipt is no longer an
        // in-flight handoff and can never cancel that later stage.
        let SessionState::Round(round) = &session.state else {
            return false;
        };
        match round.as_ref() {
            RoundSession::Active(active) if active.is_current(viewing) => {
                round.request_retire() == &self.request_retire
                    && round.terminal_cancel() == Some(&self.terminal_cancel)
            }
            RoundSession::Responded(value) => {
                value.value.request_retire == self.request_retire
                    && value.value.terminal_cancel == self.terminal_cancel
                    && value.value.binding == self.binding
                    && viewing.round.accepted.as_ref().is_some_and(|accepted| {
                        accepted.is_current(viewing)
                            && Arc::ptr_eq(&accepted.accepted, &value.published)
                    })
            }
            _ => false,
        }
    }
}

/// Returns the one exact pending/committed handoff. A stale/retired candidate
/// returns an error, never an old receipt or a reconstructed predecessor.
pub fn prepared_state(
    token: &RoundCandidateHandle,
) -> Result<RoundPreparedState, VaultNativeStatus> {
    let viewing = viewing_api::healthy_lock()?;
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    if let Some(receipt) = &viewing.round.abort_receipt
        && receipt.candidate == token.0
    {
        return receipt.state(&viewing, &session);
    }
    if let Some(receipt) = &viewing.round.commit_receipt
        && receipt.candidate == token.0
        && receipt.is_current(&viewing, &session)
    {
        receipt.binding.experimental.check()?;
        return if receipt.settled {
            Ok(RoundPreparedState::Committed(receipt.begin()))
        } else {
            Err(VaultNativeStatus::Pending)
        };
    }
    let SessionState::Round(round) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    current_candidate(&viewing, round, token)?;
    Ok(RoundPreparedState::Prepared)
}

/// Commits exactly the bytes native decoded. Policy and transaction facts are
/// immutable in the prepared request; selection, policy epoch and predecessor
/// authority are rechecked here. No presentation timer or action lease is added.
pub fn commit_prepared(
    token: &RoundCandidateHandle,
    observed: &[u8; 32],
) -> Result<RoundBegin, VaultNativeStatus> {
    let (predecessor, retired_accepted, claim, result) = {
        let mut viewing = viewing_api::healthy_lock()?;
        if viewing.round.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        if let Some(receipt) = &viewing.round.commit_receipt
            && receipt.candidate == token.0
            && receipt.is_current(&viewing, &session)
        {
            if receipt.binding.review.as_bytes() != observed {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            receipt.binding.experimental.check()?;
            return if receipt.settled {
                Ok(receipt.begin())
            } else {
                Err(VaultNativeStatus::Pending)
            };
        }
        let SessionState::Round(round) = &session.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let (value, candidate) = current_candidate(&viewing, round, token)?;
        if candidate.binding.review.as_bytes() != observed {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        if viewing.round.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        if viewing.round.workers_pending() {
            return Err(VaultNativeStatus::Pending);
        }
        let identity = Arc::clone(&candidate.identity);
        let origin = candidate.origin;
        let classification = candidate.classification;
        let scan = value
            .intake_scan
            .clone()
            .ok_or(VaultNativeStatus::Internal)?;
        let claim = arm_worker(&mut viewing, Arc::clone(&identity), None)?;
        let state = std::mem::replace(&mut session.state, SessionState::Idle);
        let SessionState::Round(round) = state else {
            unreachable!("validated candidate owner");
        };
        let (mut value, predecessor, lineage) = match *round {
            RoundSession::Active(active) => {
                let ActiveRoundPhase::Preparing(value) = active.phase else {
                    unreachable!("validated preparing owner");
                };
                (value, None, active.lineage)
            }
            RoundSession::Staging(stage) => {
                let RoundStagePhase::Preparing(value) = stage.phase else {
                    unreachable!("validated preparing stage");
                };
                let lineage = if classification == RoundRequestClassification::Successor {
                    ActiveLineage::Continuation(ContinuationAnchor {
                        accepted: Arc::clone(&stage.predecessor.published),
                        selected_identity: identity,
                        generation: value.generation,
                        origin,
                        terminal_cancel: value.terminal_cancel.clone(),
                    })
                } else {
                    ActiveLineage::RoundZero
                };
                (value, Some(stage.predecessor), lineage)
            }
            _ => unreachable!("validated candidate owner"),
        };
        let candidate = *value
            .candidate
            .take()
            .expect("validated prepared candidate");
        let retired_accepted = if predecessor.is_some() {
            if classification == RoundRequestClassification::Replacement {
                viewing.round.accepted.take()
            } else {
                viewing
                    .round
                    .accepted
                    .as_mut()
                    .expect("validated predecessor")
                    .delivery = RoundDeliveryState::ContinuationEligible;
                None
            }
        } else {
            None
        };
        let receipt = RoundCommitReceipt {
            candidate: candidate.token,
            scan,
            review: value.handle.clone(),
            request_retire: value.request_retire.clone(),
            terminal_cancel: value.terminal_cancel.clone(),
            binding: candidate.binding,
            generation: value.generation,
            origin,
            identity: Arc::downgrade(&candidate.identity),
            settled: false,
        };
        let result = receipt.begin();
        viewing.round.commit_receipt = Some(receipt);
        session.state = SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
            lineage,
            phase: ActiveRoundPhase::Reviewing(Box::new(RoundReviewing {
                handle: value.handle,
                request_retire: value.request_retire,
                terminal_cancel: value.terminal_cancel,
                opened_at: value.opened_at,
                generation: value.generation,
                binding: candidate.binding,
                prepared: candidate.prepared,
                review: candidate.review,
            })),
        })));
        (predecessor, retired_accepted, claim, result)
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    drop(predecessor);
    drop(retired_accepted);
    drop(claim);
    let mut viewing = viewing_api::healthy_lock()?;
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let receipt = viewing
        .round
        .commit_receipt
        .as_ref()
        .ok_or(VaultNativeStatus::ViewingStale)?;
    if receipt.candidate != token.0 || !receipt.is_current(&viewing, &session) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    viewing
        .round
        .commit_receipt
        .as_mut()
        .expect("validated commit receipt")
        .settled = true;
    Ok(result)
}

/// Aborts a pending candidate, or terminally retires that exact committed
/// handoff when result delivery failed. It never rolls back a committed owner.
pub fn abort_prepared(token: &RoundCandidateHandle) -> Result<bool, VaultNativeStatus> {
    enum Cleanup {
        Scan(VaultNativeToken),
        Stage(RoundStageClosing),
    }
    let cleanup = {
        let mut viewing = viewing_api::healthy_lock()?;
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        if let Some(receipt) = &viewing.round.abort_receipt
            && receipt.candidate == token.0
        {
            if let Ok(RoundPreparedState::Aborted { retained }) = receipt.state(&viewing, &session)
            {
                return Ok(retained);
            }
            if receipt.generation != viewing.generation {
                return Err(VaultNativeStatus::ViewingStale);
            }
            if let SessionState::Round(round) = &session.state
                && let RoundSession::Staging(stage) = round.as_ref()
                && let RoundStagePhase::Closing(closing) = &stage.phase
                && closing.scan == receipt.scan
                && closing.request_retire == receipt.request_retire
            {
                Cleanup::Stage(closing.clone())
            } else {
                Cleanup::Scan(receipt.scan.clone())
            }
        } else if let Some(receipt) = &viewing.round.commit_receipt
            && receipt.candidate == token.0
            && receipt.is_current(&viewing, &session)
        {
            Cleanup::Scan(receipt.scan.clone())
        } else {
            let SessionState::Round(round) = &session.state else {
                return Err(VaultNativeStatus::InvalidHandle);
            };
            let (value, candidate) = current_candidate(&viewing, round, token)?;
            let scan = value
                .intake_scan
                .clone()
                .ok_or(VaultNativeStatus::Internal)?;
            let predecessor = match round.as_ref() {
                RoundSession::Staging(stage) => {
                    Some(RoundFramePredecessorAnchor::new(&stage.predecessor))
                }
                _ => None,
            };
            viewing.round.abort_receipt = Some(RoundAbortReceipt {
                candidate: token.0.clone(),
                scan: scan.clone(),
                generation: value.generation,
                origin: candidate.origin,
                identity: Arc::downgrade(&candidate.identity),
                predecessor,
                request_retire: value.request_retire.clone(),
                terminal_cancel: value.terminal_cancel.clone(),
                terminal: false,
            });
            Cleanup::Scan(scan)
        }
    };
    match cleanup {
        Cleanup::Scan(scan) => cancel_intake(&RoundScanHandle(scan))?,
        Cleanup::Stage(expected) => {
            if !finalize_stage_cleanup(expected)? {
                return Err(VaultNativeStatus::Pending);
            }
        }
    }
    match prepared_state(token)? {
        RoundPreparedState::Aborted { retained } => Ok(retained),
        _ => Err(VaultNativeStatus::Internal),
    }
}

impl RoundAbortReceipt {
    fn state(
        &self,
        viewing: &viewing_api::ViewingOwner,
        session: &SessionOwner,
    ) -> Result<RoundPreparedState, VaultNativeStatus> {
        if self.generation != viewing.generation
            || viewing_api::selected_origin(viewing) != Some(self.origin)
            || !viewing_api::selected_identity(viewing)
                .is_some_and(|identity| self.identity.ptr_eq(&Arc::downgrade(&identity)))
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if viewing.round.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        if viewing.round.workers_pending() {
            return Err(VaultNativeStatus::Pending);
        }
        match &session.state {
            SessionState::Idle if viewing.round.closing.is_none() => {
                Ok(RoundPreparedState::Aborted { retained: false })
            }
            SessionState::Idle
                if viewing.round.closing.as_ref().is_some_and(|closing| {
                    closing.request_retire == self.request_retire
                        && closing.terminal_cancel == self.terminal_cancel
                }) =>
            {
                Err(VaultNativeStatus::Pending)
            }
            SessionState::Round(round) => match round.as_ref() {
                RoundSession::Responded(value)
                    if !self.terminal
                        && self
                            .predecessor
                            .as_ref()
                            .is_some_and(|anchor| anchor.matches(value))
                        && viewing.round.accepted.as_ref().is_some_and(|accepted| {
                            accepted.is_current(viewing)
                                && accepted.delivery
                                    == RoundDeliveryState::AwaitingExplicitAcknowledgement
                                && Arc::ptr_eq(&accepted.accepted, &value.published)
                        }) =>
                {
                    Ok(RoundPreparedState::Aborted { retained: true })
                }
                RoundSession::Staging(stage)
                    if stage_phase_scan(&stage.phase) == Some(&self.scan) =>
                {
                    Err(VaultNativeStatus::Pending)
                }
                RoundSession::Active(active) if matches!(&active.phase, ActiveRoundPhase::Preparing(value) if value.intake_scan.as_ref() == Some(&self.scan)) => {
                    Err(VaultNativeStatus::Pending)
                }
                _ => Err(VaultNativeStatus::InvalidHandle),
            },
            _ => Err(VaultNativeStatus::InvalidHandle),
        }
    }
}

impl RoundRuntime {
    /// Retirement erases the successful receipt. Retain only the exact cleanup
    /// alias while its detached work drains; it can never report committed.
    pub(super) fn retire_prepared_receipt(&mut self) {
        if let Some(receipt) = self.commit_receipt.take() {
            self.abort_receipt = Some(RoundAbortReceipt {
                candidate: receipt.candidate,
                scan: receipt.scan,
                generation: receipt.generation,
                origin: receipt.origin,
                identity: receipt.identity,
                predecessor: None,
                request_retire: receipt.request_retire,
                terminal_cancel: receipt.terminal_cancel,
                terminal: true,
            });
        }
    }
}

// Called under Viewing -> Session locks by exact original-scan cancellation.
pub(super) fn committed_scan_terminal(
    viewing: &viewing_api::ViewingOwner,
    session: &SessionOwner,
    scan: &VaultNativeToken,
) -> Option<VaultNativeToken> {
    viewing
        .round
        .commit_receipt
        .as_ref()
        .filter(|receipt| &receipt.scan == scan && receipt.is_current(viewing, session))
        .map(|receipt| receipt.terminal_cancel.clone())
        .or_else(|| {
            viewing
                .round
                .abort_receipt
                .as_ref()
                .filter(|receipt| {
                    &receipt.scan == scan
                        && receipt.terminal
                        && viewing.round.closing.as_ref().is_some_and(|closing| {
                            closing.request_retire == receipt.request_retire
                                && closing.terminal_cancel == receipt.terminal_cancel
                                && closing.generation == receipt.generation
                        })
                })
                .map(|receipt| receipt.terminal_cancel.clone())
        })
}
