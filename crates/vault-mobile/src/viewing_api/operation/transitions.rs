use super::*;

/// What a credential call returns. The fields are the existing lifecycle
/// result so native keeps one effect/reply contract; `ticket` is the exact
/// credential ticket and `reply` is an explicit `VAULT_CREDENTIAL_OUTCOME_*`.
pub(super) fn result_for(flow: &CredentialFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    if flow.pending_effect() {
        result.dirty_owners = crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL;
    }
    result.ticket = flow.ticket;
    result.reply = reply;
    result.wake_ms = flow.next_wake(now_ms).unwrap_or(0);
    result
}

pub(super) fn refused_result(reply: u32) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.reply = reply;
    result
}

pub(super) fn invalid_result() -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.status = VaultNativeStatus::InvalidInput;
    result.reply = VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST;
    result
}

pub(super) fn copy_bounded(
    bytes: *const u8,
    len: usize,
    limit: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if len > limit || (len != 0 && bytes.is_null()) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    if len == 0 {
        return Ok(Zeroizing::new(Vec::new()));
    }
    // SAFETY: the caller keeps `len` readable bytes alive for this call and
    // `len` is bounded before any slice is formed.
    let source = unsafe { std::slice::from_raw_parts(bytes, len) };
    Ok(Zeroizing::new(source.to_vec()))
}

pub(super) fn valid_session(session: &[u8]) -> bool {
    session.len() == 8 && session.iter().any(|b| *b != 0)
}

pub(super) fn selected_credential_identity(owner: &ViewingOwner) -> Option<[u8; 17]> {
    if crate::viewing_api::selection_mutation_pending(owner) {
        return None;
    }
    let wallet = owner.selection.wallet.as_ref()?;
    let mut identity = [0u8; 17];
    identity[0] = wallet.credential_method() as u8;
    identity[1..].copy_from_slice(&wallet.selection().wallet_id());
    Some(identity)
}

#[allow(clippy::too_many_arguments)]
pub(super) fn begin_inner(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: &[u8],
    session: &[u8],
    now_ms: u64,
    facts: u32,
    expected_signing_policy: u32,
    clock_boot: [u8; 16],
) -> VaultLifecycleResult {
    if ticket == 0
        || !valid_kind(kind)
        || initial_prompt_purpose(kind, purpose).is_none()
        || !valid_method(method)
        || facts & !KNOWN_FACTS != 0
        || facts & VAULT_FACT_FOREGROUND == 0
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return invalid_result();
    }
    let reauthorize = reauthorize_kind(kind);
    let (biometric_purpose, expected_policy, verification_only) = if reauthorize {
        if !valid_session(session) {
            return invalid_result();
        }
        let Some(biometric_purpose) = intent_biometric_purpose(kind, intent) else {
            return invalid_result();
        };
        let verification_only = match kind {
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL => intent.len() == 32,
            VAULT_CREDENTIAL_KIND_NETWORK_SWITCH => true,
            _ => false,
        };
        if !matches!(
            expected_signing_policy,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
                | VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        ) {
            return invalid_input();
        }
        (
            biometric_purpose,
            Some(expected_signing_policy),
            verification_only,
        )
    } else {
        if expected_signing_policy != 0 {
            return invalid_input();
        }
        if !intent.is_empty() || !session.is_empty() {
            return invalid_input();
        }
        (simple_biometric_purpose(kind), None, false)
    };
    if parent == ticket {
        return invalid_input();
    }
    let expected_parent = match kind {
        VAULT_CREDENTIAL_KIND_SETUP => Some(VAULT_WORK_SETUP),
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL => Some(VAULT_WORK_SIGNING_ROUND),
        _ => None,
    };
    match expected_parent {
        Some(_) => {
            if parent == 0 {
                return invalid_input();
            }
        }
        None if parent != 0 => return invalid_input(),
        None => {}
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    if let Some(parent_kind) = expected_parent {
        let live = owner.lifecycle.private_work.live(parent);
        let kinds = owner.lifecycle.private_work.kinds_of(&[parent]);
        let exact = live && kinds == 1 << parent_kind;
        let adopted_round = kind == VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            && parent_kind == VAULT_WORK_SIGNING_ROUND
            && live
            && kinds == 1 << crate::viewing_api::private_work::VAULT_WORK_UNIFIED_SCAN
            && crate::viewing_api::unified_flow::owns_adopted_request_round(&owner, parent);
        if !exact && !adopted_round {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        }
    }
    let admission = if parent == 0 {
        crate::viewing_api::admission::credential_start(&owner, facts, ticket)
    } else {
        crate::viewing_api::admission::decide_child(&owner, facts)
    };
    if admission != VAULT_ADMISSION_OK {
        let reply = match admission {
            VAULT_ADMISSION_STORAGE => VAULT_CREDENTIAL_OUTCOME_STORAGE,
            VAULT_ADMISSION_INACTIVE => VAULT_CREDENTIAL_OUTCOME_INACTIVE,
            _ => VAULT_CREDENTIAL_OUTCOME_BUSY,
        };
        return refused_result(reply);
    }
    if !owner.lifecycle.private_work.live(ticket)
        || owner.lifecycle.private_work.kinds_of(&[ticket]) != 1 << VAULT_WORK_CREDENTIAL
    {
        return invalid_input();
    }
    if owner.flows.passphrase_account.active() || owner.flows.addition.active() {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_BUSY);
    }
    if kind == VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
        && owner.flows.operation.approval_consumed(intent)
    {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_CONSUMED);
    }
    // A credential that belongs to the active protected slot's own ticket is
    // allowed; every other credential start is refused while the slot is busy.
    if owner.flows.protected.slot_busy_except(ticket)
        || owner.flows.operation.active()
        || owner.settings.biometric_settings.active()
        || owner.settings.presentation_write.active()
    {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_BUSY);
    }
    let admission_identity = if reauthorize {
        let Some(identity) = selected_credential_identity(&owner) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE);
        };
        Some(identity)
    } else {
        None
    };
    let mut dropped_grants = Vec::new();
    let mut dropped_ticket = 0u64;
    if let Some(mut old) = owner.flows.operation.flow.take() {
        dropped_ticket = old.ticket;
        dropped_grants.append(&mut old.release.take_grants());
        if let Some(grant) = old.grant.take()
            && grant.len() == 32
            && grant.iter().any(|byte| *byte != 0)
        {
            dropped_grants.push(grant);
        }
        if let Some(approval) = old.consumed_approval {
            owner
                .flows
                .operation
                .remember_approval(approval, old.parent);
        }
    }
    let flow = CredentialFlow::new(
        ticket,
        kind,
        purpose,
        parent,
        method,
        intent,
        session,
        now_ms,
        expected_policy,
        admission_identity,
        biometric_purpose,
        clock_boot,
        verification_only,
    );
    let result = result_for(&flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    owner.flows.operation.flow = Some(flow);
    drop(owner);
    release_credential_grants_off_main(dropped_ticket, dropped_grants);
    result
}

pub(super) fn invalid_input() -> VaultLifecycleResult {
    let mut result = invalid_result();
    result.status = VaultNativeStatus::InvalidInput;
    result
}

pub(super) fn invalid_input_result() -> VaultLifecycleResult {
    invalid_input()
}

/// Starts a credential flow on a live `VAULT_WORK_CREDENTIAL` ticket.
/// # Safety
/// `intent` and `session` must be null or readable for their stated lengths
/// during this call; the lengths are bounded before any slice is formed.
#[allow(clippy::too_many_arguments)]
pub(super) unsafe fn credential_begin_impl(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: *const u8,
    intent_len: usize,
    session: *const u8,
    session_len: usize,
    now_ms: u64,
    facts: u32,
    expected_signing_policy: u32,
    clock: *const u8,
    clock_len: usize,
) -> VaultLifecycleResult {
    if clock_len != 24 {
        return invalid_input_result();
    }
    let clock = match copy_bounded(clock, clock_len, 24) {
        Ok(value) if value.len() == 24 => value,
        _ => return invalid_input_result(),
    };
    let mut clock_boot = [0u8; 16];
    clock_boot.copy_from_slice(&clock[..16]);
    if clock_boot.iter().all(|byte| *byte == 0) {
        return invalid_input_result();
    }
    let intent = match copy_bounded(intent, intent_len, 64) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    let session = match copy_bounded(session, session_len, 16) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    begin_inner(
        ticket,
        kind,
        purpose,
        parent,
        method,
        &intent,
        &session,
        now_ms,
        facts,
        expected_signing_policy,
        clock_boot,
    )
}

/// Publish an attempt boundary to the matching protected parent and slot
/// before releasing Viewing. Zero means no credential has been submitted.
pub(super) fn attempt_result(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let flow = owner
        .flows
        .operation
        .current(ticket)
        .expect("current credential attempt");
    let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    let deadline = if flow.deadline_started {
        flow.deadline_ms
    } else {
        0
    };
    match flow.kind {
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL => {
            crate::viewing_api::reveal_flow::authorization_deadline(owner, ticket, deadline)
        }
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH => {
            crate::viewing_api::network::protected_switch::authorization_deadline(
                owner, ticket, deadline,
            )
        }
        _ => {}
    }
    result
}

/// Submits the one-use prompt token. No credential bytes cross this call.
/// # Safety
/// `token` must be null or readable for `token_len` bytes during this call.
pub(super) unsafe fn credential_submit_impl(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let supplied = match copy_bounded(token, token_len, 32) {
        Ok(value) if value.len() == 32 => value,
        _ => return invalid_input_result(),
    };
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::Prompt {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            drop(owner);
            return cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms);
        }
        let valid = flow
            .challenge_token
            .as_ref()
            .is_some_and(|stored| constant_time_equal(stored.as_slice(), supplied.as_slice()));
        if !valid {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if let Some(previous) = flow.challenge_token.as_mut() {
            previous.zeroize();
        }
        flow.challenge_token = None;
        if flow.delay_until > now_ms {
            flow.delay_ms = flow.delay_until.saturating_sub(now_ms);
            let purpose = flow.prompt_purpose;
            let feedback = flow.feedback;
            flow.set_prompt(purpose, feedback);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        flow.delay_ms = 0;
        flow.delay_until = 0;
        // A first new PIN entry only advances to Confirm. The candidate stays
        // in native's zeroizing buffer; Rust compares both in probe.
        let confirms_pin = flow.method == VAULT_CREDENTIAL_METHOD_PIN
            && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_SET
            && ((flow.kind == VAULT_CREDENTIAL_KIND_SETUP
                && flow.purpose == VAULT_CREDENTIAL_PURPOSE_SET)
                || flow.kind == VAULT_CREDENTIAL_KIND_CHANGE);
        if confirms_pin {
            flow.set_prompt(
                VAULT_CREDENTIAL_PURPOSE_CONFIRM,
                VAULT_CREDENTIAL_FEEDBACK_NONE,
            );
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if !flow.deadline_started {
            flow.deadline_ms = now_ms.saturating_add(FLOW_TIMEOUT_MS);
            flow.deadline_started = true;
        }
        // The root is read only after the user submitted the credential. No
        // unwrapped root outlives the prompt or a Lock.
        flow.generation = flow.generation.wrapping_add(1);
        flow.advance(Phase::Root, VAULT_CREDENTIAL_ACTION_ROOT_READ);
        attempt_result(&mut owner, ticket, now_ms)
    }
}

/// Reports a prompt closed without a submission. `reason` is one of the
/// `VAULT_CREDENTIAL_PROMPT_DONE_*` codes. Confirm Back rewinds only setup's
/// Set/Confirm child and keeps its original parent authority and deadline.
pub(super) fn credential_prompt_done_impl(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err()
        || !matches!(
            reason,
            VAULT_CREDENTIAL_PROMPT_DONE_BACK | VAULT_CREDENTIAL_PROMPT_DONE_CANCEL
        )
    {
        return invalid_input_result();
    }
    let mut expire_now = false;
    let mut cancel_reason = VAULT_CREDENTIAL_REASON_USER;
    {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.release.reason().is_some() {
            cancel_reason = flow
                .release
                .reason()
                .unwrap_or(VAULT_CREDENTIAL_REASON_USER);
            if flow.expired(now_ms) {
                expire_now = true;
            }
        } else if flow.phase != Phase::Prompt {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        } else if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        } else if flow.expired(now_ms) {
            expire_now = true;
            cancel_reason = VAULT_CREDENTIAL_REASON_EXPIRED;
        } else if reason == VAULT_CREDENTIAL_PROMPT_DONE_BACK
            && (flow.kind == VAULT_CREDENTIAL_KIND_SETUP
                || (flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
                    && flow.grant.as_ref().is_some_and(|grant| {
                        grant.len() == 32 && grant.iter().any(|byte| *byte != 0)
                    })))
            && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM
        {
            flow.feedback = VAULT_CREDENTIAL_FEEDBACK_NONE;
            flow.delay_ms = 0;
            flow.delay_until = 0;
            if let Some(previous) = flow.challenge_token.as_mut() {
                previous.zeroize();
            }
            flow.challenge_token = None;
            flow.set_prompt(VAULT_CREDENTIAL_PURPOSE_SET, VAULT_CREDENTIAL_FEEDBACK_NONE);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        } else {
            if let Some(previous) = flow.challenge_token.as_mut() {
                previous.zeroize();
            }
            flow.challenge_token = None;
            flow.release.remember_reason(VAULT_CREDENTIAL_REASON_USER);
        }
    }
    if expire_now {
        cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms)
    } else {
        cancel_flow_inner(ticket, cancel_reason, now_ms)
    }
}

pub(super) fn biometric_done_inner(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if !matches!(
        outcome,
        VAULT_CREDENTIAL_BIOMETRIC_SUCCESS
            | VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
            | VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE
            | VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT
            | VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED
            | VAULT_CREDENTIAL_BIOMETRIC_STORAGE
            | VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED
    ) {
        return invalid_input_result();
    }
    let mut cleanup_needed = false;
    let mut cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
    let mut retry_unlock = false;
    let result = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if flow.revision != revision {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::Biometric {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            drop(owner);
            return cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms);
        }
        match outcome {
            VAULT_CREDENTIAL_BIOMETRIC_SUCCESS => {
                flow.after_pin_proof();
                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
            }
            VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED => {
                // Only a proven enrollment change retires the factor. The
                // native work deletes the binding/record before an outcome is
                // published; unknown/unreadable policy never reaches here.
                let continue_with_credential = matches!(
                    flow.biometric_purpose,
                    VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
                        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE
                );
                flow.retire_continue = continue_with_credential;
                flow.prepared_outcome = Some(if continue_with_credential {
                    VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                } else {
                    VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED
                });
                flow.advance(
                    Phase::RetireBiometric,
                    VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC,
                );
                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
            }
            VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
            | VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE
            | VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT => {
                if flow.biometric_purpose == VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
                    && flow.kind != VAULT_CREDENTIAL_KIND_CHANGE
                {
                    retry_unlock = true;
                    let feedback = match outcome {
                        VAULT_CREDENTIAL_BIOMETRIC_CANCELLED => {
                            VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED
                        }
                        VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT => {
                            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT
                        }
                        _ => VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE,
                    };
                    flow.feedback = feedback;
                    flow.delay_ms = 0;
                    flow.delay_until = 0;
                    flow.prompt_purpose = VAULT_CREDENTIAL_PURPOSE_UNLOCK;
                    cleanup_needed = true;
                    cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_NONE;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                } else {
                    let outcome = if outcome == VAULT_CREDENTIAL_BIOMETRIC_CANCELLED {
                        VAULT_CREDENTIAL_OUTCOME_CANCELLED
                    } else {
                        VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE
                    };
                    cleanup_needed = true;
                    cleanup_outcome = outcome;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                }
            }
            _ => {
                cleanup_needed = true;
                cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
            }
        }
    };
    if cleanup_needed {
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
        let canceled = cancel_wallet(token);
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        let truth = flow.release.complete_cancel(canceled, commit_sent);
        let outcome = match cleanup_outcome {
            VAULT_CREDENTIAL_OUTCOME_NONE => {
                if truth == ReleaseTruth::Clean {
                    VAULT_CREDENTIAL_OUTCOME_NONE
                } else {
                    outcome_for_truth(truth, VAULT_CREDENTIAL_OUTCOME_NONE)
                }
            }
            base => outcome_for_truth(truth, base),
        };
        if !flow.active() {
            set_ended_outcome(flow, cleanup_outcome, truth);
            return result_for(flow, flow.outcome, now_ms);
        }
        flow.release.clear_token();
        flow.identity = None;
        flow.root = None;
        if retry_unlock && outcome == VAULT_CREDENTIAL_OUTCOME_NONE {
            if let Some(reason) = flow.release.reason() {
                // A Back/Lock/background cancel that arrived while the clean
                // unlock release ran ends the flow instead of re-prompting.
                let outcome = outcome_for_truth(truth, base_cancel_outcome(reason));
                flow.complete(outcome);
                return result_for(flow, outcome, now_ms);
            }
            let purpose = VAULT_CREDENTIAL_PURPOSE_UNLOCK;
            let feedback = flow.feedback;
            flow.delay_ms = 0;
            flow.delay_until = 0;
            flow.set_prompt(purpose, feedback);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    }
    result
}

pub(super) fn credential_biometric_done_impl(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    biometric_done_inner(ticket, revision, outcome, now_ms)
}

pub(super) fn credential_cancel_impl(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err()
        || !matches!(
            reason,
            VAULT_CREDENTIAL_REASON_USER
                | VAULT_CREDENTIAL_REASON_BACKGROUND
                | VAULT_CREDENTIAL_REASON_LOCK
                | VAULT_CREDENTIAL_REASON_EXPIRED
                | VAULT_CREDENTIAL_REASON_SELECTION_REPLACED
                | VAULT_CREDENTIAL_REASON_DETACHED
                | VAULT_CREDENTIAL_REASON_CAPTURE
        )
    {
        return invalid_input_result();
    }
    cancel_flow_inner(ticket, reason, now_ms)
}

pub(super) fn credential_step_impl(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let acknowledge = {
        let Ok(owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        owner
            .flows
            .operation
            .current(ticket)
            .is_some_and(|flow| flow.active() && flow.phase == Phase::Ack)
    };
    if acknowledge {
        credential_acknowledge_impl(ticket, now_ms)
    } else {
        credential_commit_impl(ticket, now_ms)
    }
}

/// Acknowledges the exact ticket and action revision. An old or foreign
/// acknowledgement is ignored, never an error. A matching one clears the
/// current action (and the pending effect) without bumping the revision.
pub(super) fn credential_ack_action_impl(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        // Unknown/old acknowledgements are ignored.
        return refused_result(VAULT_CREDENTIAL_OUTCOME_NONE);
    };
    if revision != 0 && flow.revision == revision {
        flow.action = 0;
        flow.unacked = false;
    }
    let reply = if flow.active() {
        VAULT_CREDENTIAL_OUTCOME_NONE
    } else {
        flow.outcome
    };
    result_for(flow, reply, now_ms.max(flow.now_ms))
}

/// Repeats the pending credential effect after any ordinary lifecycle event
/// and adds the credential deadline to the single wake when due.
pub(in crate::viewing_api) fn credential_follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    if owner.flows.operation.follow(now_ms) {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL;
    }
    let wake = owner.flows.operation.wake(now_ms);
    if let Some(wake) = wake {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}
