//! Round expiry, retention and session identity checks.

use super::*;

/// Expires the round while the caller already holds the viewing owner. The
/// returned retirement owns payloads that must be dropped after that lock is
/// released.
pub(super) fn expire_round_locked(
    viewing: &mut viewing_api::ViewingOwner,
) -> (Result<bool, VaultNativeStatus>, Option<RoundRetirement>) {
    let (retirement, expected) = {
        let mut session = match OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
        {
            Ok(session) => session,
            Err(_) => return (Err(VaultNativeStatus::Internal), None),
        };
        let expired = match &session.state {
            SessionState::Round(round) => round.is_expired(viewing.scans.round.clock.now()),
            _ => false,
        };
        if !expired {
            return (Ok(false), None);
        }
        let retirement = match retire_for_request_loss(viewing, &mut session) {
            Ok(retirement) => retirement,
            Err(status) => return (Err(status), None),
        };
        let expected = viewing
            .scans
            .round
            .closing
            .as_ref()
            .map(ClosingRoundIdentity::from);
        (retirement, expected)
    };
    if let Some(expected) = expected
        && matches!(expected.owner, ClosingRoundOwner::Intake(_))
        && viewing.scans.round.worker_count() == 0
        && !viewing.scans.round.worker_faulted()
        && let Err(status) = finish_exact_retirement(viewing, expected)
    {
        return (Err(status), retirement);
    }
    (Ok(true), retirement)
}

pub(super) fn expire_round_if_needed() -> Result<bool, VaultNativeStatus> {
    let mut viewing = viewing_api::healthy_lock()?;
    let (expired, retirement) = expire_round_locked(&mut viewing);
    drop(viewing);
    drop(retirement);
    expired
}

pub(super) fn independent_owner_is_current(viewing: &viewing_api::ViewingOwner) -> bool {
    (viewing.scans.round.accepted.is_none()
        || viewing
            .scans
            .round
            .accepted
            .as_ref()
            .is_some_and(|accepted| {
                accepted.delivery == RoundDeliveryState::AwaitingExplicitAcknowledgement
                    && accepted.is_current(viewing)
            }))
        && viewing.scans.round.closing.is_none()
        && !viewing_api::selection_mutation_pending(viewing)
}

/// Native must end the credential work of an approval whose window has closed.
pub(crate) fn approval_expired(viewing: &viewing_api::ViewingOwner) -> bool {
    approval_deadline().is_some_and(|deadline| viewing.scans.round.clock.check(deadline).is_err())
}

/// When to look at the running approval again.
pub(crate) fn approval_wake(viewing: &viewing_api::ViewingOwner) -> Option<u64> {
    const REPEAT_MS: u64 = 1_000;
    approval_deadline().map(|deadline| {
        let left = deadline.saturating_sub(viewing.scans.round.clock.now());
        if left == 0 { REPEAT_MS } else { left }
    })
}

/// Called under Viewing. Only a lease that has not signed can still expire.
fn approval_deadline() -> Option<u64> {
    let session = OWNER.get()?.lock().ok()?;
    let SessionState::Round(round) = &session.state else {
        return None;
    };
    match round.as_ref() {
        RoundSession::Active(ActiveRoundSession {
            phase: ActiveRoundPhase::Authorizing(value),
        }) => Some(value.deadline),
        _ => None,
    }
}

/// Called under Viewing -> Session at actual background. Native must also
/// report a settled display on the exact signing (or transferred scan) ticket.
pub(crate) fn can_retain_display(viewing: &viewing_api::ViewingOwner) -> bool {
    if viewing_api::selected_origin(viewing) != Some(viewing_api::SelectedOrigin::Base)
        || viewing_api::selection_mutation_pending(viewing)
        || viewing.scans.round.closing.is_some()
    {
        return false;
    }
    let Some(session) = OWNER.get().and_then(|owner| owner.lock().ok()) else {
        return false;
    };
    let SessionState::Round(round) = &session.state else {
        return false;
    };
    match round.as_ref() {
        RoundSession::Active(active) => {
            active.is_current(viewing)
                && matches!(&active.phase, ActiveRoundPhase::Reviewing(review) if review.generation == viewing.selection.generation)
        }
        RoundSession::Responded(response) => {
            viewing
                .scans
                .round
                .accepted
                .as_ref()
                .is_some_and(|accepted| {
                    accepted.is_current(viewing)
                        && Arc::ptr_eq(&accepted.accepted, &response.published)
                })
                && response
                    .value
                    .response
                    .response
                    .response()
                    .sapling_proof_keys()
                    .is_empty()
        }
        _ => false,
    }
}

impl ActiveRoundSession {
    pub(super) fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        independent_owner_is_current(viewing)
    }
}

impl RoundSession {
    pub(super) fn is_expired(&self, now: u64) -> bool {
        matches!(self, Self::Active(active) if match &active.phase {
            ActiveRoundPhase::Approving(value) => value.deadline <= now,
            // Only the exact lease owner may roll back an expired approval.
            // finish checks its deadline before admitting any signing work.
            ActiveRoundPhase::Authorizing(_) => false,
            ActiveRoundPhase::Signing(value) => value.deadline <= now,
            ActiveRoundPhase::Preparing(_) | ActiveRoundPhase::Reviewing(_) => false,
        })
    }

    pub(super) fn request_retire(&self) -> &VaultNativeToken {
        match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => &value.context.request_retire,
                RoundIntakePhase::Receiving(value) => &value.request_retire,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    &value.context.request_retire
                }
            },
            Self::Staging(staging) => match &staging.phase {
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
            },
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => &value.request_retire,
                ActiveRoundPhase::Reviewing(value) => &value.request_retire,
                ActiveRoundPhase::Approving(value) => &value.request_retire,
                ActiveRoundPhase::Authorizing(value) => &value.request_retire,
                ActiveRoundPhase::Signing(value) => &value.request_retire,
            },
            Self::Responded(value) => &value.value.request_retire,
        }
    }

    pub(super) fn terminal_cancel(&self) -> Option<&VaultNativeToken> {
        Some(match self {
            Self::Intake(intake) => match &intake.phase {
                RoundIntakePhase::Collecting(value) => &value.context.terminal_cancel,
                RoundIntakePhase::Receiving(value) => &value.terminal_cancel,
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    &value.context.terminal_cancel
                }
            },
            Self::Staging(staging) => &staging.predecessor.value.terminal_cancel,
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => &value.terminal_cancel,
                ActiveRoundPhase::Reviewing(value) => &value.terminal_cancel,
                ActiveRoundPhase::Approving(value) => &value.terminal_cancel,
                ActiveRoundPhase::Authorizing(value) => &value.terminal_cancel,
                ActiveRoundPhase::Signing(value) => &value.terminal_cancel,
            },
            Self::Responded(value) => &value.value.terminal_cancel,
        })
    }

    pub(super) fn owner_key(&self) -> ClosingRoundOwner {
        match self {
            Self::Intake(intake) => ClosingRoundOwner::Intake(match &intake.phase {
                RoundIntakePhase::Collecting(value) => value.context.scan.clone(),
                RoundIntakePhase::Receiving(value) => value.scan.clone(),
                RoundIntakePhase::AwaitingCameraStop(value)
                | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => {
                    value.context.scan.clone()
                }
            }),
            Self::Staging(staging) => {
                ClosingRoundOwner::Operation(staging.predecessor.value.binding.request.operation_id)
            }
            Self::Active(active) => match &active.phase {
                ActiveRoundPhase::Preparing(value) => value.intake_scan.clone().map_or_else(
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
}
