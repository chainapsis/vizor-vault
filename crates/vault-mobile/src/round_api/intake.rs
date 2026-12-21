use super::*;

impl RoundIntakeContext {
    pub(super) fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        self.generation == viewing.selection.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && viewing_api::selected_identity(viewing)
                .is_some_and(|current| Arc::ptr_eq(&current, &self.identity))
            && independent_owner_is_current(viewing)
    }

    pub(super) fn validate_request(
        &self,
        request: RoundRequestIdentity,
    ) -> Result<(), VaultNativeStatus> {
        let account = self.identity.signing_account().account_context();
        if request.network != account.network() {
            return Err(VaultNativeStatus::NetworkMismatch);
        }
        if request.account_commitment != account.account_commitment() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        Ok(())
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
    if request.operation_id == prior.operation_id
        || request.account_commitment != prior.account_commitment
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(RoundRequestClassification::Replacement)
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
    map_receive_bytes(fragment.as_bytes(), error)
}

pub(super) fn map_receive_bytes(bytes: &[u8], error: vault_protocol::Error) -> VaultNativeStatus {
    if matches!(
        error,
        vault_protocol::Error::InvalidUrType | vault_protocol::Error::UnsupportedRequest
    ) {
        match crate::native_ur_message_type(bytes) {
            crate::UR_UNSUPPORTED_PROTOCOL => VaultNativeStatus::UnsupportedVersion,
            crate::UR_RETIRED_PROTOCOL => VaultNativeStatus::RetiredRequest,
            _ => VaultNativeStatus::UnsupportedRequest,
        }
    } else {
        map_intake_transport(error)
    }
}

struct IntakeReceiveWorker {
    scan: VaultNativeToken,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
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
            generation: context.generation,
            origin: context.origin,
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

    fn receive(&mut self, fragment: &[u8]) -> Result<RoundReceived, VaultNativeStatus> {
        let now = Instant::now().saturating_duration_since(self.context().opened_at);
        self.reassembler
            .as_mut()
            .expect("intake worker retains reassembler")
            .receive_bytes(fragment, now)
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
            && self.generation == receiving.generation
            && self.progress == receiving.progress
    }

    fn matches_staged_predecessor(
        &self,
        predecessor: &RoundRespondedSession,
        viewing: &viewing_api::ViewingOwner,
    ) -> bool {
        self.generation == predecessor.value.generation
            && viewing.selection.generation == self.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && self.claim.as_ref().is_some_and(|claim| {
                viewing_api::selected_identity(viewing)
                    .is_some_and(|current| Arc::ptr_eq(&current, claim.identity()))
            })
            && self.terminal_cancel != predecessor.value.terminal_cancel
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
                                    .scans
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
    let mut viewing = viewing_api::healthy_lock()?;
    if viewing.scans.round.closing.is_some()
        || !flow::admits(&viewing)
        || viewing_api::selection_mutation_pending(&viewing)
    {
        return Err(VaultNativeStatus::Pending);
    }
    if viewing.scans.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    viewing_api::camera::register_round_scan(&mut viewing)?;
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let origin = viewing_api::selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?;
    let generation = viewing.selection.generation;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let has_predecessor = match &session.state {
        SessionState::Idle => {
            if viewing.scans.round.accepted.is_some() {
                return Err(VaultNativeStatus::Pending);
            }
            false
        }
        SessionState::Round(round) => {
            let RoundSession::Responded(predecessor) = round.as_ref() else {
                return Err(VaultNativeStatus::Pending);
            };
            let accepted = viewing
                .scans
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
            true
        }
        _ => return Err(VaultNativeStatus::Pending),
    };
    let terminal_cancel = fresh_terminal;
    let reassembler = RoundReassembler::new();
    let collecting = RoundIntakePhase::Collecting(RoundIntakeCollecting {
        context: RoundIntakeContext {
            scan: scan.clone(),
            request_retire,
            terminal_cancel,
            opened_at,
            generation,
            origin,
            identity,
            policy,
            limits,
            progress: RoundScanProgress::default(),
        },
        reassembler,
    });
    // A later scan supersedes the earlier handoff association permanently,
    // including when this new scan subsequently rolls back to its predecessor.
    viewing.scans.round.commit_receipt = None;
    viewing.scans.round.abort_receipt = None;
    if has_predecessor {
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
                phase: RoundStagePhase::Intake(Box::new(collecting)),
            },
        ))));
    } else {
        session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
            RoundIntakeSession { phase: collecting },
        ))));
    }
    let scan_handle = RoundScanHandle(scan);
    let _ = viewing_api::camera::bind_round_scan_to_waiting_slot(&mut viewing, scan_handle.clone());
    Ok(RoundScanBegin {
        scan: scan_handle,
        replacement_candidate: has_predecessor,
    })
}

pub(crate) fn adopt_unified_ticket_supported_locked(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    ticket: u64,
    limits: SigningRoundLimits,
) -> Result<RoundScanBegin, VaultNativeStatus> {
    unified_scan_api::validate_ticket_transfer_locked(viewing, session, ticket)?;
    if !flow::admits(viewing) {
        return Err(VaultNativeStatus::Pending);
    }
    if viewing.scans.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let neutral =
        unified_scan_api::ticket_token(session, ticket).ok_or(VaultNativeStatus::InvalidHandle)?;
    let scan = unified_scan_api::fresh_handle_distinct_from(&[&neutral])?;
    let request_retire = unified_scan_api::fresh_handle_distinct_from(&[&neutral, &scan])?;
    let terminal_cancel =
        unified_scan_api::fresh_handle_distinct_from(&[&neutral, &scan, &request_retire])?;
    let unified = unified_scan_api::take_ticket_transfer_locked(session, ticket);
    viewing.scans.round.commit_receipt = None;
    viewing.scans.round.abort_receipt = None;
    let reassembler = RoundReassembler::new();
    let selection = unified.selection;
    let collecting = RoundIntakePhase::Collecting(RoundIntakeCollecting {
        context: RoundIntakeContext {
            scan: scan.clone(),
            request_retire,
            terminal_cancel,
            opened_at: unified.opened_at,
            generation: selection.generation,
            origin: selection.origin,
            identity: selection.identity,
            policy: crate::branch_admission::RoundAdmission::Supported(selection.network),
            limits,
            progress: RoundScanProgress::default(),
        },
        reassembler,
    });
    session.state = SessionState::Round(Box::new(RoundSession::Intake(Box::new(
        RoundIntakeSession { phase: collecting },
    ))));
    let scan_handle = RoundScanHandle(scan);
    let _ = viewing_api::camera::bind_round_scan(viewing, ticket, scan_handle.clone());
    Ok(RoundScanBegin {
        scan: scan_handle,
        replacement_candidate: false,
    })
}

/// Replays a transferred first fragment exactly once. Any replay failure must
/// synchronously retire the fresh selected owner because its token is not
/// returned to the caller.
pub(crate) fn replay_unified_first_fragment(
    scan: &RoundScanHandle,
    fragment: &[u8],
) -> Result<RoundScanFrameResult, VaultNativeStatus> {
    let replay = catch_unwind(AssertUnwindSafe(|| {
        scan_frame_inner(scan, fragment, false, None)
    }))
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
    scan_frame_inner(scan, fragment.as_bytes(), true, None)
}

pub fn scan_frame_bytes(
    scan: &RoundScanHandle,
    fragment: &[u8],
) -> Result<RoundScanFrameResult, VaultNativeStatus> {
    scan_frame_inner(scan, fragment, true, None)
}

pub(crate) fn scan_frame_bytes_for_epoch(
    scan: &RoundScanHandle,
    fragment: &[u8],
    epoch: Option<u64>,
) -> Result<RoundScanFrameResult, VaultNativeStatus> {
    scan_frame_inner(scan, fragment, true, epoch)
}

fn scan_frame_inner(
    scan: &RoundScanHandle,
    fragment: &[u8],
    camera_gate: bool,
    epoch: Option<u64>,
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
        let RoundIntakePhase::Collecting(collecting) = phase else {
            return Err(VaultNativeStatus::Pending);
        };
        if collecting.context.scan != scan.0 {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if camera_gate {
            #[cfg(test)]
            {
                let _ = viewing_api::camera::ensure_test_round_camera(&mut viewing, scan.clone());
            }
            let reply = viewing_api::camera::scan_frame_reply(&viewing, scan, epoch, false);
            if reply != viewing_api::camera::VAULT_CAMERA_FRAME_PROGRESS
                && reply != viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
            {
                return Ok(RoundScanFrameResult {
                    status: RoundScanFrameStatus::Refused { reply },
                    reply,
                });
            }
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
                let RoundStagingSession { predecessor, phase } = *staging;
                let RoundStagePhase::Intake(phase) = phase else {
                    unreachable!("validated staged collecting intake")
                };
                (*phase, Some(predecessor))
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
            generation: collecting.context.generation,
            progress: collecting.context.progress,
        };
        let phase = RoundIntakePhase::Receiving(receiving);
        session.state = SessionState::Round(Box::new(match predecessor {
            Some(predecessor) => RoundSession::Staging(Box::new(RoundStagingSession {
                predecessor,
                phase: RoundStagePhase::Intake(Box::new(phase)),
            })),
            None => RoundSession::Intake(Box::new(RoundIntakeSession { phase })),
        }));
        (collecting.context, collecting.reassembler, claim)
    };
    let mut worker = IntakeReceiveWorker::new(context, reassembler, claim);
    let received = worker.receive(fragment)?;
    #[cfg(test)]
    pause_cleanup_once_for_test(&INTAKE_RECEIVE_PAUSE);
    let (mut context, reassembler) = worker.take_payload();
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
            let request_identity = RoundRequestIdentity::from_request(&request)?;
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
        let RoundIntakePhase::Receiving(receiving) = phase else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if receiving.scan != scan.0
            || receiving.generation != viewing.selection.generation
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
    {
        let viewing = viewing_api::healthy_lock()?;
        let session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        if !publication.matches_session(&viewing, &session) {
            return Err(VaultNativeStatus::ViewingStale);
        }
    }
    let reply = match status {
        RoundScanFrameStatus::RequestReady { .. } => {
            viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
        }
        RoundScanFrameStatus::Incomplete { .. } | RoundScanFrameStatus::Duplicate { .. } => {
            viewing_api::camera::VAULT_CAMERA_FRAME_PROGRESS
        }
        RoundScanFrameStatus::Refused { reply } => reply,
    };
    Ok(RoundScanFrameResult { status, reply })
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
    let (phase, progress) = match round.as_ref() {
        RoundSession::Intake(intake) => match &intake.phase {
            RoundIntakePhase::Collecting(value) if value.context.scan == scan.0 => {
                (RoundScanPhase::Collecting, value.context.progress)
            }
            RoundIntakePhase::Receiving(value) if value.scan == scan.0 => {
                (RoundScanPhase::Receiving, value.progress)
            }
            RoundIntakePhase::AwaitingCameraStop(value) if value.context.scan == scan.0 => {
                (RoundScanPhase::AwaitingCameraStop, value.context.progress)
            }
            RoundIntakePhase::AwaitingHiddenAcknowledgement(value)
                if value.context.scan == scan.0 =>
            {
                (
                    RoundScanPhase::AwaitingHiddenAcknowledgement,
                    value.context.progress,
                )
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Staging(staging) => match &staging.phase {
            RoundStagePhase::Intake(phase) => match phase.as_ref() {
                RoundIntakePhase::Collecting(value) if value.context.scan == scan.0 => {
                    (RoundScanPhase::Collecting, value.context.progress)
                }
                RoundIntakePhase::Receiving(value) if value.scan == scan.0 => {
                    (RoundScanPhase::Receiving, value.progress)
                }
                RoundIntakePhase::AwaitingCameraStop(value) if value.context.scan == scan.0 => {
                    (RoundScanPhase::AwaitingCameraStop, value.context.progress)
                }
                RoundIntakePhase::AwaitingHiddenAcknowledgement(value)
                    if value.context.scan == scan.0 =>
                {
                    (
                        RoundScanPhase::AwaitingHiddenAcknowledgement,
                        value.context.progress,
                    )
                }
                _ => return Err(VaultNativeStatus::InvalidHandle),
            },
            RoundStagePhase::Preparing(value) if value.intake_scan.as_ref() == Some(&scan.0) => {
                (RoundScanPhase::Preparing, value.intake_progress)
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Active(active) => match &active.phase {
            ActiveRoundPhase::Preparing(value) if value.intake_scan.as_ref() == Some(&scan.0) => {
                (RoundScanPhase::Preparing, value.intake_progress)
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        },
        RoundSession::Responded(_) => return Err(VaultNativeStatus::InvalidHandle),
    };
    Ok(RoundScanStatus {
        phase,
        unique_fragments: progress.unique,
        expected_fragments: progress.expected,
    })
}

pub fn camera_stopped(scan: &RoundScanHandle) -> Result<RoundHiddenResult, VaultNativeStatus> {
    let mut viewing = viewing_api::healthy_lock()?;
    let (result, deferred) = camera_stopped_locked(&mut viewing, scan);
    drop(viewing);
    drop(deferred);
    #[cfg(test)]
    viewing_api::camera::test_finish_round_camera(scan);
    result
}

/// Stops the round's camera while the caller already holds the viewing owner,
/// in Viewing-then-Session lock order. The returned retirement, if any, owns
/// payloads and must be dropped after releasing the viewing owner.
pub(crate) fn camera_stopped_locked(
    viewing: &mut viewing_api::ViewingOwner,
    scan: &RoundScanHandle,
) -> (
    Result<RoundHiddenResult, VaultNativeStatus>,
    Option<RoundRetirement>,
) {
    let (expired, retirement) = expire_round_locked(viewing);
    let expired = match expired {
        Ok(value) => value,
        Err(status) => return (Err(status), retirement),
    };
    if expired {
        return (Err(VaultNativeStatus::Expired), retirement);
    }
    let mut session = match OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
    {
        Ok(session) => session,
        Err(_) => return (Err(VaultNativeStatus::Internal), retirement),
    };
    let SessionState::Round(round) = &session.state else {
        return (Err(VaultNativeStatus::InvalidHandle), retirement);
    };
    let phase = match round.as_ref() {
        RoundSession::Intake(intake) => &intake.phase,
        RoundSession::Staging(staging) => match &staging.phase {
            RoundStagePhase::Intake(phase) => phase.as_ref(),
            RoundStagePhase::Preparing(_) | RoundStagePhase::Closing(_) => {
                return (Err(VaultNativeStatus::Pending), retirement);
            }
        },
        _ => return (Err(VaultNativeStatus::InvalidHandle), retirement),
    };
    let RoundIntakePhase::AwaitingCameraStop(decoded) = phase else {
        return (Err(VaultNativeStatus::Pending), retirement);
    };
    if decoded.context.scan != scan.0 {
        return (Err(VaultNativeStatus::InvalidHandle), retirement);
    }
    if !decoded.context.is_current(viewing) {
        return (Err(VaultNativeStatus::ViewingStale), retirement);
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
            (*phase, Some(staging.predecessor))
        }
        _ => unreachable!("validated round intake"),
    };
    let RoundIntakePhase::AwaitingCameraStop(decoded) = phase else {
        unreachable!("validated decoded intake")
    };
    let phase = RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded);
    session.state = SessionState::Round(Box::new(match predecessor {
        Some(predecessor) => RoundSession::Staging(Box::new(RoundStagingSession {
            predecessor,
            phase: RoundStagePhase::Intake(Box::new(phase)),
        })),
        None => RoundSession::Intake(Box::new(RoundIntakeSession { phase })),
    }));
    (
        Ok(RoundHiddenResult {
            hidden: RoundHiddenHandle(scan.0.clone()),
        }),
        retirement,
    )
}

pub fn acknowledge_hidden(
    hidden: &RoundHiddenHandle,
) -> Result<RoundHiddenOutcome, VaultNativeStatus> {
    match acknowledge_hidden_mode(hidden, false)? {
        HiddenCompletion::Committed(value, replacement) => Ok(if replacement {
            RoundHiddenOutcome::ReviewedReplacement(value)
        } else {
            RoundHiddenOutcome::Reviewed(value)
        }),
        HiddenCompletion::Replay(value) => Ok(RoundHiddenOutcome::Replay(value)),
        HiddenCompletion::Prepared(_) => unreachable!("automatic commit entry"),
    }
}

pub(super) enum HiddenCompletion {
    Committed(RoundBegin, bool),
    Prepared(RoundPreparedBegin),
    Replay(RoundReplayResult),
}

pub(super) fn acknowledge_hidden_mode(
    hidden: &RoundHiddenHandle,
    deferred: bool,
) -> Result<HiddenCompletion, VaultNativeStatus> {
    if expire_round_if_needed()? {
        return Err(VaultNativeStatus::Expired);
    }
    #[cfg(test)]
    pause_cleanup_once_for_test(&REPLAY_FINAL_FENCE_PAUSE);
    let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
    enum HiddenWork {
        Ordinary(RoundIntakeDecoded, RoundWorkerClaim),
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
        if !decoded.context.is_current(&viewing) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let replay = decoded.classification == RoundRequestClassification::Replay;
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
                (*phase, Some(staging.predecessor))
            }
            _ => unreachable!("validated round intake"),
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase else {
            unreachable!("validated hidden acknowledgement")
        };
        if decoded.classification == RoundRequestClassification::Replay {
            let predecessor = predecessor.ok_or(VaultNativeStatus::Internal)?;
            let response = RoundResponseHandle {
                handle: predecessor.value.handle.clone(),
                acknowledgement: predecessor.value.acknowledgement.clone(),
            };
            session.state = SessionState::Round(Box::new(RoundSession::Responded(predecessor)));
            return Ok(HiddenCompletion::Replay(RoundReplayResult { response }));
        }
        let preparing = RoundPreparing {
            handle: handle.clone(),
            request_retire: decoded.context.request_retire.clone(),
            terminal_cancel: decoded.context.terminal_cancel.clone(),
            request: decoded.request_identity,
            opened_at: decoded.context.opened_at,
            generation: decoded.context.generation,
            intake_scan: Some(hidden.0.clone()),
            intake_progress: decoded.context.progress,
            candidate: None,
        };
        match predecessor {
            Some(predecessor) => {
                session.state = SessionState::Round(Box::new(RoundSession::Staging(Box::new(
                    RoundStagingSession {
                        predecessor,
                        phase: RoundStagePhase::Preparing(preparing),
                    },
                ))));
                HiddenWork::Staged(decoded, claim.expect("non-replay worker"))
            }
            None => {
                session.state =
                    SessionState::Round(Box::new(RoundSession::Active(ActiveRoundSession {
                        phase: ActiveRoundPhase::Preparing(preparing),
                    })));
                HiddenWork::Ordinary(decoded, claim.expect("ordinary worker"))
            }
        }
    };
    let (decoded, claim, staged) = match work {
        HiddenWork::Ordinary(decoded, claim) => (decoded, claim, false),
        HiddenWork::Staged(decoded, claim) => (decoded, claim, true),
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
        generation,
        origin,
        identity,
        policy,
        limits,
        progress: _,
    } = context;
    drop(identity);
    let preparation = PreparationWork {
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
        intake_scan: Some(hidden.0.clone()),
    };
    if deferred {
        return signing::complete_deferred_preparation(preparation, classification, staged, claim)
            .map(HiddenCompletion::Prepared);
    }
    let begin = if staged {
        complete_staged_preparation(preparation, classification, claim)?
    } else {
        complete_preparation(preparation, claim)?
    };
    Ok(HiddenCompletion::Committed(
        begin,
        classification == RoundRequestClassification::Replacement,
    ))
}

enum IntakeCleanup {
    Retirement(RoundRetirementTransaction),
    Staged(StageRollbackCleanup, bool),
}

pub fn cancel_intake(scan: &RoundScanHandle) -> Result<(), VaultNativeStatus> {
    // Select and detach exactly one owner under one ordered lock pair. Commit
    // cannot slip between a committed-alias probe and intake/stage selection.
    let cleanup = {
        let mut viewing = viewing_api::healthy_lock()?;
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?;
        select_intake_cleanup(&mut viewing, &mut session, scan)?
    };
    #[cfg(test)]
    pause_cleanup_once_for_test(&INTAKE_CLEANUP_SELECTION_PAUSE);
    match cleanup {
        IntakeCleanup::Retirement(retirement) => {
            let receipt = retirement.release();
            let mut viewing = viewing_api::healthy_lock()?;
            if receipt.finish_exact(&mut viewing)? {
                Ok(())
            } else {
                Err(VaultNativeStatus::Pending)
            }
        }
        IntakeCleanup::Staged(cleanup, workers_pending) => {
            finish_intake_stage_cleanup(cleanup, workers_pending)
        }
    }
}

fn select_intake_cleanup(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    scan: &RoundScanHandle,
) -> Result<IntakeCleanup, VaultNativeStatus> {
    if prepared::committed_scan_terminal(viewing, session, &scan.0).is_some() {
        let retirement = if viewing.scans.round.closing.is_some() {
            None
        } else {
            retire_for_lifecycle(viewing, session)?
        };
        return Ok(IntakeCleanup::Retirement(
            RoundRetirementTransaction::exact(&viewing.scans.round, retirement)?,
        ));
    }
    let exact_stage = matches!(&session.state, SessionState::Round(round)
        if matches!(round.as_ref(), RoundSession::Staging(stage)
            if stage_phase_scan(&stage.phase) == Some(&scan.0)));
    if exact_stage {
        let workers_pending = viewing.scans.round.worker_count() != 0;
        let cleanup = begin_stage_rollback_locked(viewing, session, scan.0.clone())?;
        return Ok(IntakeCleanup::Staged(cleanup, workers_pending));
    }
    let request_retire = match &session.state {
        SessionState::Round(round) => match round.as_ref() {
            RoundSession::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) if value.context.scan == scan.0 => {
                    &value.context.request_retire
                }
                RoundIntakePhase::Receiving(value) if value.scan == scan.0 => &value.request_retire,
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
                .scans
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
    let retirement = match viewing.scans.round.closing.as_ref() {
        Some(closing)
            if matches!(&closing.owner, ClosingRoundOwner::Intake(current) if current == &scan.0)
                && &closing.request_retire == request_retire
                && closing.intent == ClosingIntent::RequestLoss =>
        {
            None
        }
        Some(_) => return Err(VaultNativeStatus::InvalidHandle),
        None => retire_for_request_loss(viewing, session)?,
    };
    Ok(IntakeCleanup::Retirement(
        RoundRetirementTransaction::exact(&viewing.scans.round, retirement)?,
    ))
}

fn finish_intake_stage_cleanup(
    cleanup: StageRollbackCleanup,
    workers_pending: bool,
) -> Result<(), VaultNativeStatus> {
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
            if finalize_stage_cleanup(expected)? {
                Ok(())
            } else {
                Err(VaultNativeStatus::Pending)
            }
        }
        StageRollbackCleanup::Finalizer { expected } => {
            if !workers_pending && finalize_stage_cleanup(expected)? {
                Ok(())
            } else {
                Err(VaultNativeStatus::Pending)
            }
        }
        StageRollbackCleanup::DetachedReplacement(staging) => {
            #[cfg(test)]
            pause_cleanup_once_for_test(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
            drop(staging);
            if workers_pending {
                Err(VaultNativeStatus::Pending)
            } else {
                Ok(())
            }
        }
        StageRollbackCleanup::Retirement {
            retirement,
            expected,
        } => {
            drop(retirement);
            let mut viewing = viewing_api::healthy_lock()?;
            if finish_exact_retirement(&mut viewing, expected)? {
                Ok(())
            } else {
                Err(VaultNativeStatus::Pending)
            }
        }
    }
}

#[cfg(test)]
mod qr_boundary_vectors;
