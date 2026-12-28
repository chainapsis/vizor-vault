use super::*;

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

pub(in crate::viewing_api) fn invalid_input_result() -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.status = VaultNativeStatus::InvalidInput;
    result.reply = VAULT_SETUP_OUTCOME_INVALID_REQUEST;
    result
}

pub(super) fn refused_result(reply: u32) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.reply = reply;
    result
}

pub(super) fn result_for(flow: &SetupFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    if flow.pending_effect() {
        result.dirty_owners = crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP;
    }
    result.ticket = flow.ticket;
    result.reply = reply;
    result.wake_ms = flow.wake(now_ms).unwrap_or(0);
    result
}

pub(super) fn with_reply(mut result: VaultLifecycleResult, reply: u32) -> VaultLifecycleResult {
    result.reply = reply;
    result
}

pub(super) fn valid_work_result(status: u32) -> bool {
    matches!(
        status,
        VAULT_SETUP_WORK_RESULT_OK
            | VAULT_SETUP_WORK_RESULT_FAILED
            | VAULT_SETUP_WORK_RESULT_STORAGE
            | VAULT_SETUP_WORK_RESULT_UNCERTAIN
            | VAULT_SETUP_WORK_RESULT_LOST
            | VAULT_SETUP_WORK_RESULT_MISMATCH
            | VAULT_SETUP_WORK_RESULT_SKIPPED
            | VAULT_SETUP_WORK_RESULT_PENDING
    )
}

// ---------------------------------------------------------------------------
// S6a seam: the only place this module names a credential child.
// ---------------------------------------------------------------------------

#[cfg(test)]
pub(super) static SETUP_TEST_PANIC: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

#[cfg(test)]
pub(crate) fn arm_setup_panic_for_test() {
    SETUP_TEST_PANIC.store(true, std::sync::atomic::Ordering::SeqCst);
}

pub(super) fn test_panic_point() {
    #[cfg(test)]
    if SETUP_TEST_PANIC.swap(false, std::sync::atomic::Ordering::SeqCst) {
        panic!("setup panic probe");
    }
}

pub(super) fn panic_lock() {
    crate::wallet_api::invalidate_pending();
    crate::vault_api::reset_draft();
    let _ = crate::viewing_api::wallet_selection::lock();
}

pub(super) fn internal_storage_result() -> VaultLifecycleResult {
    let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
    result.status = VaultNativeStatus::Internal;
    result
}

pub(super) fn guarded_setup_lifecycle(
    now_ms: u64,
    call: impl FnOnce() -> VaultLifecycleResult,
) -> VaultLifecycleResult {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        let mut result = call();
        crate::viewing_api::lifecycle::merge_setup_result(now_ms, &mut result);
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            panic_lock();
            internal_storage_result()
        }
    }
}

// ---------------------------------------------------------------------------
// Lifecycle events.
// ---------------------------------------------------------------------------

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_effects_done(
    ticket: u64,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || setup_effects_done_inner(ticket, facts, now_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_begin(
    ticket: u64,
    mode: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || setup_begin_inner(ticket, mode, now_ms, facts))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_snapshot(ticket: u64) -> VaultSetupSnapshot {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        setup_snapshot_inner(ticket)
    })) {
        Ok(snapshot) => snapshot,
        Err(_) => {
            panic_lock();
            VaultSetupSnapshot {
                phase: VAULT_SETUP_PHASE_FAILED,
                outcome: VAULT_SETUP_OUTCOME_STORAGE,
                refusal: VAULT_SETUP_REFUSAL_STORAGE,
                ..VaultSetupSnapshot::default()
            }
        }
    }
}

pub(super) fn setup_snapshot_inner(ticket: u64) -> VaultSetupSnapshot {
    poll_child(0);
    let Ok(owner) = healthy_lock() else {
        return VaultSetupSnapshot {
            phase: VAULT_SETUP_PHASE_FAILED,
            outcome: VAULT_SETUP_OUTCOME_STORAGE,
            refusal: VAULT_SETUP_REFUSAL_STORAGE,
            ..VaultSetupSnapshot::default()
        };
    };
    let Some(flow) = owner
        .flows
        .setup
        .flow
        .as_ref()
        .filter(|flow| flow.ticket == ticket)
    else {
        return VaultSetupSnapshot::default();
    };
    let borrow_open = owner.flows.words.view_for(ticket).is_some();
    let now_ms = flow.now_ms;
    let mut snapshot = flow.snapshot(borrow_open);
    if owner.flows.setup.addition.running() {
        snapshot.retry_delay_ms = owner.flows.setup.addition.pending_wait_ms(now_ms);
    }
    snapshot
}

/// Acknowledges the exact ticket and action revision. An old or foreign
/// acknowledgement is ignored; a matching one clears the current action
/// without bumping the revision.
#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_ack(ticket: u64, revision: u32) -> VaultLifecycleResult {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        let (mut result, now) = setup_ack_inner(ticket, revision);
        if let Some(now_ms) = now {
            crate::viewing_api::lifecycle::merge_setup_result(now_ms, &mut result);
        }
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            panic_lock();
            internal_storage_result()
        }
    }
}

pub(super) fn setup_ack_inner(ticket: u64, revision: u32) -> (VaultLifecycleResult, Option<u64>) {
    poll_child(0);
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return (result, None);
    };
    let Some(flow) = owner.flows.setup.flow.as_mut() else {
        return (refused_result(VAULT_SETUP_OUTCOME_NONE), None);
    };
    let flow_now = flow.now_ms;
    if flow.ticket != ticket {
        return (refused_result(VAULT_SETUP_OUTCOME_NONE), Some(flow_now));
    }
    if revision != 0 && flow.revision == revision {
        flow.action = 0;
        flow.unacked = false;
        flow.resend = false;
    }
    let reply = if flow.active() {
        VAULT_SETUP_OUTCOME_NONE
    } else {
        flow.outcome
    };
    let now = flow.now_ms;
    (result_for(flow, reply, now), Some(now))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_action(
    ticket: u64,
    action: u32,
    revision: u32,
    value: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_action_inner(ticket, action, revision, value, now_ms, facts)
    })
}

/// Mints the one-use recovery input capability token for the exact live
/// restore input surface. No token ever appears in a snapshot or result.
/// # Safety
/// `out` must be writable for 32 bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_token(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        // SAFETY: the caller keeps the output writable for this call.
        unsafe { setup_token_inner(ticket, out) }
    })) {
        Ok(status) => status,
        Err(_) => {
            panic_lock();
            VaultNativeStatus::Internal
        }
    }
}

pub(super) unsafe fn setup_token_inner(ticket: u64, out: *mut u8) -> VaultNativeStatus {
    if out.is_null() {
        return VaultNativeStatus::InvalidInput;
    }
    if crate::ensure_custody_healthy().is_err() {
        return VaultNativeStatus::Internal;
    }
    let Ok(mut owner) = healthy_lock() else {
        return VaultNativeStatus::Internal;
    };
    let Some(flow) = owner
        .flows
        .setup
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    else {
        return VaultNativeStatus::InvalidHandle;
    };
    if flow.phase != Phase::RestoreInput || flow.suspended_revision.is_some() || flow.covered {
        return VaultNativeStatus::InvalidHandle;
    }
    let mut token = match flow.input.begin() {
        Ok(token) => token,
        Err(VaultNativeStatus::Pending) => return VaultNativeStatus::Pending,
        Err(status) => return status,
    };
    // SAFETY: the caller promised 32 writable bytes.
    let target = unsafe { std::slice::from_raw_parts_mut(out, RECOVERY_INPUT_TOKEN_BYTES) };
    target.copy_from_slice(&token);
    token.zeroize();
    VaultNativeStatus::Ok
}

/// Submits the one-use recovery input token with the forty-eight index bytes
/// borrowed for this call only.
/// # Safety
/// `token` and `indices` must be null or readable for their stated lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_submit(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    indices: *const u8,
    indices_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_submit_inner(ticket, token, token_len, indices, indices_len, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_erased(
    ticket: u64,
    revision: u32,
    cause: u32,
    clean: u8,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_erased_inner(ticket, revision, cause, clean, now_ms)
    })
}

/// Returns the bounded bytes for the current setup work action. The word and
/// quiz borrows are consumed here exactly once; a second call is refused.
/// Free the returned buffer with `vault_mobile_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_work(ticket: u64) -> VaultSetupWork {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        setup_work_inner(ticket, false)
    })) {
        Ok(work) => work,
        Err(_) => {
            panic_lock();
            VaultSetupWork {
                status: VaultNativeStatus::Internal,
                work: VAULT_SETUP_WORK_NONE,
                revision: 0,
                reserved: 0,
                bytes: VaultMobileBuffer::empty(),
            }
        }
    }
}

/// Claims the current setup work action while retaining save grants and staged
/// handles inside Rust for `vault_setup_save`. Word, quiz and biometric work
/// still return their bounded bytes. Free the returned buffer with
/// `vault_mobile_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_setup_work_native(ticket: u64) -> VaultSetupWork {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        setup_work_inner(ticket, true)
    })) {
        Ok(work) => work,
        Err(_) => {
            panic_lock();
            VaultSetupWork {
                status: VaultNativeStatus::Internal,
                work: VAULT_SETUP_WORK_NONE,
                revision: 0,
                reserved: 0,
                bytes: VaultMobileBuffer::empty(),
            }
        }
    }
}

/// Executes a Rust-claimed setup save or release step using the claim retained
/// by `vault_setup_work_native`. Returns `[status_be_u32][bytes]` in an owned
/// buffer freed with `vault_mobile_free`, or an empty buffer when the claim is
/// absent, stale, invalid, or custody is unhealthy.
/// # Safety
/// `root` must be null or readable for `root_len` bytes, and `os` must be null
/// or readable for `os_len` bytes, during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_save(
    ticket: u64,
    revision: u32,
    work: u32,
    root: *const u8,
    root_len: usize,
    os: *const u8,
    os_len: usize,
) -> VaultMobileBuffer {
    match catch_unwind(AssertUnwindSafe(|| {
        test_panic_point();
        let Ok(root) = copy_bounded(root, root_len, 64) else {
            discard_save_claim(ticket, revision, work);
            return VaultMobileBuffer::empty();
        };
        let Ok(os) = copy_bounded(os, os_len, 24) else {
            discard_save_claim(ticket, revision, work);
            return VaultMobileBuffer::empty();
        };
        let Some(mut reply) = execute_save(ticket, revision, work, &root, &os) else {
            return VaultMobileBuffer::empty();
        };
        into_buffer(std::mem::take(&mut *reply))
    })) {
        Ok(buffer) => buffer,
        Err(_) => {
            discard_save_claim(ticket, revision, work);
            panic_lock();
            VaultMobileBuffer::empty()
        }
    }
}

/// Reports the result of the current worker step for the exact action
/// revision. A stale revision or wrong work kind changes nothing.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setup_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded_setup_lifecycle(now_ms, || {
        setup_work_done_inner(ticket, work, status, revision, bytes, len, now_ms)
    })
}

#[cfg(any(target_os = "android", test))]
pub(crate) fn android_work(ticket: u64) -> VaultSetupWork {
    setup_work_inner(ticket, true)
}
