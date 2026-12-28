use super::*;

pub(super) fn constant_time_equal(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut difference = 0u8;
    for (a, b) in left.iter().zip(right.iter()) {
        difference |= a ^ b;
    }
    difference == 0
}

pub(super) fn cancel_wallet(token: Option<Arc<Zeroizing<Vec<u8>>>>) -> CancelOutcome {
    #[cfg(test)]
    test_hooks::pause_before_cancel_wallet();
    crate::wallet_api::cancel_wallet_with_retry(token)
}

pub(super) fn reply_grant_token(token: &[u8]) -> Option<Arc<Zeroizing<Vec<u8>>>> {
    (token.len() == 32 && token.iter().any(|byte| *byte != 0))
        .then(|| Arc::new(Zeroizing::new(token.to_vec())))
}

/// Starts one shared cleanup worker for held wallet tokens. The worker owns
/// the 120 s command-10 retry loop off the caller's thread; a failed start or
/// a worker panic runs `on_failure` instead of blocking or aborting.
pub(crate) fn release_tokens_off_main<F>(
    name: &'static str,
    grants: Vec<Zeroizing<Vec<u8>>>,
    on_failure: F,
) where
    F: Fn() + Send + Sync + 'static,
{
    if grants.is_empty() {
        return;
    }
    let failure = Arc::new(on_failure);
    let panic_failure = Arc::clone(&failure);
    let started = crate::wallet_api::spawn_cleanup_worker(
        name,
        move || {
            for grant in grants {
                let _ = cancel_wallet(Some(Arc::new(grant)));
            }
        },
        move || panic_failure(),
    );
    if started.is_err() {
        failure();
    }
}

pub(super) fn report_credential_cleanup_uncertain(ticket: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    if let Some(flow) = owner
        .flows
        .operation
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        flow.release.remember_reason(VAULT_CREDENTIAL_REASON_USER);
        flow.release.fail();
        flow.release.clear_token();
        // Always complete: even an outcome that was already uncertain gains a
        // new revision and effect as the release flag clears.
        flow.complete(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    } else {
        owner.lifecycle.session_control.report_cleanup_fault();
    }
}

pub(in crate::viewing_api) fn take_grants_locked(
    owner: &mut ViewingOwner,
) -> Option<(u64, Vec<Zeroizing<Vec<u8>>>)> {
    let flow = owner.flows.operation.flow.as_mut()?;
    let grants = flow.release.take_grants();
    (!grants.is_empty()).then_some((flow.ticket, grants))
}

pub(in crate::viewing_api) fn release_credential_grants_off_main(
    ticket: u64,
    grants: Vec<Zeroizing<Vec<u8>>>,
) {
    release_tokens_off_main("vault-credential-grants", grants, move || {
        report_credential_cleanup_uncertain(ticket)
    });
}

/// Cancels grants Rust dropped before native could take them. The Viewing
/// owner is held only long enough to take the tokens; a cleanup worker runs
/// wallet command 10 off the caller's thread after that lock is released.
pub(in crate::viewing_api) fn release_pending_grants() {
    let (ticket, dropped) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.flows.operation.flow.as_mut() else {
            return;
        };
        (flow.ticket, flow.release.take_grants())
    };
    release_credential_grants_off_main(ticket, dropped);
}

#[cfg(test)]
pub(super) fn clean_before_commit(cancel: CancelOutcome, commit_sent: bool) -> bool {
    ReleaseTruth::from_cancel(cancel, commit_sent) == ReleaseTruth::Clean
}

pub(super) fn base_cancel_outcome(reason: u32) -> u32 {
    if reason == VAULT_CREDENTIAL_REASON_EXPIRED {
        VAULT_CREDENTIAL_OUTCOME_EXPIRED
    } else {
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    }
}

pub(super) fn outcome_for_truth(truth: ReleaseTruth, base: u32) -> u32 {
    match truth {
        ReleaseTruth::Clean => base,
        ReleaseTruth::Changed => VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
        ReleaseTruth::Uncertain => VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
    }
}

pub(super) fn outcome_for_cancel(cancel: CancelOutcome, reason: u32, commit_sent: bool) -> u32 {
    outcome_for_truth(
        ReleaseTruth::from_cancel(cancel, commit_sent),
        base_cancel_outcome(reason),
    )
}

/// Applies a settled truth to an already ended flow.  Completing always bumps
/// the revision and raises the pending effect, even when the outcome is the
/// same; NONE never replaces an existing terminal outcome.
pub(super) fn set_ended_outcome(flow: &mut CredentialFlow, base: u32, truth: ReleaseTruth) {
    let candidate = outcome_for_truth(truth, base);
    let final_outcome = if candidate == VAULT_CREDENTIAL_OUTCOME_NONE && flow.outcome != 0 {
        flow.outcome
    } else {
        candidate
    };
    flow.complete(final_outcome);
}

pub(super) fn completed_outcome(settlement_changed: bool, biometric_retired: bool) -> u32 {
    match (settlement_changed, biometric_retired) {
        (true, true) => VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED,
        (true, false) => VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
        (false, true) => VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED,
        (false, false) => VAULT_CREDENTIAL_OUTCOME_COMPLETED,
    }
}

pub(super) fn cancel_flow_inner(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let (token, commit_sent, stored_reason) = {
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            if flow.post_grant_read {
                flow.release.remember_reason(reason);
            }
            let outcome = flow.outcome;
            flow.drop_grant();
            return result_for(flow, outcome, now_ms);
        }
        if flow.release.running() {
            // The running release decides the outcome; a second cancel must
            // not complete the flow early and drop that result.
            flow.release.remember_reason(reason);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.phase == Phase::Ack
            || flow.phase == Phase::RemoveEnrollment
            || (flow.phase == Phase::Commit && flow.commit_in_flight)
        {
            // A durable commit with ACK or cleanup in flight cannot be undone
            // here. Remember the reason and let the result win.
            flow.release.remember_reason(reason);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        let commit_sent = flow.commit_sent;
        if flow.release.token().is_none() {
            let stored = flow.release.remember_reason(reason);
            let outcome = outcome_for_cancel(CancelOutcome::NoToken, stored, commit_sent);
            flow.drop_grant();
            flow.complete(outcome);
            return result_for(flow, outcome, now_ms);
        }
        let stored = flow.release.remember_reason(reason);
        flow.generation = flow.generation.wrapping_add(1);
        flow.action = VAULT_CREDENTIAL_ACTION_CANCEL;
        flow.release.start(Some(stored));
        flow.bump();
        let token = flow.release.take_token();
        (token, commit_sent, stored)
    };
    let canceled = cancel_wallet(token);
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_ABSENT);
    };
    let truth = flow.release.complete_cancel(canceled, commit_sent);
    let stored = flow.release.reason().unwrap_or(stored_reason);
    let base = base_cancel_outcome(stored);
    if !flow.active() {
        set_ended_outcome(flow, base, truth);
        flow.drop_grant();
        return result_for(flow, flow.outcome, now_ms);
    }
    let outcome = outcome_for_truth(truth, base);
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

pub(super) fn finish_storage_with_cleanup(
    ticket: u64,
    now_ms: u64,
    base_outcome: u32,
) -> VaultLifecycleResult {
    let (token, commit_sent) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        flow.release.start(None);
        (flow.release.take_token(), flow.commit_sent)
    };
    let cancel = cancel_wallet(token);
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    let truth = flow.release.complete_cancel(cancel, commit_sent);
    let outcome = outcome_for_truth(truth, base_outcome);
    if !flow.active() {
        set_ended_outcome(flow, base_outcome, truth);
        return result_for(flow, flow.outcome, now_ms);
    }
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

pub(super) fn lock_wallet() -> bool {
    let started = std::time::Instant::now();
    let mut delay_ms = 10u64;
    loop {
        let reply = steps::lock();
        if reply.code == steps::STEP_OK {
            return true;
        }
        if reply.code != steps::STEP_PENDING || started.elapsed() >= crate::CLEANUP_TIMEOUT {
            return false;
        }
        std::thread::sleep(std::time::Duration::from_millis(delay_ms));
        delay_ms = (delay_ms * 2).min(100);
    }
}

pub(super) fn finish_ack_timeout(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.phase != Phase::Ack {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        flow.release.clear_token();
    }
    let _ = lock_wallet();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    if flow.kind == VAULT_CREDENTIAL_KIND_DELETE
        && flow.settlement_changed
        && crate::selected_network() == vault_protocol::NetworkId::Testnet
    {
        // A durable delete alone cannot prove that the final-slot reset ran.
        // Fence onboarding until process restart, without disclosing occupancy.
        flow.complete(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
        let result = result_for(flow, flow.outcome, now_ms);
        owner.lifecycle.session_control.report_cleanup_fault();
        return result;
    }
    let outcome = if flow.settlement_changed {
        completed_outcome(flow.settlement_changed, flow.biometric_retired)
    } else if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE {
        flow.drop_grant();
        VAULT_CREDENTIAL_OUTCOME_EXPIRED
    } else {
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    };
    flow.release
        .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

pub(super) fn credential_commit_impl(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let (token, generation) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.phase != Phase::Commit {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        if flow.expired(now_ms) || flow.release.reason().is_some() {
            let reason = flow
                .release
                .reason()
                .unwrap_or(VAULT_CREDENTIAL_REASON_EXPIRED);
            drop(owner);
            return cancel_flow_inner(ticket, reason, now_ms);
        }
        let Some(token) = flow.release.token_cloned() else {
            flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
        };
        flow.commit_sent = true;
        flow.commit_in_flight = true;
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        (token, generation)
    };
    let reply = steps::commit(token.as_slice());
    #[cfg(test)]
    test_hooks::pause_after_commit();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    flow.commit_in_flight = false;
    if flow.phase != Phase::Commit || flow.generation != generation {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    let settlement = if reply.extra.len() == 1 {
        reply.extra.first().copied()
    } else {
        None
    };
    // The explicit settlement byte wins over the outcome code. A delete that
    // reached the document must still be ACKed and reported as completed.
    if settlement == Some(1) {
        flow.settlement_changed = true;
        if flow.kind == VAULT_CREDENTIAL_KIND_DELETE && flow.identity.is_some() {
            flow.advance(
                Phase::RemoveEnrollment,
                VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT,
            );
        } else {
            flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
        }
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    if settlement == Some(0) {
        match reply.code {
            steps::STEP_OK => {
                flow.settlement_changed = false;
                flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STORAGE | steps::STEP_PENDING => {
                // Retryable unchanged result: keep the staged owner and let
                // native repeat the action.
                if flow.release.reason().is_some() {
                    if flow.action != VAULT_CREDENTIAL_ACTION_CANCEL {
                        flow.action = VAULT_CREDENTIAL_ACTION_CANCEL;
                        flow.bump();
                    }
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
                }
                flow.repeat_action(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP, now_ms);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STALE => {
                let outcome = match flow.release.reason() {
                    Some(VAULT_CREDENTIAL_REASON_EXPIRED) => VAULT_CREDENTIAL_OUTCOME_EXPIRED,
                    Some(_) => VAULT_CREDENTIAL_OUTCOME_CANCELLED,
                    None => VAULT_CREDENTIAL_OUTCOME_STALE,
                };
                flow.complete(outcome);
                return result_for(flow, outcome, now_ms);
            }
            _ => {}
        }
    } else if settlement == Some(2) {
        let outcome = VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN;
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    } else if reply.code == steps::STEP_PENDING {
        if flow.release.reason().is_some() {
            if flow.action != VAULT_CREDENTIAL_ACTION_CANCEL {
                flow.action = VAULT_CREDENTIAL_ACTION_CANCEL;
                flow.bump();
            }
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        flow.repeat_action(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP, now_ms);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    let outcome = match (reply.code, settlement) {
        (_, Some(2)) => VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
        (steps::STEP_STALE, _) => VAULT_CREDENTIAL_OUTCOME_STALE,
        (steps::STEP_INVALID, _) => VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST,
        _ => VAULT_CREDENTIAL_OUTCOME_STORAGE,
    };
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

pub(super) fn credential_acknowledge_impl(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let (token, generation) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.phase != Phase::Ack {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        let Some(token) = flow.release.token_cloned() else {
            flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
        };
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        (token, generation)
    };
    let reply = steps::acknowledge(token.as_slice());
    #[cfg(test)]
    test_hooks::pause_after_ack();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        let outcome = refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        drop(owner);
        if let Some(token) = reply_grant_token(reply.token.as_slice()) {
            let _ = cancel_wallet(Some(token));
        }
        return outcome;
    };
    if !flow.active() {
        let outcome = flow.outcome;
        let result = result_for(flow, outcome, now_ms);
        drop(owner);
        if let Some(token) = reply_grant_token(reply.token.as_slice()) {
            let _ = cancel_wallet(Some(token));
        }
        return result;
    }
    if flow.phase != Phase::Ack || flow.generation != generation {
        let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        drop(owner);
        if let Some(token) = reply_grant_token(reply.token.as_slice()) {
            let _ = cancel_wallet(Some(token));
        }
        return result;
    }
    if flow.kind == VAULT_CREDENTIAL_KIND_DELETE
        && flow.settlement_changed
        && !matches!(reply.code, steps::STEP_OK | steps::STEP_PENDING)
        && crate::selected_network() == vault_protocol::NetworkId::Testnet
    {
        flow.note_dropped_grant(reply.token.as_slice());
        flow.complete(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
        let result = result_for(flow, flow.outcome, now_ms);
        owner.lifecycle.session_control.report_cleanup_fault();
        return result;
    }
    let timed_out = flow.expired(now_ms) || flow.ack_timeout_dispatched;
    if timed_out && reply.code != steps::STEP_OK {
        drop(owner);
        return finish_ack_timeout(ticket, now_ms);
    }
    if reply.code != steps::STEP_OK
        && flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
        && flow.release.reason().is_some()
    {
        // A late worker answer after Lock, cancel or background cannot restart
        // the change or keep a continuation; a settled durable change still wins.
        let reason = flow
            .release
            .reason()
            .unwrap_or(VAULT_CREDENTIAL_REASON_USER);
        let outcome = if flow.settlement_changed {
            completed_outcome(flow.settlement_changed, flow.biometric_retired)
        } else {
            base_cancel_outcome(reason)
        };
        flow.release.clear_token();
        flow.drop_grant();
        flow.note_dropped_grant(reply.token.as_slice());
        flow.complete(outcome);
        let ticket = flow.ticket;
        let result = result_for(flow, outcome, now_ms);
        let dropped = flow.release.take_grants();
        drop(owner);
        release_credential_grants_off_main(ticket, dropped);
        return result;
    }
    match reply.code {
        steps::STEP_OK => {
            if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT
            {
                if flow.release.reason().is_none()
                    && !timed_out
                    && reply.token.len() == 32
                    && !reply.token_is_empty()
                {
                    flow.grant = Some(Zeroizing::new(reply.token.to_vec()));
                    flow.release.clear_token();
                    flow.identity = None;
                    flow.policy = None;
                    flow.biometric_required = false;
                    flow.retire_continue = false;
                    flow.prepared_outcome = None;
                    flow.settlement_changed = false;
                    flow.commit_sent = false;
                    flow.commit_in_flight = false;
                    flow.delay_ms = 0;
                    flow.delay_until = 0;
                    flow.feedback = VAULT_CREDENTIAL_FEEDBACK_NONE;
                    flow.challenge_token = None;
                    flow.ack_timeout_dispatched = false;
                    flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_SET;
                    flow.advance(Phase::Prompt, VAULT_CREDENTIAL_ACTION_PROMPT);
                    let ticket = flow.ticket;
                    let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
                    let dropped = flow.release.take_grants();
                    drop(owner);
                    release_credential_grants_off_main(ticket, dropped);
                    return result;
                }
                // The old-proof answer arrived after ending/expiry or without
                // a valid continuation. Release any issued continuation and
                // never show the new Set prompt.
                let outcome = if flow.release.reason().is_some() || timed_out {
                    let reason = flow
                        .release
                        .reason()
                        .unwrap_or(VAULT_CREDENTIAL_REASON_EXPIRED);
                    base_cancel_outcome(reason)
                } else {
                    VAULT_CREDENTIAL_OUTCOME_STORAGE
                };
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(outcome);
                let ticket = flow.ticket;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE {
                // Only a durable settled change is a successful change result;
                // a change never publishes a grant.
                let outcome = if flow.settlement_changed {
                    completed_outcome(true, flow.biometric_retired)
                } else {
                    VAULT_CREDENTIAL_OUTCOME_STORAGE
                };
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(outcome);
                let ticket = flow.ticket;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            let outcome = completed_outcome(flow.settlement_changed, flow.biometric_retired);
            if !flow.verification_only
                && reply.token.len() == 32
                && !reply.token_is_empty()
                && flow.release.reason().is_none()
            {
                flow.grant = Some(Zeroizing::new(reply.token.to_vec()));
            } else {
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
            }
            flow.complete(outcome);
            let ticket = flow.ticket;
            let dropped = flow.release.take_grants();
            let result = result_for(flow, outcome, now_ms);
            drop(owner);
            release_credential_grants_off_main(ticket, dropped);
            result
        }
        steps::STEP_PENDING if timed_out => {
            drop(owner);
            finish_ack_timeout(ticket, now_ms)
        }
        steps::STEP_PENDING => {
            flow.repeat_action(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP, now_ms);
            result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
        }
        steps::STEP_MISMATCH | steps::STEP_DUPLICATE | steps::STEP_DELAYED => {
            let change_new = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                && flow.prompt_purpose != VAULT_CREDENTIAL_PURPOSE_CURRENT;
            if change_new && flow.settlement_changed {
                let outcome = completed_outcome(true, flow.biometric_retired);
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(outcome);
                let ticket = flow.ticket;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            if change_new
                && matches!(reply.code, steps::STEP_DUPLICATE | steps::STEP_DELAYED)
                && reply.token.len() == 32
                && !reply.token_is_empty()
            {
                // A duplicate new credential keeps its admitted continuation
                // and returns to the new Set prompt inside the original window.
                let feedback = if reply.code == steps::STEP_DUPLICATE {
                    VAULT_CREDENTIAL_FEEDBACK_DUPLICATE
                } else {
                    VAULT_CREDENTIAL_FEEDBACK_DELAYED
                };
                flow.release.clear_token();
                flow.drop_grant();
                flow.grant = Some(Zeroizing::new(reply.token.to_vec()));
                flow.identity = None;
                flow.policy = None;
                flow.biometric_required = false;
                flow.retire_continue = false;
                flow.prepared_outcome = None;
                flow.settlement_changed = false;
                flow.commit_sent = false;
                flow.commit_in_flight = false;
                flow.challenge_token = None;
                flow.ack_timeout_dispatched = false;
                let delay = reply.wait.min(3_600_000);
                flow.delay_ms = delay;
                flow.delay_until = now_ms.saturating_add(delay);
                flow.feedback = feedback;
                flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_SET;
                let purpose = flow.prompt_purpose;
                flow.set_prompt(purpose, feedback);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            if change_new {
                // A new-passcode failure without a fresh continuation cannot
                // return to the old passcode prompt or continue inside the window.
                flow.release.clear_token();
                flow.drop_grant();
                flow.note_dropped_grant(reply.token.as_slice());
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
                let ticket = flow.ticket;
                let outcome = flow.outcome;
                let result = result_for(flow, outcome, now_ms);
                let dropped = flow.release.take_grants();
                drop(owner);
                release_credential_grants_off_main(ticket, dropped);
                return result;
            }
            let old_change_current = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT;
            let feedback = if reply.code == steps::STEP_DUPLICATE {
                VAULT_CREDENTIAL_FEEDBACK_DUPLICATE
            } else {
                VAULT_CREDENTIAL_FEEDBACK_MISMATCH
            };
            flow.release.clear_token();
            flow.drop_grant();
            flow.note_dropped_grant(reply.token.as_slice());
            flow.identity = None;
            flow.policy = None;
            flow.biometric_required = false;
            flow.retire_continue = false;
            flow.prepared_outcome = None;
            flow.settlement_changed = false;
            flow.commit_sent = false;
            flow.commit_in_flight = false;
            flow.ack_timeout_dispatched = false;
            flow.challenge_token = None;
            if old_change_current {
                // A wrong current credential returns to Current with a fresh
                // candidate window on the next submission.
                flow.deadline_started = false;
            }
            let delay = reply.wait.min(3_600_000);
            flow.delay_ms = delay;
            flow.delay_until = now_ms.saturating_add(delay);
            flow.feedback = feedback;
            flow.prompt_purpose = initial_prompt_purpose(flow.kind, flow.purpose)
                .unwrap_or(VAULT_CREDENTIAL_PURPOSE_UNLOCK);
            let purpose = flow.prompt_purpose;
            flow.set_prompt(purpose, feedback);
            result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
        }
        steps::STEP_STALE => {
            let outcome = if flow.settlement_changed {
                completed_outcome(flow.settlement_changed, flow.biometric_retired)
            } else {
                flow.drop_grant();
                VAULT_CREDENTIAL_OUTCOME_STORAGE
            };
            flow.note_dropped_grant(reply.token.as_slice());
            flow.complete(outcome);
            result_for(flow, outcome, now_ms)
        }
        _ => {
            let outcome = if flow.settlement_changed {
                completed_outcome(flow.settlement_changed, flow.biometric_retired)
            } else if reply.extra.first().copied() == Some(2) {
                flow.drop_grant();
                VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
            } else {
                flow.drop_grant();
                VAULT_CREDENTIAL_OUTCOME_STORAGE
            };
            flow.note_dropped_grant(reply.token.as_slice());
            flow.complete(outcome);
            result_for(flow, outcome, now_ms)
        }
    }
}

/// Result of reconciling the setup parent's exact credential child under the
/// caller's Viewing lock. Any grant that is refused stays queued for
/// `release_pending_grants` after the caller drops that lock.
pub(in crate::viewing_api) enum SetupChildTaken {
    Active,
    Foreign,
    Completed { grant: Zeroizing<Vec<u8>> },
    CompletedWithoutGrant { expired: bool },
    Terminal { outcome: u32 },
}

/// Takes a completed setup child's grant exactly once under the caller's
/// Viewing lock. A refused grant is queued in the child flow and released by
/// `release_pending_grants` after the lock is dropped; no wallet command runs
/// here.
pub(in crate::viewing_api) fn take_setup_child(
    owner: &mut ViewingOwner,
    parent: u64,
    child: u64,
    now_ms: u64,
) -> SetupChildTaken {
    let live = owner.lifecycle.private_work.live(child);
    let Some(flow) = owner.flows.operation.current_mut(child) else {
        return SetupChildTaken::Foreign;
    };
    if !live || flow.kind != VAULT_CREDENTIAL_KIND_SETUP || flow.parent != parent {
        return SetupChildTaken::Foreign;
    }
    if flow.active() {
        return SetupChildTaken::Active;
    }
    let outcome = flow.outcome;
    if !matches!(
        outcome,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
    ) {
        flow.drop_grant();
        return SetupChildTaken::Terminal { outcome };
    }
    let expired = flow.expired(now_ms);
    if flow.verification_only || flow.release.reason().is_some() || expired {
        flow.drop_grant();
        return SetupChildTaken::CompletedWithoutGrant { expired };
    }
    let Some(grant) = flow.grant.take() else {
        return SetupChildTaken::CompletedWithoutGrant { expired: false };
    };
    if grant.len() != 32 || grant.iter().all(|byte| *byte == 0) {
        return SetupChildTaken::CompletedWithoutGrant { expired: false };
    }
    SetupChildTaken::Completed { grant }
}

pub(super) struct EndedCredentialRelease {
    pub(super) ticket: u64,
    pub(super) token: Arc<Zeroizing<Vec<u8>>>,
}

/// Ends an active flow for a finishing work ticket without waiting on the
/// wallet gate. Durable ACK and enrollment cleanup keep their in-flight
/// result. Otherwise the flow ends now as cancelled or expired; a held wallet
/// token or an in-flight worker release is tracked so the outcome stays
/// uncertain until the real command-10 answer settles.
pub(super) fn end_flow_without_waiting(
    flow: &mut CredentialFlow,
    reason: u32,
    now_ms: u64,
) -> Option<EndedCredentialRelease> {
    flow.now_ms = now_ms;
    if flow.phase == Phase::Ack
        || flow.phase == Phase::RemoveEnrollment
        || (flow.phase == Phase::Commit && flow.commit_in_flight)
    {
        flow.release.remember_reason(reason);
        return None;
    }
    let stored_reason = flow.release.remember_reason(reason);
    let commit_sent = flow.commit_sent;
    let token = flow.release.take_token();
    if let Some(token) = token {
        flow.release.set_token(Some(token));
        if flow.release.start(Some(stored_reason)) {
            let token = flow.release.take_token().expect("held credential token");
            let outcome = outcome_for_cancel(CancelOutcome::Unknown, stored_reason, commit_sent);
            flow.complete(outcome);
            return Some(EndedCredentialRelease {
                ticket: flow.ticket,
                token,
            });
        }
        let token = flow.release.take_token().expect("held credential token");
        let outcome = outcome_for_cancel(CancelOutcome::Unknown, stored_reason, commit_sent);
        flow.complete(outcome);
        return Some(EndedCredentialRelease {
            ticket: flow.ticket,
            token,
        });
    }
    let first = if flow.release.running() {
        CancelOutcome::Unknown
    } else {
        CancelOutcome::NoToken
    };
    let outcome = outcome_for_cancel(first, stored_reason, commit_sent);
    flow.complete(outcome);
    None
}

pub(super) fn apply_ended_credential_release(ticket: u64, cancel: CancelOutcome) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    if let Some(flow) = owner
        .flows
        .operation
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        if flow.active() || !flow.release.running() {
            return;
        }
        let truth = flow.release.complete_cancel(cancel, flow.commit_sent);
        let reason = flow
            .release
            .reason()
            .unwrap_or(VAULT_CREDENTIAL_REASON_USER);
        set_ended_outcome(flow, base_cancel_outcome(reason), truth);
    }
}

pub(super) fn release_ended_credential(release: Option<EndedCredentialRelease>) {
    let Some(EndedCredentialRelease { ticket, token }) = release else {
        return;
    };
    let worker_token = Arc::clone(&token);
    let started = crate::wallet_api::spawn_cleanup_worker(
        "vault-credential-release",
        move || {
            let cancel = cancel_wallet(Some(worker_token));
            apply_ended_credential_release(ticket, cancel);
        },
        move || apply_ended_credential_release(ticket, CancelOutcome::Uncertain),
    );
    if started.is_err() {
        apply_ended_credential_release(ticket, CancelOutcome::Uncertain);
    }
    drop(token);
}

/// Ends the credential flow owned by a finishing work ticket, or the active
/// credential child of a finishing parent ticket, without waiting on the
/// wallet gate. Held tokens and grants are handed to one shared cleanup
/// worker; a failed start or worker panic resolves the flow as uncertain.
pub(in crate::viewing_api) fn parent_work_ended(parent: u64) {
    let (ended, dropped_ticket, dropped) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        owner
            .flows
            .operation
            .consumed_approvals
            .retain(|(_, origin)| *origin != parent);
        let mut ended = None;
        if let Some(flow) = owner.flows.operation.flow.as_mut() {
            let parent_owned = flow.parent == parent;
            let ticket_owned = flow.ticket == parent;
            if parent_owned || ticket_owned {
                if parent_owned {
                    flow.consumed_approval = None;
                }
                flow.drop_grant();
                if flow.active() {
                    let reason = if parent_owned {
                        VAULT_CREDENTIAL_REASON_USER
                    } else {
                        VAULT_CREDENTIAL_REASON_DETACHED
                    };
                    ended = end_flow_without_waiting(flow, reason, flow.now_ms);
                }
            }
        }
        let (dropped_ticket, dropped) = owner.flows.operation.flow.as_mut().map_or_else(
            || (0, Vec::new()),
            |flow| (flow.ticket, flow.release.take_grants()),
        );
        (ended, dropped_ticket, dropped)
    };
    release_ended_credential(ended);
    release_credential_grants_off_main(dropped_ticket, dropped);
}
