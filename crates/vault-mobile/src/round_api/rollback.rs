//! Staged replacement rollback, exact-owner guards and deferred cleanup.

use super::*;

pub(super) enum StageRollbackCleanup {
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

pub(super) struct CountedStageRollbackPayload {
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

pub(super) fn begin_stage_rollback_locked(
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
    if viewing.scans.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let accepted_current = viewing
        .scans
        .round
        .accepted
        .as_ref()
        .is_some_and(|accepted| {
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
    if !accepted_current {
        let retirement =
            retire_for_lifecycle(viewing, session)?.ok_or(VaultNativeStatus::Internal)?;
        let expected = viewing
            .scans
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
    let RoundStagingSession { predecessor, phase } = *staging;
    let expected = RoundStageClosing {
        scan: expected_scan,
        request_retire: stage_phase_request_retire(&phase).clone(),
        generation: predecessor.value.generation,
        predecessor_handle: predecessor.value.handle.clone(),
        predecessor_acknowledgement: predecessor.value.acknowledgement.clone(),
        predecessor_request_retire: predecessor.value.request_retire.clone(),
        predecessor_terminal_cancel: predecessor.value.terminal_cancel.clone(),
    };
    session.state = SessionState::Round(Box::new(RoundSession::Staging(Box::new(
        RoundStagingSession {
            predecessor,
            phase: RoundStagePhase::Closing(expected.clone()),
        },
    ))));
    Ok(StageRollbackCleanup::Stage {
        payload: Box::new(CountedStageRollbackPayload::new(phase, cleanup_claim)),
        expected,
    })
}

pub(super) struct CountedDetachedStaging {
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
    published: &Arc<PublishedRequest>,
) -> bool {
    viewing.scans.round.closing.is_none()
        && viewing
            .scans
            .round
            .accepted
            .as_ref()
            .is_some_and(|accepted| !Arc::ptr_eq(&accepted.accepted, published))
}

fn finish_stage_rollback(
    expected: &RoundStageClosing,
) -> Result<StageRollbackFinish, VaultNativeStatus> {
    let mut viewing = viewing_api::healthy_lock()?;
    if viewing.scans.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if viewing.scans.round.worker_count() != 0 {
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
    let current = viewing
        .scans
        .round
        .accepted
        .as_ref()
        .is_some_and(|accepted| {
            accepted.is_current(&viewing)
                && accepted.request_retire == staging.predecessor.value.request_retire
                && accepted.terminal_cancel == staging.predecessor.value.terminal_cancel
                && Arc::ptr_eq(&accepted.accepted, &staging.predecessor.published)
        });
    if !current {
        let retirement = retire_for_lifecycle(&mut viewing, &mut session)?;
        let marker = viewing
            .scans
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
    let Some(current) = viewing.scans.round.closing.as_ref() else {
        return Ok(false);
    };
    if current.generation != expected.generation
        || current.request_retire != expected.request_retire
        || current.terminal_cancel != expected.predecessor_terminal_cancel
    {
        return Ok(false);
    }
    if viewing.scans.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    Ok(viewing.scans.round.clear_matched_marker_if_drained())
}

pub(super) fn finalize_stage_cleanup(
    expected: RoundStageClosing,
) -> Result<bool, VaultNativeStatus> {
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

pub(super) struct ExactStageGuard {
    scan: VaultNativeToken,
    handle: VaultNativeToken,
    request: RoundRequestIdentity,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    opened_at: Instant,
    generation: u64,
    predecessor_handle: VaultNativeToken,
    predecessor_acknowledgement: VaultNativeToken,
    predecessor_request_retire: VaultNativeToken,
    predecessor_terminal_cancel: VaultNativeToken,
    predecessor_generation: u64,
    predecessor_published: Option<Arc<PublishedRequest>>,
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
    pub(super) fn new(
        scan: VaultNativeToken,
        handle: VaultNativeToken,
        claim: RoundWorkerClaim,
    ) -> Result<Self, VaultNativeStatus> {
        Self::new_retaining_claim(scan, handle, &mut Some(claim))
    }

    // The caller retains its counted claim through every fallible check. Only
    // a successfully constructed guard takes custody of it.
    pub(super) fn new_retaining_claim(
        scan: VaultNativeToken,
        handle: VaultNativeToken,
        claim: &mut Option<RoundWorkerClaim>,
    ) -> Result<Self, VaultNativeStatus> {
        if claim.is_none() {
            return Err(VaultNativeStatus::Internal);
        }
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
            .scans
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
            generation: preparing.generation,
            predecessor_handle: staging.predecessor.value.handle.clone(),
            predecessor_acknowledgement: staging.predecessor.value.acknowledgement.clone(),
            predecessor_request_retire: staging.predecessor.value.request_retire.clone(),
            predecessor_terminal_cancel: staging.predecessor.value.terminal_cancel.clone(),
            predecessor_generation: staging.predecessor.value.generation,
            predecessor_published: Some(Arc::clone(&staging.predecessor.published)),
            predecessor_response: Some(Arc::clone(&staging.predecessor.value.response)),
            selected_identity: Some(Arc::clone(selected_identity)),
            origin: accepted.origin,
            claim: claim.take(),
            armed: true,
        })
    }

    pub(super) fn claim(&self) -> &RoundWorkerClaim {
        self.claim.as_ref().expect("stage guard retains claim")
    }

    pub(super) fn disarm(mut self) -> RoundWorkerClaim {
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
            let current = viewing.scans.round.closing.is_none()
                && self.generation == viewing.selection.generation
                && staging.predecessor.value.generation == viewing.selection.generation
                && viewing
                    .scans
                    .round
                    .accepted
                    .as_ref()
                    .is_some_and(|accepted| {
                        accepted.generation == viewing.selection.generation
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
            if !current {
                let retirement = retire_for_lifecycle(&mut viewing, &mut session)
                    .ok()
                    .flatten()?;
                let expected = viewing
                    .scans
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
