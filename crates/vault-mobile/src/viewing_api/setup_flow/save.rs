use super::*;

pub(super) fn setup_work_inner(ticket: u64, native_save: bool) -> VaultSetupWork {
    let empty = || VaultSetupWork {
        status: VaultNativeStatus::InvalidHandle,
        work: VAULT_SETUP_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    };
    let Ok(mut owner) = healthy_lock() else {
        let mut value = empty();
        value.status = VaultNativeStatus::Internal;
        return value;
    };
    let (
        revision,
        work,
        action,
        unacked,
        work_issued,
        phase,
        active,
        borrow_generation,
        borrow_revision,
        covered,
    ) = {
        let Some(flow) = owner
            .flows
            .setup
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
        else {
            return empty();
        };
        let active = flow.active();
        let terminal_work = !active
            && matches!(
                flow.pending_work,
                VAULT_SETUP_WORK_RELEASE_GRANT
                    | VAULT_SETUP_WORK_SAVE_RELEASE
                    | VAULT_SETUP_WORK_BIOMETRIC_RETIRE
            );
        if !active && !terminal_work {
            return empty();
        }
        (
            flow.revision,
            flow.pending_work,
            flow.action,
            flow.unacked,
            flow.work_issued,
            flow.phase,
            active,
            flow.borrow_generation,
            flow.borrow_revision,
            flow.covered || flow.suspended_revision.is_some(),
        )
    };
    if work == VAULT_SETUP_WORK_NONE
        || work_issued.is_some()
        || !(action == VAULT_SETUP_ACTION_WORK || (action == 0 && !unacked))
    {
        return empty();
    }
    let is_word_work = matches!(
        work,
        VAULT_SETUP_WORK_DRAFT_WORDS | VAULT_SETUP_WORK_QUIZ_CHOICES
    );
    if is_word_work && covered {
        return empty();
    }
    if work == VAULT_SETUP_WORK_SAVE_COMMIT {
        if let Some(save) = owner
            .flows
            .setup
            .flow
            .as_ref()
            .and_then(|flow| flow.save.as_ref())
            && save.cancel_reason.is_some()
        {
            return empty();
        }
        if let Some(flow) = owner.flows.setup.flow.as_mut() {
            flow.commit_taken = true;
            if let Some(save) = flow.save.as_mut() {
                save.commit_started = true;
            }
        }
    }
    let bytes = match work {
        VAULT_SETUP_WORK_DRAFT_WORDS => {
            if phase != Phase::WordsReady
                || owner
                    .flows
                    .words
                    .consume(ticket, borrow_revision, borrow_generation)
                    .is_err()
            {
                return empty();
            }
            match crate::vault_api::setup_draft_words() {
                Ok(value) => value,
                Err(status) => {
                    let mut value = empty();
                    value.status = status;
                    return value;
                }
            }
        }
        VAULT_SETUP_WORK_QUIZ_CHOICES => {
            if phase != Phase::QuizReady
                || owner
                    .flows
                    .words
                    .consume(ticket, borrow_revision, borrow_generation)
                    .is_err()
            {
                return empty();
            }
            match owner
                .flows
                .setup
                .flow
                .as_mut()
                .and_then(|flow| flow.quiz_packet.take())
            {
                Some(value) => value,
                None => return empty(),
            }
        }
        VAULT_SETUP_WORK_SAVE_PREPARE => {
            if phase != Phase::Saving {
                return empty();
            }
            Zeroizing::new(Vec::new())
        }
        VAULT_SETUP_WORK_SAVE_STAGE => {
            if phase != Phase::Saving {
                return empty();
            }
            let token = match crate::vault_api::setup_draft_token() {
                Ok(value) => value,
                Err(_) => return empty(),
            };
            let mut buffer = Zeroizing::new(token.to_vec());
            let Some((_, _, authorization)) = save_authorization(&owner, ticket) else {
                return empty();
            };
            if authorization.len() == 32 {
                buffer.extend_from_slice(authorization.as_slice());
            } else {
                buffer.extend_from_slice(&[0u8; 32]);
            }
            buffer
        }
        VAULT_SETUP_WORK_BIOMETRIC_BIND => {
            if phase != Phase::Saving {
                return empty();
            }
            let Some(identity) = owner
                .flows
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.save.as_ref())
                .map(|save| save.identity.clone())
                .filter(|identity| identity.len() == 17)
            else {
                return empty();
            };
            identity
        }
        VAULT_SETUP_WORK_SAVE_COMMIT | VAULT_SETUP_WORK_SAVE_ACK => {
            if phase != Phase::Saving {
                return empty();
            }
            let Some(handle) = owner
                .flows
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.save.as_ref())
                .map(|save| save.staged_handle.clone())
                .filter(|handle| handle.len() == 32)
            else {
                return empty();
            };
            handle
        }
        VAULT_SETUP_WORK_RELEASE_GRANT => {
            if active {
                return empty();
            }
            match owner
                .flows
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.terminal_grant.as_ref())
            {
                Some(value) if value.len() == 32 => value.clone(),
                _ => return empty(),
            }
        }
        VAULT_SETUP_WORK_SAVE_RELEASE => {
            if active {
                return empty();
            }
            match owner
                .flows
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.terminal_staged.as_ref())
            {
                Some(value) if value.len() == 32 => value.clone(),
                _ => return empty(),
            }
        }
        VAULT_SETUP_WORK_BIOMETRIC_RETIRE => {
            if active {
                return empty();
            }
            match owner
                .flows
                .setup
                .flow
                .as_ref()
                .and_then(|flow| flow.terminal_identity.as_ref())
            {
                Some(value) if value.len() == 17 => value.clone(),
                _ => return empty(),
            }
        }
        _ => return empty(),
    };
    let mut bytes = bytes;
    if let Some(flow) = owner.flows.setup.flow.as_mut() {
        flow.work_issued = Some(revision);
        if native_save
            && matches!(
                work,
                VAULT_SETUP_WORK_SAVE_PREPARE
                    | VAULT_SETUP_WORK_SAVE_STAGE
                    | VAULT_SETUP_WORK_SAVE_COMMIT
                    | VAULT_SETUP_WORK_SAVE_ACK
                    | VAULT_SETUP_WORK_SAVE_RELEASE
                    | VAULT_SETUP_WORK_RELEASE_GRANT
            )
        {
            flow.save_claim = Some((work, std::mem::take(&mut bytes)));
        }
    }
    drop(owner);
    VaultSetupWork {
        status: VaultNativeStatus::Ok,
        work,
        revision,
        reserved: 0,
        bytes: into_buffer(std::mem::take(&mut *bytes)),
    }
}

pub(super) fn save_authorization(
    owner: &ViewingOwner,
    ticket: u64,
) -> Option<(u32, u32, Zeroizing<Vec<u8>>)> {
    let flow = owner.flows.setup.flow.as_ref()?;
    if flow.ticket != ticket {
        return None;
    }
    let save = flow.save.as_ref()?;
    Some((
        flow.revision,
        save.step,
        Zeroizing::new(save.authorization.to_vec()),
    ))
}

pub(super) fn settlement_byte(bytes: &[u8]) -> Option<u8> {
    bytes.first().copied()
}

pub(super) fn setup_work_done_inner(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_work_result(status) {
        return invalid_input_result();
    }
    let bytes = match copy_bounded(bytes, len, MAX_WORK_BYTES) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    let mut late_completed = false;
    {
        let Some(flow) = owner
            .flows
            .setup
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let late = flow.late_save == Some((work, revision));
            if late && settlement_byte(bytes.as_slice()) == Some(1) {
                flow.late_save = None;
                flow.late_stage_revision = None;
                flow.terminal_plan.clear();
                flow.terminal_grant = None;
                flow.terminal_staged = None;
                flow.saved_committed = true;
                flow.phase = Phase::Completed;
                flow.outcome = VAULT_SETUP_OUTCOME_COMPLETED;
                flow.refusal = VAULT_SETUP_REFUSAL_NONE;
                flow.cleanup = flow.cleanup.max(1);
                flow.action = 0;
                flow.pending_work = VAULT_SETUP_WORK_NONE;
                flow.terminal_plan.push_back(TerminalStep::Retire);
                flow.issue_next_terminal();
                late_completed = true;
            } else if work == VAULT_SETUP_WORK_SAVE_STAGE
                && flow.late_stage_revision == Some(revision)
                && status == VAULT_SETUP_WORK_RESULT_OK
                && bytes.len() >= 32
                && bytes[..32].iter().any(|byte| *byte != 0)
            {
                flow.late_stage_revision = None;
                flow.terminal_staged = Some(Zeroizing::new(bytes[..32].to_vec()));
                flow.terminal_plan.push_front(TerminalStep::ReleaseStaged);
                if flow.action != VAULT_SETUP_ACTION_WORK {
                    flow.issue_next_terminal();
                }
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            } else if flow.pending_work == work && flow.revision == revision {
                flow.work_issued = None;
                return terminal_work_done(
                    &mut owner,
                    ticket,
                    work,
                    status,
                    revision,
                    bytes.as_slice(),
                    now_ms,
                );
            } else {
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            }
        }
    }
    if late_completed {
        crate::vault_api::setup_draft_reset();
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_COMPLETED, now_ms);
    }
    let (stale, is_word_work) = {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        // An acknowledgement may clear the action before the worker result
        // arrives; the pending work kind and exact revision still identify it.
        let stale = flow.revision != revision || flow.pending_work != work;
        // Never clear a newer claim for a delayed duplicate reply.
        if stale && flow.pending_work == work && flow.work_issued == Some(revision) {
            flow.work_issued = None;
        }
        let word_work = matches!(
            work,
            VAULT_SETUP_WORK_DRAFT_WORDS | VAULT_SETUP_WORK_QUIZ_CHOICES
        );
        (stale, word_work)
    };
    if stale {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return with_reply(
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms),
            VAULT_SETUP_OUTCOME_STALE,
        );
    }
    owner
        .flows
        .setup
        .flow
        .as_mut()
        .expect("flow exists")
        .work_issued = None;
    if is_word_work {
        if status != VAULT_SETUP_WORK_RESULT_OK {
            let cause = if status == VAULT_SETUP_WORK_RESULT_UNCERTAIN {
                SETUP_CAUSE_UNAVAILABLE
            } else {
                SETUP_CAUSE_INTERRUPTED
            };
            let ticket_for_erase = {
                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                flow.now_ms = now_ms;
                flow.quiz_end = stronger_cause(flow.quiz_end, cause);
                if flow.quiz_protected {
                    flow.quiz_cleanup_clean = false;
                }
                flow.quiz_packet = None;
                flow.settle(
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                    VAULT_SETUP_ACTION_SECRET_ERASE,
                );
                flow.awaiting_erase = true;
                flow.after_erase = AfterErase::Terminal {
                    phase: Phase::Failed,
                    outcome: VAULT_SETUP_OUTCOME_STORAGE,
                    refusal: VAULT_SETUP_REFUSAL_STORAGE,
                };
                flow.ticket
            };
            let _ = owner.flows.words.begin_erase(ticket_for_erase, cause);
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
        }
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.action = 0;
        flow.unacked = false;
        flow.pending_work = VAULT_SETUP_WORK_NONE;
        if work == VAULT_SETUP_WORK_DRAFT_WORDS {
            flow.delivered_words_revision = Some(revision);
            flow.delivered_quiz_revision = None;
            flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
        } else {
            flow.delivered_quiz_revision = Some(revision);
            flow.delivered_words_revision = None;
        }
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    save_work_done(&mut owner, ticket, work, status, revision, &bytes, now_ms)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum SaveDecision {
    Next(u32),
    Pending,
    Complete,
    Fail { outcome: u32, refusal: u32 },
}

pub(super) fn terminal_work_done(
    owner: &mut ViewingOwner,
    _ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = revision;
    {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.now_ms = now_ms;
        flow.work_issued = None;
        if status == VAULT_SETUP_WORK_RESULT_PENDING {
            flow.action = 0;
            flow.unacked = false;
            let delay = flow
                .terminal_retry_delay_ms
                .clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
            flow.terminal_retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
            flow.terminal_retry_at_ms = now_ms.saturating_add(delay);
            if flow.terminal_deadline.is_none() {
                flow.terminal_deadline = Some(CleanupDeadline::new(
                    now_ms,
                    now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            let ended = flow
                .terminal_deadline
                .as_mut()
                .is_some_and(|deadline| deadline.pending(now_ms));
            if !ended {
                return result_for(flow, flow.outcome, now_ms);
            }
        } else {
            flow.action = 0;
            flow.unacked = false;
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.terminal_retry_at_ms = 0;
            flow.terminal_retry_delay_ms = RETRY_FIRST_MS;
            flow.terminal_late_announced = false;
        }
    }
    let mut uncertain = false;
    let mut saved_now = false;
    let mut unchanged_proof = false;
    {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        if status != VAULT_SETUP_WORK_RESULT_PENDING {
            match work {
                VAULT_SETUP_WORK_RELEASE_GRANT => {
                    let clean = status == VAULT_SETUP_WORK_RESULT_OK
                        && matches!(settlement_byte(bytes), Some(0 | 1 | 3));
                    if !clean {
                        uncertain = true;
                    }
                }
                VAULT_SETUP_WORK_SAVE_RELEASE => match settlement_byte(bytes) {
                    Some(1) => saved_now = true,
                    Some(0) if status == VAULT_SETUP_WORK_RESULT_OK => {
                        unchanged_proof = true;
                    }
                    Some(3) if status == VAULT_SETUP_WORK_RESULT_OK && !flow.commit_taken => {
                        // Unknown handle is clean only before COMMIT was taken.
                    }
                    _ => uncertain = true,
                },
                VAULT_SETUP_WORK_BIOMETRIC_RETIRE => {
                    if status != VAULT_SETUP_WORK_RESULT_OK {
                        uncertain = true;
                    }
                }
                _ => return result_for(flow, flow.outcome, now_ms),
            }
            if saved_now {
                flow.terminal_grant = None;
                flow.terminal_staged = None;
                if let Some(mut identity) = flow.terminal_identity.take() {
                    identity.zeroize();
                }
                flow.saved_committed = true;
                flow.phase = Phase::Completed;
                flow.outcome = VAULT_SETUP_OUTCOME_COMPLETED;
                flow.refusal = VAULT_SETUP_REFUSAL_NONE;
                flow.cleanup = 0;
                flow.terminal_plan.clear();
                flow.terminal_plan.push_back(TerminalStep::Retire);
                flow.terminal_deadline = None;
                crate::vault_api::setup_draft_reset();
                flow.issue_next_terminal();
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            }
            if !uncertain && !matches!(work, VAULT_SETUP_WORK_SAVE_RELEASE if !unchanged_proof) {
                match work {
                    VAULT_SETUP_WORK_RELEASE_GRANT => flow.terminal_grant = None,
                    VAULT_SETUP_WORK_SAVE_RELEASE => flow.terminal_staged = None,
                    VAULT_SETUP_WORK_BIOMETRIC_RETIRE => flow.terminal_identity = None,
                    _ => {}
                }
            }
        }
    }
    if uncertain || status == VAULT_SETUP_WORK_RESULT_PENDING {
        mark_terminal_uncertain(owner, now_ms);
    } else {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        if work == VAULT_SETUP_WORK_SAVE_RELEASE
            && unchanged_proof
            && flow.outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
        {
            if let Some((phase, outcome, refusal)) = flow.terminal_fallback.take() {
                flow.phase = phase;
                flow.outcome = outcome;
                flow.refusal = refusal;
                flow.cleanup = 0;
            }
            if flow.terminal_identity.is_some()
                && !flow.terminal_plan.contains(&TerminalStep::RetireBiometric)
            {
                flow.terminal_plan.push_front(TerminalStep::RetireBiometric);
            }
        }
        flow.terminal_deadline = None;
        flow.issue_next_terminal();
    }
    let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
    let reply = flow.outcome;
    result_for(flow, reply, now_ms)
}

pub(super) fn terminal_uncertain_flow(flow: &mut SetupFlow, now_ms: u64) {
    if let Some((attempt, _, lock_reason)) = flow.addition_pending.take() {
        flow.addition_pending = Some((attempt, false, lock_reason));
    }
    flow.now_ms = now_ms;
    flow.action = 0;
    flow.unacked = false;
    flow.pending_work = VAULT_SETUP_WORK_NONE;
    flow.terminal_retry_at_ms = 0;
    flow.terminal_deadline = None;
    flow.cleanup = 2;
    flow.quiz_cleanup_clean = false;
    if !matches!(
        flow.outcome,
        VAULT_SETUP_OUTCOME_COMPLETED
            | VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
            | VAULT_SETUP_OUTCOME_SCREEN_CAPTURE
            | VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
    ) {
        flow.phase = Phase::Failed;
        flow.outcome = VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
        flow.refusal = VAULT_SETUP_REFUSAL_STORAGE;
    }
    flow.terminal_plan
        .retain(|step| *step != TerminalStep::RetireBiometric);
    if let Some(mut identity) = flow.terminal_identity.take() {
        identity.zeroize();
    }
    if let Some(mut grant) = flow.terminal_grant.take() {
        grant.zeroize();
    }
    if let Some(mut staged) = flow.terminal_staged.take() {
        staged.zeroize();
    }
    flow.issue_next_terminal();
}

pub(super) fn mark_terminal_uncertain(owner: &mut ViewingOwner, now_ms: u64) {
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    terminal_uncertain_flow(flow, now_ms);
    owner
        .lifecycle
        .session_control
        .report_work_fault(1 << VAULT_WORK_SETUP);
}

pub(super) fn save_work_done(
    owner: &mut ViewingOwner,
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let outcome_now = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        if flow.ticket != ticket {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        }
        {
            let Some(save) = flow.save.as_ref() else {
                return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
            };
            let deadline_passed = now_ms >= save.deadline_ms;
            let failed = || SaveDecision::Fail {
                outcome: VAULT_SETUP_OUTCOME_STORAGE,
                refusal: VAULT_SETUP_REFUSAL_STORAGE,
            };
            let stopped = || {
                if let Some(reason) = save.cancel_reason {
                    SaveDecision::Fail {
                        outcome: reason.outcome(),
                        refusal: reason.refusal(),
                    }
                } else if deadline_passed {
                    SaveDecision::Fail {
                        outcome: VAULT_SETUP_OUTCOME_EXPIRED,
                        refusal: VAULT_SETUP_REFUSAL_EXPIRED,
                    }
                } else {
                    failed()
                }
            };
            match work {
                VAULT_SETUP_WORK_SAVE_PREPARE => {
                    if status == VAULT_SETUP_WORK_RESULT_PENDING {
                        SaveDecision::Pending
                    } else if status != VAULT_SETUP_WORK_RESULT_OK {
                        if save.cancel_reason.is_some() || deadline_passed {
                            stopped()
                        } else {
                            failed()
                        }
                    } else if save.cancel_reason.is_some() || deadline_passed {
                        stopped()
                    } else {
                        SaveDecision::Next(VAULT_SETUP_WORK_SAVE_STAGE)
                    }
                }
                VAULT_SETUP_WORK_SAVE_STAGE => {
                    if status == VAULT_SETUP_WORK_RESULT_PENDING {
                        SaveDecision::Pending
                    } else if status != VAULT_SETUP_WORK_RESULT_OK
                        || bytes.len() < 32
                        || bytes[..32].iter().all(|byte| *byte == 0)
                    {
                        failed()
                    } else if save.cancel_reason.is_some() || deadline_passed {
                        stopped()
                    } else if flow.use_biometrics {
                        if bytes.len() == 49 && bytes[32..].iter().any(|byte| *byte != 0) {
                            SaveDecision::Next(VAULT_SETUP_WORK_BIOMETRIC_BIND)
                        } else {
                            // Biometrics were chosen but the stage returned no
                            // identity: fail closed and never save without it.
                            failed()
                        }
                    } else {
                        SaveDecision::Next(VAULT_SETUP_WORK_SAVE_COMMIT)
                    }
                }
                VAULT_SETUP_WORK_BIOMETRIC_BIND => {
                    if status == VAULT_SETUP_WORK_RESULT_PENDING {
                        SaveDecision::Pending
                    } else if matches!(
                        status,
                        VAULT_SETUP_WORK_RESULT_OK | VAULT_SETUP_WORK_RESULT_SKIPPED
                    ) {
                        if save.cancel_reason.is_some() || deadline_passed {
                            stopped()
                        } else {
                            SaveDecision::Next(VAULT_SETUP_WORK_SAVE_COMMIT)
                        }
                    } else {
                        // A failed bind or mismatch fails closed; only a user
                        // skipped prompt may continue without biometrics.
                        failed()
                    }
                }
                VAULT_SETUP_WORK_SAVE_COMMIT => {
                    // The commit settlement byte is the only durable proof. It
                    // wins over PENDING, cancellation, deadline and any failure code.
                    if settlement_byte(bytes) == Some(1) {
                        SaveDecision::Next(VAULT_SETUP_WORK_SAVE_ACK)
                    } else if status == VAULT_SETUP_WORK_RESULT_PENDING && !deadline_passed {
                        if save.cancel_reason.is_some() {
                            stopped()
                        } else {
                            SaveDecision::Pending
                        }
                    } else if matches!(
                        status,
                        VAULT_SETUP_WORK_RESULT_UNCERTAIN | VAULT_SETUP_WORK_RESULT_LOST
                    ) || matches!(settlement_byte(bytes), Some(2 | 3))
                        || (deadline_passed && status != VAULT_SETUP_WORK_RESULT_OK)
                        || settlement_byte(bytes).is_none()
                    {
                        SaveDecision::Fail {
                            outcome: VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                            refusal: VAULT_SETUP_REFUSAL_STORAGE,
                        }
                    } else {
                        stopped()
                    }
                }
                VAULT_SETUP_WORK_SAVE_ACK => {
                    if save.committed {
                        if deadline_passed {
                            SaveDecision::Complete
                        } else if status == VAULT_SETUP_WORK_RESULT_PENDING {
                            SaveDecision::Pending
                        } else {
                            // Once COMMIT proves durable storage, only completion
                            // is possible; an ACK error, Lock or cancel cannot undo it.
                            SaveDecision::Complete
                        }
                    } else if status == VAULT_SETUP_WORK_RESULT_PENDING && !deadline_passed {
                        SaveDecision::Pending
                    } else if matches!(
                        status,
                        VAULT_SETUP_WORK_RESULT_UNCERTAIN | VAULT_SETUP_WORK_RESULT_LOST
                    ) || matches!(settlement_byte(bytes), Some(2 | 3))
                        || deadline_passed
                    {
                        SaveDecision::Fail {
                            outcome: VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                            refusal: VAULT_SETUP_REFUSAL_STORAGE,
                        }
                    } else {
                        stopped()
                    }
                }
                _ => SaveDecision::Fail {
                    outcome: VAULT_SETUP_OUTCOME_INVALID_REQUEST,
                    refusal: VAULT_SETUP_REFUSAL_STORAGE,
                },
            }
        }
    };
    match outcome_now {
        SaveDecision::Pending => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.work_issued = None;
            if flow
                .save
                .as_ref()
                .is_some_and(|save| save.step == VAULT_SETUP_WORK_SAVE_COMMIT)
            {
                // PENDING means the commit could not claim the entry and
                // nothing was written; a later cancel or Lock ends it.
                flow.commit_taken = false;
            }
            let (step, delay) = {
                let save = flow.save.as_mut().expect("save exists");
                if save.step == VAULT_SETUP_WORK_SAVE_COMMIT {
                    save.commit_started = false;
                }
                let delay = save.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
                save.retry_delay_ms = (delay.saturating_mul(2)).min(RETRY_MAX_MS);
                save.retry_at_ms = now_ms.saturating_add(delay);
                (save.step, delay)
            };
            let _ = delay;
            flow.pending_work = step;
            flow.action = 0;
            flow.unacked = false;
            flow.revision = flow.revision.saturating_add(1).max(1);
            flow.generation = flow.generation.wrapping_add(1);
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        SaveDecision::Next(next) => {
            {
                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                flow.work_issued = None;
                if work == VAULT_SETUP_WORK_SAVE_COMMIT {
                    // Once commit proves durable storage, only completion is
                    // possible; acknowledgement may fail, be cancelled or time out.
                    flow.saved_committed = true;
                }
                let save = flow.save.as_mut().expect("save exists");
                if work == VAULT_SETUP_WORK_SAVE_COMMIT {
                    save.committed = true;
                    save.authorization.zeroize();
                    save.identity.zeroize();
                }
                if work == VAULT_SETUP_WORK_SAVE_STAGE {
                    save.staged_handle = Zeroizing::new(bytes[..32].to_vec());
                    // The setup authorization is spent by the stage call;
                    // later steps use only the staged wallet handle.
                    save.authorization.zeroize();
                    if next == VAULT_SETUP_WORK_BIOMETRIC_BIND {
                        save.identity = Zeroizing::new(bytes[32..].to_vec());
                        save.bound_identity = save.identity.clone();
                        save.bind_attempted = true;
                    }
                }
                if work == VAULT_SETUP_WORK_BIOMETRIC_BIND {
                    if status == VAULT_SETUP_WORK_RESULT_OK {
                        save.bound = true;
                    } else {
                        save.bound = false;
                        save.bind_attempted = false;
                        save.bound_identity.zeroize();
                        flow.use_biometrics = false;
                        flow.feedback = VAULT_SETUP_FEEDBACK_BIOMETRIC_SKIPPED;
                    }
                    save.identity.zeroize();
                }
                if work == VAULT_SETUP_WORK_SAVE_STAGE && next == VAULT_SETUP_WORK_SAVE_COMMIT {
                    flow.use_biometrics = false;
                }
                save.step = next;
                save.retry_at_ms = 0;
                save.retry_delay_ms = RETRY_FIRST_MS;
                flow.pending_work = next;
                flow.action = VAULT_SETUP_ACTION_WORK;
                flow.revision = flow.revision.saturating_add(1).max(1);
                flow.unacked = true;
                flow.generation = flow.generation.wrapping_add(1);
            }
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        SaveDecision::Complete => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.complete_saved();
            result_for(flow, VAULT_SETUP_OUTCOME_COMPLETED, now_ms)
        }
        SaveDecision::Fail { outcome, refusal } => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.work_issued = None;
            if work == VAULT_SETUP_WORK_SAVE_COMMIT
                && status == VAULT_SETUP_WORK_RESULT_OK
                && settlement_byte(bytes) == Some(0)
            {
                flow.commit_taken = false;
            }
            let cleanup_uncertain = outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
            if work == VAULT_SETUP_WORK_SAVE_STAGE
                && status == VAULT_SETUP_WORK_RESULT_OK
                && bytes.len() >= 32
                && bytes[..32].iter().any(|byte| *byte != 0)
                && let Some(save) = flow.save.as_mut()
            {
                save.staged_handle = Zeroizing::new(bytes[..32].to_vec());
                save.authorization.zeroize();
            }
            let phase = if outcome == VAULT_SETUP_OUTCOME_CANCELLED {
                Phase::Cancelled
            } else {
                Phase::Failed
            };
            flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_RETIRE);
            flow.cleanup = if cleanup_uncertain { 2 } else { 0 };
            // An in-flight commit or acknowledgment may still be proved
            // durable by its late result, including a lost reply. A PENDING
            // answer never wrote anything.
            if status != VAULT_SETUP_WORK_RESULT_PENDING
                && matches!(
                    work,
                    VAULT_SETUP_WORK_SAVE_COMMIT | VAULT_SETUP_WORK_SAVE_ACK
                )
            {
                flow.late_save = Some((work, revision));
            }
            result_for(flow, outcome, now_ms)
        }
    }
}

pub(super) fn discard_save_claim(ticket: u64, revision: u32, work: u32) {
    let mut owner = crate::viewing_api::cleanup_lock();
    if let Some(flow) = owner.flows.setup.flow.as_mut()
        && flow.ticket == ticket
        && flow.revision == revision
        && flow
            .save_claim
            .as_ref()
            .is_some_and(|(kind, _)| *kind == work)
    {
        flow.save_claim = None;
    }
}

pub(crate) fn execute_save(
    ticket: u64,
    revision: u32,
    work: u32,
    root: &[u8],
    os: &[u8],
) -> Option<Zeroizing<Vec<u8>>> {
    use crate::wallet_api::steps;
    let (claim, restore, biometrics) = {
        // Even a poisoned owner may be opened for erasure, never execution.
        let mut owner = match healthy_lock() {
            Ok(owner) => owner,
            Err(_) => {
                discard_save_claim(ticket, revision, work);
                return None;
            }
        };
        let flow = owner.flows.setup.flow.as_mut()?;
        if flow.ticket != ticket || flow.revision != revision {
            return None; // A stale call must not consume a successor's claim.
        }
        // A different work kind does not own this claim, even at the same revision.
        if flow.save_claim.as_ref()?.0 != work {
            return None;
        }
        let (_, claim) = flow.save_claim.take()?;
        if flow.work_issued != Some(revision) {
            return None;
        }
        (
            claim,
            flow.mode == VAULT_SETUP_MODE_RESTORE,
            flow.use_biometrics,
        )
    };
    // Wallet storage may re-enter Viewing. No owner lock crosses this call.
    let reply = match work {
        VAULT_SETUP_WORK_SAVE_PREPARE if root.len() == 64 && os.len() == 24 => {
            steps::setup_prepare(root, os)
        }
        VAULT_SETUP_WORK_SAVE_STAGE if root.len() == 64 && os.len() == 7 && claim.len() == 64 => {
            let mut metadata = [0; 8];
            metadata[0] = if restore { 2 } else { 1 };
            metadata[1..].copy_from_slice(os);
            steps::setup_stage(root, &claim[..32], &claim[32..], &metadata)
        }
        VAULT_SETUP_WORK_SAVE_COMMIT if claim.len() == 32 => steps::commit(&claim),
        VAULT_SETUP_WORK_SAVE_ACK if claim.len() == 32 => steps::acknowledge(&claim),
        VAULT_SETUP_WORK_SAVE_RELEASE | VAULT_SETUP_WORK_RELEASE_GRANT if claim.len() == 32 => {
            steps::cancel(&claim)
        }
        _ => return None,
    };
    let staged = work == VAULT_SETUP_WORK_SAVE_STAGE
        && reply.code == steps::STEP_PENDING
        && !reply.token_is_empty();
    let status = match reply.code {
        _ if staged => VAULT_SETUP_WORK_RESULT_OK,
        steps::STEP_OK => VAULT_SETUP_WORK_RESULT_OK,
        steps::STEP_PENDING => VAULT_SETUP_WORK_RESULT_PENDING,
        steps::STEP_STORAGE => VAULT_SETUP_WORK_RESULT_STORAGE,
        _ => VAULT_SETUP_WORK_RESULT_FAILED,
    };
    let mut packet = Zeroizing::new(Vec::with_capacity(53));
    packet.extend_from_slice(&status.to_be_bytes());
    if staged {
        packet.extend_from_slice(&reply.token);
        if biometrics && reply.extra.len() == 17 {
            packet.extend_from_slice(&reply.extra);
        }
    } else if !matches!(
        work,
        VAULT_SETUP_WORK_SAVE_STAGE | VAULT_SETUP_WORK_SAVE_PREPARE
    ) {
        packet.extend_from_slice(&reply.extra);
    }
    Some(packet)
}

#[cfg(test)]
#[test]
fn missing_setup_claim_never_dispatches_wallet_work() {
    let _guard = crate::global_c_abi_test_guard();
    assert!(execute_save(0, 0, VAULT_SETUP_WORK_SAVE_COMMIT, &[], &[]).is_none());
}
