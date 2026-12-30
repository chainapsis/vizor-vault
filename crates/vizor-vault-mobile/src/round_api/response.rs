use super::*;

/// The first display also settles the approval window: signing that ended after
/// it, with the phone asleep meanwhile, shows nothing.
pub fn redisplay(
    handle: &RoundResponseHandle,
    now_ms: u64,
) -> Result<RoundResponseSnapshot, VaultNativeStatus> {
    validate_now_ms(now_ms)?;
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let (response, claim, first_display_deadline) = {
        let mut viewing = viewing_api::healthy_lock()?;
        viewing.scans.round.clock.observe(now_ms);
        let accepted = viewing
            .scans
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
        if value.generation != viewing.selection.generation
            || value.response.geometry.canonical_bytes
                != value.response.response.canonical_response().len()
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let first_display_deadline = value.undisplayed;
        if let Some(deadline) = first_display_deadline {
            viewing.scans.round.clock.check(deadline)?;
        }
        let response = Arc::clone(&value.response);
        let claim = arm_worker(&mut viewing, identity, None)?;
        (response, claim, first_display_deadline)
    };
    let worker = RedisplayWorker::new(response, claim);
    let mut bytes = Zeroizing::new(Vec::new());
    bytes
        .try_reserve_exact(worker.response().metadata.len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    bytes.extend_from_slice(&worker.response().metadata);
    #[cfg(test)]
    pause_before_redisplay_fence_for_test();
    {
        let viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .scans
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
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let SessionState::Round(round) = &mut session.state else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        let responded = match round.as_mut() {
            RoundSession::Responded(responded) => responded,
            RoundSession::Staging(staging) => &mut staging.predecessor,
            _ => return Err(VaultNativeStatus::ViewingStale),
        };
        if !Arc::ptr_eq(&responded.published, &accepted.accepted) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let current = &mut responded.value;
        if current.handle != handle.handle
            || current.acknowledgement != handle.acknowledgement
            || !Arc::ptr_eq(&current.response, worker.response())
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        // A lifecycle clock update or a concurrent first display may have
        // occurred while copying metadata. This worker still owes its deadline.
        if let Some(deadline) = first_display_deadline {
            viewing.scans.round.clock.check(deadline)?;
        }
        current.undisplayed = None;
    };
    let claim = worker.into_claim();
    Ok(RoundResponseSnapshot {
        data: Some(bytes),
        claim: Some(claim),
    })
}

pub fn response_frame(
    handle: &RoundResponseHandle,
    index: usize,
) -> Result<RoundResponseFrameSnapshot, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    let (response, claim, frame_count) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .scans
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
        if value.generation != viewing.selection.generation
            || value.response.geometry.canonical_bytes
                != value.response.response.canonical_response().len()
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        if value.undisplayed.is_some() {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let (_, frame_count, _) = display::ResponseSchedule::for_response(
            value.response.response.response(),
            value.response.geometry.canonical_bytes,
        )
        .map_err(|_| VaultNativeStatus::ResponseLimit)?
        .slot(index)
        .ok_or(VaultNativeStatus::InvalidInput)?;
        let response = Arc::clone(&value.response);
        let claim = arm_worker(&mut viewing, identity, None)?;
        (response, claim, frame_count)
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
    let frame = worker
        .response()
        .response
        .frame(expected, index)
        .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    #[cfg(test)]
    pause_before_redisplay_fence_for_test();
    {
        let viewing = viewing_api::healthy_lock()?;
        let accepted = viewing
            .scans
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
        if current.handle != handle.handle
            || current.acknowledgement != handle.acknowledgement
            || !Arc::ptr_eq(&current.response, worker.response())
            || current.response.geometry != worker.response().geometry
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
    };
    let claim = worker.into_claim();
    Ok(RoundResponseFrameSnapshot {
        frame: Some(frame),
        claim: Some(claim),
        index,
        frame_count,
    })
}

pub fn mark_delivery_lost(
    handle: &RoundResponseHandle,
) -> Result<RoundDeliveryState, VaultNativeStatus> {
    let (retirement, pending) = {
        let mut viewing = viewing_api::healthy_lock()?;
        let generation = viewing.selection.generation;
        let worker_pending = viewing.scans.round.worker_count() != 0;
        let accepted = viewing
            .scans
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
        if viewing.scans.round.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        if worker_pending {
            viewing
                .scans
                .round
                .accepted
                .as_mut()
                .expect("validated accepted round")
                .delivery = RoundDeliveryState::DeliveryLost;
            (None, true)
        } else {
            RoundRetirement::preflight(&viewing.scans.round)?;
            let retired_session = std::mem::replace(&mut session.state, SessionState::Idle);
            let accepted = viewing
                .scans
                .round
                .accepted
                .as_mut()
                .expect("validated accepted round");
            accepted.delivery = RoundDeliveryState::DeliveryLost;
            let retired_identity = accepted.selected_identity.take();
            (
                Some(RoundRetirement::new_preflighted(
                    &mut viewing.scans.round,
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
/// treating an already-published response as unaccepted. Before publication this
/// retires the request; after publication it retains the response identity as
/// `DeliveryLost` until an explicit terminal logical-operation cancel.
pub fn conceal_request(token: &RoundRequestRetireToken) -> Result<(), VaultNativeStatus> {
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
                    RoundSession::Staging(staging) => stage_phase_scan(&staging.phase)
                        .cloned()
                        .ok_or(VaultNativeStatus::InvalidHandle)?,
                    _ => unreachable!(),
                },
                _ => unreachable!(),
            };
            let workers_pending = viewing.scans.round.worker_count() != 0;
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
                .scans
                .round
                .closing
                .as_ref()
                .map(|closing| &closing.request_retire),
            _ => None,
        };
        if live_token != Some(&token.0) {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let retirement = match viewing.scans.round.closing.as_ref() {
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
        RoundRetirementTransaction::exact(&viewing.scans.round, retirement)?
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

pub fn terminal_cancel(token: &RoundTerminalCancelToken) -> Result<(), VaultNativeStatus> {
    let retirement = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let already_closing = if let Some(closing) = viewing.scans.round.closing.as_ref() {
            if closing.terminal_cancel != token.0 {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            true
        } else {
            let live_token = viewing
                .scans
                .round
                .accepted
                .as_ref()
                .map(|owner| &owner.terminal_cancel)
                .or_else(|| match &session.state {
                    SessionState::Round(round) => round.terminal_cancel(),
                    _ => None,
                });
            if live_token != Some(&token.0) {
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
                .scans
                .round
                .closing
                .as_ref()
                .ok_or(VaultNativeStatus::Internal)?;
            if let Some(accepted) = viewing.scans.round.accepted.as_ref()
                && (accepted.terminal_cancel != token.0 || marker.generation != accepted.generation)
            {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            if viewing.scans.round.worker_faulted() {
                return Err(VaultNativeStatus::Internal);
            }
            if marker.intent == ClosingIntent::RequestLoss && viewing.scans.round.accepted.is_some()
            {
                RoundRetirement::preflight(&viewing.scans.round)?;
                let accepted = viewing
                    .scans
                    .round
                    .accepted
                    .take()
                    .ok_or(VaultNativeStatus::Internal)?;
                retirement = Some(RoundRetirement::new_preflighted(
                    &mut viewing.scans.round,
                    None,
                    Some(accepted),
                    None,
                ));
            }
            viewing
                .scans
                .round
                .closing
                .as_mut()
                .expect("validated closing marker")
                .intent = ClosingIntent::Terminal;
        }
        RoundRetirementTransaction::exact(&viewing.scans.round, retirement)?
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
