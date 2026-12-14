use super::*;

impl RoundRetirementTransaction {
    pub(super) fn exact(
        runtime: &RoundRuntime,
        detached: Option<RoundRetirement>,
    ) -> Result<Self, VaultNativeStatus> {
        if runtime.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        let expected = runtime
            .closing_identity()
            .ok_or(VaultNativeStatus::Internal)?;
        Ok(Self {
            detached,
            expected: Some(expected),
        })
    }

    pub(super) fn lifecycle(
        runtime: &RoundRuntime,
        detached: Option<RoundRetirement>,
    ) -> Result<Self, VaultNativeStatus> {
        if runtime.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        Ok(Self {
            detached,
            expected: runtime.closing_identity(),
        })
    }

    pub(crate) fn identity(&self) -> Option<Box<ClosingRoundIdentity>> {
        self.expected
            .as_ref()
            .map(|identity| Box::new(identity.clone()))
    }

    pub(crate) fn has_detached_payload(&self) -> bool {
        self.detached.is_some()
    }

    pub(crate) fn release(mut self) -> RoundRetirementReceipt {
        let detached_payload = self.detached.is_some();
        drop(self.detached.take());
        RoundRetirementReceipt {
            expected: self.expected,
            detached_payload,
        }
    }
}

impl RoundRetirementReceipt {
    pub(crate) fn had_detached_payload(&self) -> bool {
        self.detached_payload
    }

    pub(crate) fn finish_lifecycle(self, viewing: &mut viewing_api::ViewingOwner) -> bool {
        viewing.round.finish_lifecycle(self.expected.as_ref())
    }

    pub(super) fn finish_exact(
        self,
        viewing: &mut viewing_api::ViewingOwner,
    ) -> Result<bool, VaultNativeStatus> {
        viewing
            .round
            .finish_exact(self.expected.as_ref().ok_or(VaultNativeStatus::Internal)?)
    }
}

impl RoundRetirement {
    pub(super) fn preflight(runtime: &RoundRuntime) -> Result<(), VaultNativeStatus> {
        runtime.work.preflight()
    }

    pub(super) fn new_preflighted(
        runtime: &mut RoundRuntime,
        session: Option<SessionState>,
        accepted: Option<Box<AcceptedPrefixOwner>>,
        selected_identity: Option<Arc<VaultProcessViewingIdentity>>,
    ) -> Self {
        Self {
            session,
            accepted,
            selected_identity,
            payload_probe: Some(WorkerPayloadProbe::new()),
            drain: Some(RoundDrainClaim::acquire_preflighted(runtime)),
        }
    }
}

impl Drop for RoundRetirement {
    fn drop(&mut self) {
        drop(self.session.take());
        drop(self.accepted.take());
        drop(self.selected_identity.take());
        drop(self.payload_probe.take());
        drop(self.drain.take());
    }
}

pub(crate) fn retire_for_lifecycle(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
    viewing
        .round
        .begin_lifecycle_retirement(session, viewing.generation)
}

pub(crate) fn begin_lifecycle_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<RoundRetirementTransaction, VaultNativeStatus> {
    let detached = retire_for_lifecycle(viewing, session)?;
    RoundRetirementTransaction::lifecycle(&viewing.round, detached)
}

pub(crate) fn preflight_lifecycle_retirement(
    viewing: &viewing_api::ViewingOwner,
    session: &SessionOwner,
) -> Result<(), VaultNativeStatus> {
    viewing
        .round
        .preflight_lifecycle(matches!(session.state, SessionState::Round(_)))
}

#[derive(Clone, Copy)]
pub(super) enum AcceptedRetirement {
    PreserveEligible,
    RetainAsLost,
    Detach,
}

impl RoundRuntime {
    pub(super) fn preflight_lifecycle(&self, has_session: bool) -> Result<(), VaultNativeStatus> {
        if self.closing.is_some() || self.accepted.is_some() || has_session {
            RoundRetirement::preflight(self)
        } else if self.worker_faulted() {
            Err(VaultNativeStatus::Internal)
        } else {
            Ok(())
        }
    }

    pub(super) fn begin_lifecycle_retirement(
        &mut self,
        session: &mut SessionOwner,
        generation: u64,
    ) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
        if self.closing.is_none() {
            return self.begin_retirement(
                session,
                generation,
                ClosingIntent::Terminal,
                AcceptedRetirement::Detach,
            );
        }
        if self.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        self.retire_prepared_receipt();
        let has_session = matches!(session.state, SessionState::Round(_));
        let has_accepted = self.accepted.is_some();
        if !has_session && !has_accepted {
            self.closing
                .as_mut()
                .expect("checked closing marker")
                .intent = ClosingIntent::Terminal;
            return Ok(None);
        }
        RoundRetirement::preflight(self)?;
        let retired_session =
            has_session.then(|| std::mem::replace(&mut session.state, SessionState::Idle));
        let accepted = self.accepted.take();
        self.closing
            .as_mut()
            .expect("checked closing marker")
            .intent = ClosingIntent::Terminal;
        Ok(Some(RoundRetirement::new_preflighted(
            self,
            retired_session,
            accepted,
            None,
        )))
    }

    pub(super) fn begin_retirement(
        &mut self,
        session: &mut SessionOwner,
        generation: u64,
        intent: ClosingIntent,
        accepted_retirement: AcceptedRetirement,
    ) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
        let has_round = matches!(session.state, SessionState::Round(_)) || self.accepted.is_some();
        if !has_round {
            return Ok(None);
        }
        RoundRetirement::preflight(self)?;
        self.retire_prepared_receipt();
        let (request_retire, terminal_cancel, owner) = match &session.state {
            SessionState::Round(round) => (
                round.request_retire().clone(),
                round
                    .terminal_cancel()
                    .ok_or(VaultNativeStatus::Internal)?
                    .clone(),
                round.owner_key(),
            ),
            _ => {
                let accepted = self.accepted.as_ref().ok_or(VaultNativeStatus::Internal)?;
                (
                    accepted.request_retire.clone(),
                    accepted.terminal_cancel.clone(),
                    ClosingRoundOwner::Operation(accepted.accepted.binding.request.operation_id),
                )
            }
        };
        let retired_session = matches!(session.state, SessionState::Round(_))
            .then(|| std::mem::replace(&mut session.state, SessionState::Idle));
        let (accepted, selected_identity) = match accepted_retirement {
            AcceptedRetirement::PreserveEligible => (None, None),
            AcceptedRetirement::RetainAsLost => {
                let selected_identity = self.accepted.as_mut().and_then(|accepted| {
                    accepted.delivery = RoundDeliveryState::DeliveryLost;
                    accepted.selected_identity.take()
                });
                (None, selected_identity)
            }
            AcceptedRetirement::Detach => (self.accepted.take(), None),
        };
        self.closing = Some(ClosingRoundMarker {
            request_retire,
            terminal_cancel,
            generation,
            owner,
            intent,
        });
        Ok(Some(RoundRetirement::new_preflighted(
            self,
            retired_session,
            accepted,
            selected_identity,
        )))
    }

    pub(super) fn closing_identity(&self) -> Option<ClosingRoundIdentity> {
        self.closing.as_ref().map(ClosingRoundIdentity::from)
    }

    pub(crate) fn finish_lifecycle(&mut self, expected: Option<&ClosingRoundIdentity>) -> bool {
        if !self.workers_drained() {
            return false;
        }
        match expected {
            Some(expected) => self.finish_exact(expected).unwrap_or(false),
            None => self.closing.is_none(),
        }
    }

    pub(super) fn finish_exact(
        &mut self,
        expected: &ClosingRoundIdentity,
    ) -> Result<bool, VaultNativeStatus> {
        if self.worker_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        let Some(actual) = self.closing.as_ref() else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if actual.request_retire != expected.request_retire
            || actual.terminal_cancel != expected.terminal_cancel
            || actual.generation != expected.generation
            || actual.owner != expected.owner
        {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if actual.intent != expected.intent {
            return Ok(false);
        }
        Ok(self.clear_matched_marker_if_drained())
    }

    // The caller checked the live marker and worker fault under the same viewing lock.
    pub(super) fn clear_matched_marker_if_drained(&mut self) -> bool {
        if self.workers_pending() {
            return false;
        }
        self.closing = None;
        true
    }
}

pub(super) fn retire_for_request_loss(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
) -> Result<Option<RoundRetirement>, VaultNativeStatus> {
    let preserve_eligible_prior = matches!(
        &session.state,
        SessionState::Round(round) if round.preserves_eligible_prior()
    );
    viewing.round.begin_retirement(
        session,
        viewing.generation,
        ClosingIntent::RequestLoss,
        if preserve_eligible_prior {
            AcceptedRetirement::PreserveEligible
        } else {
            AcceptedRetirement::RetainAsLost
        },
    )
}

#[cfg(test)]
pub(crate) fn closing_identity(
    viewing: &viewing_api::ViewingOwner,
) -> Option<ClosingRoundIdentity> {
    viewing.round.closing_identity()
}

pub(super) fn finish_exact_retirement(
    viewing: &mut viewing_api::ViewingOwner,
    expected: ClosingRoundIdentity,
) -> Result<bool, VaultNativeStatus> {
    viewing.round.finish_exact(&expected)
}
