use super::*;

/// Starts one untimed passphrase-account input flow on a live `VAULT_WORK_CREDENTIAL`
/// ticket. The 300-second attempt deadline starts only on an accepted submit.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_begin(
    ticket: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
        };
        let now_ms = owner.observe_clock(now_ms);
        if facts & VAULT_FACT_CLEANUP_FAULT != 0
            || owner.lifecycle.session_control.cleanup_faulted()
        {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE);
        }
        match admission::decide_start(&owner, facts) {
            VAULT_ADMISSION_OK => {}
            VAULT_ADMISSION_STORAGE => {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE);
            }
            VAULT_ADMISSION_INACTIVE => {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE);
            }
            _ => return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY),
        }
        if facts & VAULT_FACT_UNCOVERED == 0 {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE);
        }
        if !owner
            .lifecycle
            .private_work
            .live_kind(ticket, VAULT_WORK_CREDENTIAL)
        {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE);
        }
        if owner.blocks_passphrase_account() {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY);
        }
        if owner.selection.base_ready.is_none() {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE);
        }
        let capability = match mint_capability() {
            Ok(value) => value,
            Err(_) => return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE),
        };
        let flow = PassphraseAccountFlow::new(ticket, capability, now_ms);
        let result = result_for(&flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms);
        owner.flows.passphrase_account.flow = Some(flow);
        result
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_snapshot(ticket: u64) -> VaultPassphraseAccountSnapshot {
    catch_unwind(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultPassphraseAccountSnapshot::default();
        };
        owner
            .flows
            .passphrase_account
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket && ticket != 0)
            .map(PassphraseAccountFlow::snapshot)
            .unwrap_or_default()
    })
    .unwrap_or_default()
}

/// Copies the active one-use 32-byte input capability into `out[32]`.
/// Refused during retry cleanup so a new capability is never readable before
/// cleanup completes.
///
/// # Safety
/// `out` must be valid for writing 32 bytes for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_passphrase_account_token(
    ticket: u64,
    out: *mut u8,
) -> VaultNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if ticket == 0 || out.is_null() {
            return VaultNativeStatus::InvalidInput;
        }
        let owner = match healthy_lock() {
            Ok(value) => value,
            Err(status) => return status,
        };
        let Some(flow) = owner
            .flows
            .passphrase_account
            .flow
            .as_ref()
            .filter(|flow| flow.ticket == ticket)
        else {
            return VaultNativeStatus::ViewingStale;
        };
        if flow.phase != Phase::Input || flow.retired || !owner.lifecycle.private_work.live(ticket)
        {
            return VaultNativeStatus::Pending;
        }
        let Some(capability) = flow.capability.as_ref() else {
            return VaultNativeStatus::Pending;
        };
        // SAFETY: `out` is non-null and the caller guarantees 32 writable bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(capability.as_ptr(), out, CAPABILITY_BYTES);
        }
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Submits one passphrase-account pair against the exact one-use capability.
///
/// # Safety
/// `token` must remain valid for `token_len` bytes, and each nonempty input
/// buffer must remain valid, readable, and unchanged for its exact length
/// during this call. A zero-length input may use a null pointer. Native clears
/// its mutable source buffers on return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_passphrase_account_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    first: *const u8,
    first_len: usize,
    confirmation: *const u8,
    confirmation_len: usize,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || token.is_null()
            || token_len != CAPABILITY_BYTES
            || (first_len != 0 && first.is_null())
            || (confirmation_len != 0 && confirmation.is_null())
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        // SAFETY: Checked non-null and exact 32-byte length above.
        let supplied_token = unsafe { std::slice::from_raw_parts(token, CAPABILITY_BYTES) };
        let submitted_at;
        let under_cover = {
            let mut owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal),
            };
            let now_ms = owner.observe_clock(now_ms);
            submitted_at = now_ms;
            let live = owner.lifecycle.private_work.live(ticket);
            let admitted = owner.lifecycle.auto_lock.admitted();
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase != Phase::Input || flow.cancel_reason.is_some() {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED, now_ms);
            }
            if !live || flow.retired {
                let result = result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED, now_ms);
                flow.wipe_capability();
                owner.flows.passphrase_account.flow = None;
                return result;
            }
            if facts & VAULT_FACT_FOREGROUND == 0 || facts & VAULT_FACT_UNCOVERED == 0 || !admitted
            {
                let reason =
                    if facts & VAULT_FACT_UNCOVERED == 0 && facts & VAULT_FACT_FOREGROUND != 0 {
                        CancelReason::Cover
                    } else {
                        CancelReason::Background
                    };
                flow.enter_cancelling(reason, now_ms);
                Some(result_for(flow, reason.outcome(), now_ms))
            } else {
                let Some(stored) = flow.capability.as_ref() else {
                    return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED, now_ms);
                };
                if !constant_time_equal(stored.as_slice(), supplied_token) {
                    return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED, now_ms);
                }
                // One-use capability is spent and zeroized before reading any input.
                flow.wipe_capability();
                None
            }
        };
        if let Some(result) = under_cover {
            return result;
        }
        let enter_retry = |feedback: u32| -> VaultLifecycleResult {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
            };
            if flow.phase != Phase::Input || flow.retired || flow.cancel_reason.is_some() {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED, now_ms);
            }
            flow.now_ms = now_ms;
            flow.retry_feedback = feedback;
            flow.input_cleanup_done = false;
            flow.context_drained = true;
            flow.context_active = false;
            flow.cleanup_deadline = now_ms
                .checked_add(CANCEL_TIMEOUT_MS)
                .map(|base_ms| CleanupDeadline::new(now_ms, base_ms));
            flow.retry_at_ms = 0;
            flow.retry_delay_ms = RETRY_FIRST_MS;
            flow.phase = Phase::RetryCleanup;
            flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_CANCEL;
            flow.bump();
            result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms)
        };
        if first_len > MAX_RAW_PASSPHRASE_BYTES || confirmation_len > MAX_RAW_PASSPHRASE_BYTES {
            return enter_retry(VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_LIMIT);
        }
        let first = if first_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: Nonzero length and non-null pointer were checked above.
            Zeroizing::new(unsafe { std::slice::from_raw_parts(first, first_len) }.to_vec())
        };
        let confirmation = if confirmation_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: Nonzero length and non-null pointer were checked above.
            Zeroizing::new(
                unsafe { std::slice::from_raw_parts(confirmation, confirmation_len) }.to_vec(),
            )
        };
        let passphrase = match passphrase_context::parse_passphrase_pair(first, confirmation) {
            Ok(value) => value,
            Err(VaultNativeStatus::PassphraseMismatch) => {
                return enter_retry(VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_MISMATCH);
            }
            Err(VaultNativeStatus::InvalidInput) => {
                return enter_retry(VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_INVALID);
            }
            Err(VaultNativeStatus::ResourceLimit) => {
                return enter_retry(VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_LIMIT);
            }
            Err(_) => return enter_retry(VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_INVALID),
        };
        let Some(deadline) = submitted_at.checked_add(ATTEMPT_TIMEOUT_MS) else {
            return invalid_result();
        };
        let context_token = match passphrase_context::begin_and_install_authorization(passphrase) {
            Ok(token) => token,
            Err(status) => {
                let (phase, outcome) = match status {
                    VaultNativeStatus::Pending => {
                        (Phase::Failed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY)
                    }
                    VaultNativeStatus::ViewingUnavailable | VaultNativeStatus::Unavailable => {
                        (Phase::Failed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE)
                    }
                    _ => (Phase::Failed, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE),
                };
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let now_ms = owner.observe_clock(now_ms);
                let Some(flow) = owner
                    .flows
                    .passphrase_account
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                else {
                    return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
                };
                if flow.phase != Phase::Input || flow.cancel_reason.is_some() {
                    let reply = flow.current_reply();
                    return result_for(flow, reply, now_ms);
                }
                flow.set_terminal(phase, outcome);
                return result_for(flow, outcome, now_ms);
            }
        };
        #[cfg(test)]
        AFTER_SUBMIT_INSTALL.with(|hook| {
            if let Some(hook) = hook.borrow_mut().take() {
                hook();
            }
        });
        let mut abort_token = Some(context_token);
        let mut abort_reply = refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
        {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let live = owner.lifecycle.private_work.live(ticket);
            if let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            {
                if flow.phase != Phase::Input || flow.cancel_reason.is_some() {
                    abort_reply = refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
                } else if !live || flow.retired {
                    flow.wipe_capability();
                    owner.flows.passphrase_account.flow = None;
                    abort_reply = refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED);
                } else {
                    flow.context_token = abort_token.take();
                    flow.context_drained = false;
                    flow.context_active = false;
                    if now_ms >= deadline {
                        flow.enter_cancelling(CancelReason::Expired, now_ms);
                        drop(owner);
                        drain_context_step(ticket, now_ms);
                        return finalize_after_worker(
                            ticket,
                            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED,
                            now_ms,
                        );
                    }
                    flow.feedback = VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_NONE;
                    flow.attempt_deadline_ms = Some(deadline);
                    flow.now_ms = now_ms;
                    flow.phase = Phase::Preparing;
                    flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_PREPARE;
                    flow.bump();
                    return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms);
                }
            }
        }
        if let Some(orphan) = abort_token {
            let mut handle = VaultNativeToken { bytes: *orphan };
            let _ = passphrase_context::cancel_inner(&handle);
            handle.zeroize();
        }
        abort_reply
    })
}

/// Worker step for `ACTION_PREPARE`: borrows the protected payload only for
/// derivation, then stages the viewing identity without retaining the seed.
///
/// # Safety
/// `payload` must remain valid, readable, and unchanged for exactly `len`
/// bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_passphrase_account_prepare(
    ticket: u64,
    revision: u32,
    payload: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    // SAFETY: caller lends the payload for the duration of this call.
    guarded(now_ms, || unsafe {
        prepare_inner(ticket, revision, payload, len, now_ms)
    })
}

fn cancel_worker_if_needed(
    flow: &mut PassphraseAccountFlow,
    live: bool,
    now_ms: u64,
) -> Option<u32> {
    if !live || flow.cancel_reason.is_some() {
        if flow.cancel_reason.is_none() {
            flow.enter_cancelling(CancelReason::Lock, now_ms);
        }
        Some(flow.cancel_reason.map_or(
            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE,
            CancelReason::outcome,
        ))
    } else if flow
        .attempt_deadline_ms
        .is_some_and(|deadline| now_ms >= deadline)
    {
        flow.enter_cancelling(CancelReason::Expired, now_ms);
        Some(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_EXPIRED)
    } else {
        None
    }
}

unsafe fn prepare_inner(
    ticket: u64,
    revision: u32,
    payload: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if ticket == 0
        || payload.is_null()
        || len != PAYLOAD_BYTES
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return invalid_result();
    }
    let mut immediate = None;
    let mut context_bytes = Zeroizing::new([0u8; HANDLE_BYTES]);
    {
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner
            .flows
            .passphrase_account
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if flow.phase != Phase::Preparing
            || flow.revision != revision
            || flow.action != VAULT_PASSPHRASE_ACCOUNT_ACTION_PREPARE
        {
            return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE, now_ms);
        }
        if flow.retired {
            return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE, now_ms);
        }
        if let Some(outcome) = cancel_worker_if_needed(flow, live, now_ms) {
            immediate = Some(result_for(flow, outcome, now_ms));
        } else if let Some(token) = flow.context_token.as_ref() {
            context_bytes = Zeroizing::new(**token);
        } else {
            flow.enter_cancelling(CancelReason::Storage, now_ms);
            immediate = Some(result_for(
                flow,
                VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE,
                now_ms,
            ));
        }
    }
    if let Some(result) = immediate {
        let reply = result.reply;
        drain_context_step(ticket, now_ms);
        maybe_advance_after_cleanup(ticket, now_ms);
        return finalize_after_worker(ticket, reply, now_ms);
    }
    let mut handle = VaultNativeToken {
        bytes: *context_bytes,
    };
    // SAFETY: `payload` is non-null and exactly `PAYLOAD_BYTES` long.
    let status = passphrase_context::prepare_inner(&handle, unsafe {
        std::slice::from_raw_parts(payload, len)
    });
    handle.zeroize();
    let should_drain = {
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner
            .flows
            .passphrase_account
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if flow.phase != Phase::Preparing || flow.revision != revision {
            return result_for(flow, flow.current_reply(), now_ms);
        }
        if flow.retired && flow.phase != Phase::Cancelling {
            return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE, now_ms);
        }
        if !live || flow.cancel_reason.is_some() {
            if flow.cancel_reason.is_none() {
                flow.enter_cancelling(CancelReason::Lock, now_ms);
            }
            true
        } else if flow
            .attempt_deadline_ms
            .is_some_and(|deadline| now_ms >= deadline)
        {
            flow.enter_cancelling(CancelReason::Expired, now_ms);
            true
        } else if status == VaultNativeStatus::Ok {
            flow.phase = Phase::Committing;
            flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT;
            flow.bump();
            return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms);
        } else {
            let reason = match status {
                VaultNativeStatus::Unavailable | VaultNativeStatus::ViewingUnavailable => {
                    CancelReason::Unavailable
                }
                _ => CancelReason::Storage,
            };
            flow.enter_cancelling(reason, now_ms);
            true
        }
    };
    if should_drain {
        drain_context_step(ticket, now_ms);
        maybe_advance_after_cleanup(ticket, now_ms);
    }
    finalize_after_worker(ticket, 0, now_ms)
}

/// Publishes the staged hidden viewing identity after native closed its
/// storage handle. A Pending commit retries with back-off inside the attempt
/// window; a failed commit cancels once and only latches a fault if its
/// cleanup remains unproved.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_commit(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let commit = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let live = owner.lifecycle.private_work.live(ticket);
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase != Phase::Committing
                || flow.revision != revision
                || flow.action != VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT
            {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE, now_ms);
            }
            if flow.retired {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE, now_ms);
            }
            if let Some(outcome) = cancel_worker_if_needed(flow, live, now_ms) {
                Err(result_for(flow, outcome, now_ms))
            } else if flow.retry_at_ms > now_ms {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms);
            } else if let Some(token) = flow.context_token.as_ref() {
                // The deadline check and publication share Viewing: a newer
                // native report cannot slip between them.
                let handle = VaultNativeToken { bytes: **token };
                Ok(passphrase_context::commit_locked(&mut owner, &handle))
            } else {
                flow.enter_cancelling(CancelReason::CommitFailed, now_ms);
                Err(result_for(
                    flow,
                    VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE,
                    now_ms,
                ))
            }
        };
        let status = match commit {
            Ok(status) => status,
            Err(result) => {
                drain_context_step(ticket, now_ms);
                maybe_advance_after_cleanup(ticket, now_ms);
                return finalize_after_worker(ticket, result.reply, now_ms);
            }
        };
        #[cfg(test)]
        AFTER_COMMIT_INNER.with(|hook| {
            if let Some(hook) = hook.borrow_mut().take() {
                hook();
            }
        });

        let mut end_retired = false;
        let finish = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let live = owner.lifecycle.private_work.live(ticket);
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.phase == Phase::Committing
                && flow.revision == revision
                && flow
                    .attempt_deadline_ms
                    .is_some_and(|deadline| now_ms >= deadline)
            {
                flow.enter_cancelling(CancelReason::Expired, now_ms);
            }
            if flow.phase == Phase::Cancelling
                || flow.retired
                || !live
                || flow.cancel_reason.is_some()
            {
                if status == VaultNativeStatus::Ok {
                    if flow.phase != Phase::Cancelling {
                        flow.enter_cancelling(CancelReason::Lock, now_ms);
                    }
                    // The context became active after a cancel or retirement.
                    // It must be closed through the session close path.
                    flow.context_active = true;
                    (false, true, 0)
                } else if flow.phase == Phase::Cancelling || flow.cancel_reason.is_some() {
                    (false, true, 0)
                } else {
                    end_retired = true;
                    (false, false, 0)
                }
            } else if flow.phase != Phase::Committing || flow.revision != revision {
                (false, false, flow.current_reply())
            } else if status == VaultNativeStatus::Ok {
                flow.set_terminal(Phase::Opened, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED);
                return result_for(flow, flow.outcome, now_ms);
            } else if status == VaultNativeStatus::Pending {
                let delay = flow.retry_delay_ms.clamp(RETRY_FIRST_MS, RETRY_MAX_MS);
                flow.retry_delay_ms = delay.saturating_mul(2).min(RETRY_MAX_MS);
                flow.retry_at_ms = now_ms.saturating_add(delay);
                flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_COMMIT;
                flow.bump();
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms);
            } else {
                flow.enter_cancelling(CancelReason::CommitFailed, now_ms);
                (true, true, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE)
            }
        };
        let (_, drain, reply) = finish;
        if end_retired {
            if let Ok(mut owner) = healthy_lock() {
                work_ended(&mut owner, ticket);
            }
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE);
        }
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, reply, now_ms)
    })
}

pub(super) fn finalize_after_worker(ticket: u64, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let Ok(owner) = healthy_lock() else {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    };
    let Some(flow) = owner
        .flows
        .passphrase_account
        .flow
        .as_ref()
        .filter(|flow| flow.ticket == ticket)
    else {
        return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
    };
    let reply = if reply != 0 {
        reply
    } else {
        flow.current_reply()
    };
    result_for(flow, reply, now_ms.max(owner.scans.round.reported_ms()))
}

/// Reports an authentication/host failure (cancelled, denied, unavailable, or
/// storage) during preparing or committing; drains by wake before terminal.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_fail(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || fail_inner(ticket, revision, outcome, now_ms))
}

fn fail_inner(ticket: u64, revision: u32, outcome: u32, now_ms: u64) -> VaultLifecycleResult {
    let reason = match outcome {
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED => CancelReason::AuthCancelled,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_DENIED => CancelReason::Denied,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE => CancelReason::Unavailable,
        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE => CancelReason::Storage,
        _ => return invalid_result(),
    };
    if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_result();
    }
    let drain = {
        let Ok(mut owner) = healthy_lock() else {
            return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner
            .flows
            .passphrase_account
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        if flow.phase.terminal() {
            return result_for(flow, flow.outcome, now_ms);
        }
        if flow.revision != revision || !matches!(flow.phase, Phase::Preparing | Phase::Committing)
        {
            return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE, now_ms);
        }
        flow.enter_cancelling(reason, now_ms);
        true
    };
    if drain {
        drain_context_step(ticket, now_ms);
        maybe_advance_after_cleanup(ticket, now_ms);
    }
    finalize_after_worker(ticket, 0, now_ms)
}

/// User cancel. Wipes capability and drains any pending open by wake.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_cancel(
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let drain = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                let outcome = if owner.lifecycle.session_control.cleanup_faulted() {
                    VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE
                } else {
                    VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT
                };
                return refused_result(outcome);
            };
            flow.now_ms = now_ms;
            if flow.phase == Phase::ClosingContext {
                flow.wipe_capability();
                return result_for(flow, flow.current_reply(), now_ms);
            }
            if flow.phase.terminal() {
                return result_for(flow, flow.outcome, now_ms);
            }
            if flow.retired {
                return result_for(flow, flow.current_reply(), now_ms);
            }
            if flow.phase != Phase::Cancelling {
                flow.enter_cancelling(CancelReason::User, now_ms);
            }
            true
        };
        if drain {
            drain_context_step(ticket, now_ms);
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, 0, now_ms)
    })
}

/// User close of a hidden wallet: closes the active passphrase-account input and
/// drains any pending open FIRST, and only after confirmed cleanup starts the
/// hidden-context close via `session::request_close`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_close(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0 || crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        enum ClosePath {
            StartInputFirst(bool),
            CloseContextNow,
            Already(VaultLifecycleResult),
        }
        let path = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            if owner.lifecycle.session_control.cleanup_faulted() {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE);
            }
            match owner.flows.passphrase_account.flow.as_mut() {
                Some(flow) if flow.ticket == ticket && flow.active() && !flow.retired => {
                    flow.now_ms = now_ms;
                    if flow.phase == Phase::ClosingContext {
                        ClosePath::Already(result_for(
                            flow,
                            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE,
                            now_ms,
                        ))
                    } else {
                        flow.close_after_cleanup = true;
                        flow.enter_cancelling(CancelReason::User, now_ms);
                        flow.retry_at_ms = 0;
                        ClosePath::StartInputFirst(!flow.context_drained)
                    }
                }
                Some(flow) if flow.active() => {
                    ClosePath::Already(refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY))
                }
                _ => ClosePath::CloseContextNow,
            }
        };
        match path {
            ClosePath::Already(result) => result,
            ClosePath::StartInputFirst(drain) => {
                if drain {
                    drain_context_step(ticket, now_ms);
                    maybe_advance_after_cleanup(ticket, now_ms);
                }
                finalize_after_worker(ticket, 0, now_ms)
            }
            ClosePath::CloseContextNow => {
                let requested = session::request_close(now_ms);
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let now_ms = owner.observe_clock(now_ms);
                let (close_ticket, had_context) = match requested {
                    Ok(value) => value,
                    Err(_) => return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE),
                };
                owner.lifecycle.session_control.close_granted(close_ticket);
                if let Some(flow) = owner
                    .flows
                    .passphrase_account
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                {
                    flow.now_ms = now_ms;
                    flow.close_ticket = close_ticket;
                    flow.phase = Phase::ClosingContext;
                    flow.action = VAULT_PASSPHRASE_ACCOUNT_ACTION_CLOSE_CONTEXT;
                    flow.close_terminal = None;
                    flow.close_asked = had_context;
                    flow.wipe_context_token();
                    flow.context_active = false;
                    flow.context_drained = true;
                    flow.outcome = if had_context {
                        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE
                    } else {
                        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT
                    };
                    flow.bump();
                    let mut result = result_for(flow, flow.outcome, now_ms);
                    merge_direct_in_lock(&mut owner, now_ms, &mut result);
                    return result;
                }
                let mut result = VaultLifecycleResult {
                    ticket: close_ticket,
                    reply: if had_context {
                        0
                    } else {
                        LIFECYCLE_REPLY_NOT_OPEN
                    },
                    ..VaultLifecycleResult::new(0, 0)
                };
                merge_direct_in_lock(&mut owner, now_ms, &mut result);
                if !had_context {
                    result.wake_ms = result.wake_ms.max(1);
                }
                result
            }
        }
    })
}

/// Acknowledges delivery of the exact active snapshot revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_ack(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(|| {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let outcome = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket && ticket != 0)
            else {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
            };
            if flow.revision == revision {
                flow.unacked = false;
                flow.resend = false;
            }
            flow.now_ms = now_ms;
            result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_NONE, now_ms)
        };
        #[cfg(test)]
        AFTER_ACK_LOCK.with(|hook| {
            if let Some(hook) = hook.borrow_mut().take() {
                hook();
            }
        });
        merge_direct_result(now_ms, outcome)
    })
    .unwrap_or_else(|_| {
        erase_after_panic();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Confirms native finished closing/wiping its input editors (or retiring the
/// owner). `facts` carries `VAULT_FACT_CLEANUP_FAULT` if erasure failed.
#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_account_effects_done(
    ticket: u64,
    revision: u32,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
    }
    guarded(now_ms, || {
        if ticket == 0
            || facts & !KNOWN_FACTS != 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
        if fault {
            let mut work = false;
            let mut immediate = None;
            {
                let Ok(mut owner) = healthy_lock() else {
                    return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
                };
                let now_ms = owner.observe_clock(now_ms);
                let ViewingOwner {
                    lifecycle:
                        crate::viewing_api::SessionLifecycle {
                            session_control, ..
                        },
                    flows:
                        crate::viewing_api::FlowOwners {
                            passphrase_account, ..
                        },
                    ..
                } = &mut *owner;
                let Some(flow) = passphrase_account
                    .flow
                    .as_mut()
                    .filter(|flow| flow.ticket == ticket)
                else {
                    return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
                };
                flow.now_ms = now_ms;
                if flow.revision != revision {
                    return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE, now_ms);
                }
                let was_uncertain = flow.cleanup_uncertain;
                flow.cleanup_uncertain = true;
                flow.wipe_capability();
                session_control.report_cleanup_fault();
                if !was_uncertain {
                    flow.bump();
                }
                match flow.phase {
                    // An open or closing hidden wallet is not cancelled by an
                    // input-cleanup fault. Keep its owner so close still works.
                    Phase::Opened => {
                        flow.unacked = false;
                        flow.resend = false;
                        immediate = Some(result_for(
                            flow,
                            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED,
                            now_ms,
                        ));
                    }
                    Phase::ClosingContext => {
                        immediate = Some(result_for(flow, flow.current_reply(), now_ms));
                    }
                    // Keep the context token until the context is actually
                    // gone; drain and only then write the terminal state.
                    Phase::Input | Phase::Preparing | Phase::Committing => {
                        flow.cleanup_uncertain = true;
                        flow.outcome = VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN;
                        flow.close_after_cleanup = false;
                        flow.enter_cancelling(CancelReason::Destroy, now_ms);
                        flow.input_cleanup_done = true;
                        work = true;
                    }
                    Phase::Cancelling | Phase::RetryCleanup => {
                        flow.outcome = VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN;
                        flow.input_cleanup_done = true;
                        work = true;
                    }
                    Phase::Cancelled | Phase::Closed | Phase::Failed => {
                        let phase = if flow.phase == Phase::Cancelled {
                            Phase::Cancelled
                        } else {
                            Phase::Failed
                        };
                        flow.set_terminal(
                            phase,
                            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
                        );
                        immediate = Some(result_for(
                            flow,
                            VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN,
                            now_ms,
                        ));
                    }
                }
            }
            if work {
                drain_context_step(ticket, now_ms);
                maybe_advance_after_cleanup(ticket, now_ms);
            }
            return immediate.unwrap_or_else(|| finalize_after_worker(ticket, 0, now_ms));
        }
        let advance = {
            let Ok(mut owner) = healthy_lock() else {
                return VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner
                .flows
                .passphrase_account
                .flow
                .as_mut()
                .filter(|flow| flow.ticket == ticket)
            else {
                return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT);
            };
            flow.now_ms = now_ms;
            if flow.revision != revision {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE, now_ms);
            }
            if matches!(flow.phase, Phase::Cancelling | Phase::RetryCleanup) {
                flow.input_cleanup_done = true;
                flow.unacked = false;
                flow.resend = false;
                true
            } else if flow.phase.terminal() {
                flow.unacked = false;
                flow.resend = false;
                false
            } else {
                return result_for(flow, VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE, now_ms);
            }
        };
        if advance {
            maybe_advance_after_cleanup(ticket, now_ms);
        }
        finalize_after_worker(ticket, 0, now_ms)
    })
}

/// Resolves the one-use context inside Rust without exporting its token or payload.
///
/// # Safety
/// `root` must remain readable and unchanged for `len` bytes during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_passphrase_account_prepare_from_root(
    ticket: u64,
    revision: u32,
    root: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    guarded(now_ms, || {
        if ticket == 0
            || root.is_null()
            || len != 64
            || crate::round_api::validate_now_ms(now_ms).is_err()
        {
            return invalid_result();
        }
        let snapshot = vault_passphrase_account_snapshot(ticket);
        if snapshot.ticket != ticket
            || snapshot.revision != revision
            || snapshot.action != VAULT_PASSPHRASE_ACCOUNT_ACTION_PREPARE
        {
            return refused_result(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE);
        }
        // SAFETY: caller lends the checked 64-byte root until this function returns.
        let root = unsafe { std::slice::from_raw_parts(root, len) };
        match selected_payload_for_native(ticket, root) {
            // SAFETY: the zeroizing payload owner lives through the synchronous call.
            Ok(payload) => unsafe {
                prepare_inner(ticket, revision, payload.as_ptr(), payload.len(), now_ms)
            },
            Err(status) => {
                let outcome = match status {
                    VaultNativeStatus::InvalidHandle | VaultNativeStatus::ViewingStale => {
                        VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
                    }
                    VaultNativeStatus::Pending => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_UNAVAILABLE,
                    _ => VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE,
                };
                fail_inner(ticket, revision, outcome, now_ms)
            }
        }
    })
}
