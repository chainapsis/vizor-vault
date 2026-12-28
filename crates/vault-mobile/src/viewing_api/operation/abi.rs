use super::*;

/// Writes one fresh one-use challenge token for the current prompt. The token
/// exists only in Rust's zeroizing storage and the caller's out buffer; it is
/// never stored in the snapshot, effects, logs or debug output.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_token(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    let status = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if out.is_null() {
            return VaultNativeStatus::InvalidInput;
        }
        if crate::ensure_custody_healthy().is_err() {
            return VaultNativeStatus::Internal;
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultNativeStatus::Internal;
        };
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return VaultNativeStatus::InvalidHandle;
        };
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return VaultNativeStatus::InvalidHandle;
        }
        if flow.phase != Phase::Prompt
            || flow.release.reason().is_some()
            || flow.expired(flow.now_ms)
        {
            return VaultNativeStatus::InvalidHandle;
        }
        let mut token = [0u8; 32];
        if getrandom::fill(&mut token).is_err() || token.iter().all(|b| *b == 0) {
            token.zeroize();
            return VaultNativeStatus::Unavailable;
        }
        let mut stored = Zeroizing::new(token.to_vec());
        if let Some(previous) = flow.challenge_token.as_mut() {
            previous.zeroize();
        }
        flow.challenge_token = Some(stored.clone());
        let out = unsafe { std::slice::from_raw_parts_mut(out, 32) };
        out.copy_from_slice(&token);
        token.zeroize();
        stored.zeroize();
        VaultNativeStatus::Ok
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultNativeStatus::Internal
    });
    release_pending_grants();
    status
}

/// Returns the bounded bytes the current work action needs from native. The
/// reservation counter/readback is private storage material, not a secret;
/// it is returned only to the exact live flow. Free the buffer with
/// `vault_mobile_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_work(ticket: u64) -> VaultCredentialWork {
    let empty = || VaultCredentialWork {
        status: VaultNativeStatus::InvalidHandle,
        work: VAULT_CREDENTIAL_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            let mut value = empty();
            value.status = VaultNativeStatus::Internal;
            return value;
        };
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current(ticket) else {
            return empty();
        };
        if !flow.active() || (!live && flow.phase != Phase::RemoveEnrollment) {
            return empty();
        }
        let (work, bytes) = match flow.phase {
            Phase::Root => (VAULT_CREDENTIAL_WORK_ROOT_READ, Vec::new()),
            Phase::Policy => (
                VAULT_CREDENTIAL_WORK_POLICY_READ,
                flow.identity.map_or_else(Vec::new, |value| value.to_vec()),
            ),
            Phase::RetireBiometric => (VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE, Vec::new()),
            Phase::RemoveEnrollment => (
                VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
                flow.identity.map_or_else(Vec::new, |value| value.to_vec()),
            ),
            _ => (VAULT_CREDENTIAL_WORK_NONE, Vec::new()),
        };
        VaultCredentialWork {
            status: VaultNativeStatus::Ok,
            work,
            revision: flow.revision,
            reserved: 0,
            bytes: into_buffer(bytes),
        }
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        let mut value = empty();
        value.status = VaultNativeStatus::Internal;
        value
    })
}

/// Takes the completed operation's one-use grant/continuation exactly once.
/// The grant is never stored in a snapshot and is zeroized here on every exit.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_take_grant(
    ticket: u64,
    out: *mut u8,
    now_ms: u64,
) -> VaultNativeStatus {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if out.is_null() || crate::round_api::validate_now_ms(now_ms).is_err() {
            return VaultNativeStatus::InvalidInput;
        }
        if crate::ensure_custody_healthy().is_err() {
            return VaultNativeStatus::Internal;
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultNativeStatus::Internal;
        };
        let now_ms = owner.observe_clock(now_ms);
        let (ticket, status, dropped) = {
            let live = owner.lifecycle.private_work.live(ticket);
            let Some(flow) = owner.flows.operation.current_mut(ticket) else {
                return VaultNativeStatus::InvalidHandle;
            };
            let flow_ticket = flow.ticket;
            if flow.active() {
                return VaultNativeStatus::Pending;
            }
            let refused = flow.verification_only
                || flow.release.reason().is_some()
                || flow.expired(now_ms)
                || !live
                || !matches!(
                    flow.outcome,
                    VAULT_CREDENTIAL_OUTCOME_COMPLETED
                        | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
                        | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                        | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
                );
            if refused {
                flow.drop_grant();
                (
                    flow_ticket,
                    VaultNativeStatus::InvalidHandle,
                    flow.release.take_grants(),
                )
            } else if let Some(grant) = flow.grant.take() {
                if grant.len() != 32 || grant.iter().all(|byte| *byte == 0) {
                    (
                        flow_ticket,
                        VaultNativeStatus::InvalidHandle,
                        flow.release.take_grants(),
                    )
                } else {
                    // SAFETY: the caller promised 32 writable bytes; the grant copy is moved
                    // directly into the caller's buffer and zeroized when dropped.
                    let out = unsafe { std::slice::from_raw_parts_mut(out, 32) };
                    out.copy_from_slice(grant.as_slice());
                    (
                        flow_ticket,
                        VaultNativeStatus::Ok,
                        flow.release.take_grants(),
                    )
                }
            } else {
                (
                    flow_ticket,
                    VaultNativeStatus::InvalidHandle,
                    flow.release.take_grants(),
                )
            }
        };
        drop(owner);
        release_credential_grants_off_main(ticket, dropped);
        status
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultNativeStatus::Internal
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_snapshot(ticket: u64) -> VaultCredentialSnapshot {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultCredentialSnapshot::default();
        };
        owner.flows.operation.snapshot(ticket)
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultCredentialSnapshot::default()
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_prompt(ticket: u64) -> VaultCredentialPrompt {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            return VaultCredentialPrompt::default();
        };
        owner.flows.operation.prompt(ticket)
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        VaultCredentialPrompt::default()
    })
}

/// Bounded authorized read for a completed selected-wallet re-authorization
/// (kinds 4..=7). Consumes the flow's terminal one-use grant via wallet command
/// 5, releases it with command 10 after dropping the Viewing lock, and returns
/// the bounded 80-byte protected record in `bytes`. Free it with
/// `vault_mobile_free`. A Lock, cancel, background, expiry, ended ticket or
/// panic before or during the read refuses the result and releases the grant
/// once; the flow's terminal action revision is carried in `revision`.
/// # Safety
/// `root` and `intent` must be readable for their stated lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_authorized_read(
    ticket: u64,
    root: *const u8,
    root_len: usize,
    intent: *const u8,
    intent_len: usize,
    now_ms: u64,
) -> VaultCredentialWork {
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
        post_grant::authorized_read(ticket, root, root_len, intent, intent_len, now_ms)
    }))
    .unwrap_or_else(|_| {
        lock_after_credential_panic();
        abort_credential_after_panic();
        VaultCredentialWork {
            status: VaultNativeStatus::Internal,
            work: VAULT_CREDENTIAL_WORK_NONE,
            revision: 0,
            reserved: 0,
            bytes: VaultMobileBuffer::empty(),
        }
    });
    release_pending_grants();
    result
}

pub(super) fn lock_after_credential_panic() {
    crate::wallet_api::invalidate_pending();
    let _ = crate::wallet_selection::lock();
}

/// Ends the flow after a contained panic.  A panic inside a started release
/// ends the active flow or the already ended flow with cleanup uncertainty and
/// clears the pending mark; a held token from an earlier phase is zeroized and
/// released off the Viewing lock.
pub(super) fn abort_credential_after_panic() {
    let (ticket, token, grants) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.flows.operation.flow.as_mut() else {
            return;
        };
        let running = flow.release.running();
        let held_token = flow.release.token().is_some();
        let active = flow.active();
        if active || running || held_token {
            let reason = flow.release.remember_reason(VAULT_CREDENTIAL_REASON_USER);
            let truth = flow.release.fail();
            if active {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
            } else {
                set_ended_outcome(flow, base_cancel_outcome(reason), truth);
            }
        }
        flow.drop_grant();
        let token = flow.release.take_token();
        let grants = flow.release.take_grants();
        (flow.ticket, token, grants)
    };
    if let Some(token) = token {
        let _ = cancel_wallet(Some(token));
    }
    release_credential_grants_off_main(ticket, grants);
}

/// Runs one credential C ABI call under the shared panic wrapper. A panic is
/// contained, the wallet is invalidated and locked, and the caller receives an
/// explicit failure instead of aborting the process.
pub(super) fn guarded_lifecycle(
    now_ms: u64,
    call: impl FnOnce() -> VaultLifecycleResult,
) -> VaultLifecycleResult {
    let result = match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let mut result = call();
        crate::viewing_api::lifecycle::merge_credential_result(now_ms, &mut result);
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            lock_after_credential_panic();
            abort_credential_after_panic();
            let mut result = refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            result
        }
    };
    release_pending_grants();
    result
}

/// Starts a credential flow on the exact registered work ticket.
/// # Safety
/// `intent`, `session`, and `clock` must be null or readable for their stated
/// bounded lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_begin(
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
    guarded_lifecycle(now_ms, || unsafe {
        credential_begin_impl(
            ticket,
            kind,
            purpose,
            parent,
            method,
            intent,
            intent_len,
            session,
            session_len,
            now_ms,
            facts,
            expected_signing_policy,
            clock,
            clock_len,
        )
    })
}

/// Submits the one-use prompt token without any credential bytes.
/// # Safety
/// `token` must be null or readable for `token_len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_submit_impl(ticket, token, token_len, now_ms)
    })
}

/// Borrows the credential and optional setup candidate exactly once.
/// # Safety
/// `credential` and `candidate` must be null or readable for their stated
/// bounded lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_probe(
    ticket: u64,
    credential: *const u8,
    credential_len: usize,
    candidate: *const u8,
    candidate_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_probe_impl(
            ticket,
            credential,
            credential_len,
            candidate,
            candidate_len,
            now_ms,
        )
    })
}

/// Reports the result of the current native work action.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_credential_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || unsafe {
        credential_work_done_impl(ticket, work, status, revision, bytes, len, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_prompt_done(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || {
        credential_prompt_done_impl(ticket, reason, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_biometric_done(
    ticket: u64,
    revision: u32,
    outcome: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || {
        credential_biometric_done_impl(ticket, revision, outcome, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_step(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || credential_step_impl(ticket, now_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || credential_cancel_impl(ticket, reason, now_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_credential_ack_action(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_lifecycle(now_ms, || {
        credential_ack_action_impl(ticket, revision, now_ms)
    })
}
