use super::super::lifecycle::*;
use super::test_commands::*;
use super::*;
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
#[path = "residue_tests.rs"]
mod residue;

#[derive(Default)]
struct Pause {
    armed: bool,
    reached: bool,
    released: bool,
}
static FINAL_FENCE: OnceLock<(Mutex<Pause>, std::sync::Condvar)> = OnceLock::new();
static RETIREMENT_FINAL_FENCE: OnceLock<(Mutex<Pause>, std::sync::Condvar)> = OnceLock::new();
static RETIRED_GATE_DROPPED: OnceLock<(Mutex<Pause>, std::sync::Condvar)> = OnceLock::new();
static BEFORE_EXECUTOR_RELEASE: OnceLock<(Mutex<Pause>, std::sync::Condvar)> = OnceLock::new();

pub(super) fn pause_final_fence() {
    pause_fence(&FINAL_FENCE);
}

pub(super) fn pause_retirement_final_fence() {
    pause_fence(&RETIREMENT_FINAL_FENCE);
}

pub(super) fn pause_after_retired_gate_drop() {
    pause_fence(&RETIRED_GATE_DROPPED);
}

pub(super) fn pause_before_executor_release() {
    pause_fence(&BEFORE_EXECUTOR_RELEASE);
}

fn pause_fence(fence: &OnceLock<(Mutex<Pause>, std::sync::Condvar)>) {
    let (state, wake) = fence.get_or_init(Default::default);
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.armed = false;
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = Pause::default();
}

pub(in crate::viewing_api) fn payload() -> Zeroizing<Vec<u8>> {
    let mut words = Zeroizing::new([0_u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
    Zeroizing::new(
        draft
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
            .to_vec(),
    )
}

pub(in crate::viewing_api) fn open_hidden(payload: &[u8]) {
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let phrase = b"public transition fixture";
    // SAFETY: Public fixture slices remain readable until both ABI calls return.
    unsafe {
        assert_eq!(
            vault_passphrase_context_submit(
                begun.context.clone(),
                phrase.as_ptr(),
                phrase.len(),
                phrase.as_ptr(),
                phrase.len()
            ),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len()
            ),
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
}

fn call(event: u32, now: u64, ticket: u64) -> VaultSessionTransitionResult {
    crate::viewing_api::session::test_commands::session_command(event, now, ticket)
}

fn close_reply(ticket: u64) -> u32 {
    let owner = healthy_lock().unwrap();
    owner
        .lifecycle
        .session_control
        .reply(ticket, owner.selection.generation)
}

#[test]
fn native_test_reset_keeps_a_late_completed_close_callback_stale() {
    let _global = crate::global_c_abi_test_guard();
    let closed = call(SESSION_CLOSE_REQUEST, 0, 0);
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_ne!(closed.ticket, 0);
    assert_eq!(
        call(SESSION_CLOSE_STEP, 1, closed.ticket).status,
        VaultNativeStatus::Ok
    );
    assert!(
        healthy_lock()
            .unwrap()
            .lifecycle
            .session_control
            .reset_drained_native_test()
    );
    // Swift can deliver the old main-queue continuation after XCTest reset.
    // It must receive stale cancellation, never an unknown-handle cleanup fault.
    assert_eq!(
        call(SESSION_CLOSE_STEP, 2, closed.ticket).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(call(SESSION_STATE, 2, 0).flags & SESSION_CLEANUP_FAULT, 0);
}

fn lock_claim(now: u64) -> u64 {
    let claimed = call(SESSION_LOCK_CLAIM, now, 0);
    assert_eq!(claimed.status, VaultNativeStatus::Ok);
    assert_ne!(claimed.ticket, 0);
    claimed.ticket
}

fn drain_lock(id: u64, now: u64) {
    for _ in 0..4 {
        let status = call(SESSION_LOCK_STEP, now, id).status;
        if status == VaultNativeStatus::Ok {
            return;
        }
        assert_eq!(status, VaultNativeStatus::Pending);
    }
    panic!("fixture Lock did not drain");
}

#[test]
fn lock_review_install_begin_cannot_repopulate_the_final_fence_window() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let id = lock_claim(0);
    let (state, wake) = FINAL_FENCE.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let worker = std::thread::spawn(move || call(SESSION_LOCK_STEP, 1, id).status);
    let observed = state.lock().unwrap();
    let (observed, timed) = wake
        .wait_timeout_while(observed, Duration::from_secs(3), |state| !state.reached)
        .unwrap();
    assert!(!timed.timed_out());
    drop(observed);
    // Preserve the reviewer's real C ABI interleaving while no owner guard is held.
    let begun = vault_viewing_install_begin();
    state.lock().unwrap().released = true;
    wake.notify_all();
    let completed = worker.join().unwrap();
    if begun.status == VaultNativeStatus::Ok {
        assert_eq!(
            vault_viewing_install_cancel(begun.install.clone()),
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(begun.status, VaultNativeStatus::Pending);
    assert_eq!(begun.install.bytes, [0; 32]);
    assert_eq!(completed, VaultNativeStatus::Ok);
    assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_PENDING, 0);
    crate::install_viewing_for_test(&payload);
}

#[test]
fn lock_review_final_fence_error_releases_the_exact_executor_for_retry() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    assert_eq!(vault_viewing_install_begin().status, VaultNativeStatus::Ok);
    let pending = owner().lock().unwrap().selection.pending.take().unwrap();
    let id = lock_claim(0);
    let (state, wake) = FINAL_FENCE.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let worker = std::thread::spawn(move || call(SESSION_LOCK_STEP, 1, id).status);
    let observed = state.lock().unwrap();
    let (observed, timed) = wake
        .wait_timeout_while(observed, Duration::from_secs(3), |state| !state.reached)
        .unwrap();
    assert!(!timed.timed_out());
    drop(observed);
    // Fault-inject the same stale fence even after public install admission is fenced.
    owner().lock().unwrap().selection.pending = Some(pending);
    state.lock().unwrap().released = true;
    wake.notify_all();
    let completed = worker.join().unwrap();
    let pending = owner().lock().unwrap().selection.pending.take();
    drop(pending);
    assert_eq!(completed, VaultNativeStatus::ViewingStale);
    let current = call(SESSION_STATE, 2, 0);
    assert_eq!(current.flags & SESSION_LOCK_IN_FLIGHT, 0);
    assert_ne!(current.flags & SESSION_LOCK_PENDING, 0);
    let retry = lock_claim(3);
    drain_lock(retry, 4);
    assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_PENDING, 0);
}

#[test]
fn lock_review_deadline_expires_while_an_old_step_is_at_its_final_fence() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let id = lock_claim(0);
    let (state, wake) = FINAL_FENCE.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let worker = std::thread::spawn(move || call(SESSION_LOCK_STEP, 1, id).status);
    let observed = state.lock().unwrap();
    let (observed, timed) = wake
        .wait_timeout_while(observed, Duration::from_secs(3), |state| !state.reached)
        .unwrap();
    assert!(!timed.timed_out());
    drop(observed);
    let expired = call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS * 10, id);
    state.lock().unwrap().released = true;
    wake.notify_all();
    let completed = worker.join().unwrap();
    assert_eq!(expired.status, VaultNativeStatus::Expired);
    assert_eq!(expired.flags & SESSION_LOCK_IN_FLIGHT, 0);
    assert_eq!(completed, VaultNativeStatus::ViewingStale);
    let retry = lock_claim(DRAIN_BUDGET_MS * 10 + 1);
    drain_lock(retry, DRAIN_BUDGET_MS * 10 + 2);
}

/// The OS reports on the main thread, so a slow worker step must not hold it.
#[test]
fn lifecycle_events_return_while_the_worker_step_is_held() {
    let _global = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let safe = crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, safe, 0);
    let (state, wake) = FINAL_FENCE.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let pending = || {
        healthy_lock()
            .unwrap()
            .lifecycle
            .session_control
            .lock_pending()
    };
    let worker = std::thread::spawn(move || {
        while pending() {
            vault_lifecycle_event(LIFECYCLE_DRAIN, 1, 0, 0);
        }
    });
    let observed = state.lock().unwrap();
    let (observed, timed) = wake
        .wait_timeout_while(observed, Duration::from_secs(3), |state| !state.reached)
        .unwrap();
    assert!(!timed.timed_out());
    drop(observed);
    let (sent, returned) = std::sync::mpsc::channel();
    let main = std::thread::spawn(move || {
        for event in [
            LIFECYCLE_LOCK_NOW,
            LIFECYCLE_INACTIVE,
            LIFECYCLE_BACKGROUND,
            LIFECYCLE_ACTIVE,
            LIFECYCLE_ADMISSION,
            LIFECYCLE_WAKE,
        ] {
            vault_lifecycle_event(event, 2, safe, 0);
            sent.send(event).unwrap();
        }
    });
    let during: Vec<_> = (0..6)
        .map_while(|_| returned.recv_timeout(Duration::from_secs(3)).ok())
        .collect();
    state.lock().unwrap().released = true;
    wake.notify_all();
    main.join().unwrap();
    worker.join().unwrap();
    assert_eq!(during.len(), 6, "events that returned in time: {during:?}");
    assert!(!pending());
}

#[test]
fn lock_review_install_commit_cannot_publish_after_a_lock_fence() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    let install = vault_viewing_install_begin();
    assert_eq!(install.status, VaultNativeStatus::Ok);
    // SAFETY: The public synthetic payload remains readable for this exact ABI call.
    unsafe {
        assert_eq!(
            vault_custody_viewing_install_prepare(
                install.install.clone(),
                payload.as_ptr(),
                payload.len()
            ),
            VaultNativeStatus::Ok
        );
    }
    let generation = owner().lock().unwrap().selection.generation;
    let fence = crate::viewing_api::lifecycle::tests::auto_lock_event(
        lifecycle::LIFECYCLE_LOCK_NOW,
        0,
        1,
        0,
    );
    assert_eq!(fence.lock, 1);
    assert_eq!(
        vault_viewing_install_commit(install.install),
        VaultNativeStatus::Pending
    );
    assert_eq!(owner().lock().unwrap().selection.generation, generation);
    let retry = lock_claim(1);
    drain_lock(retry, 2);
    crate::install_viewing_for_test(&payload);
}

#[test]
fn lock_review_cleanup_fault_refuses_install_commit_and_fresh_begin() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    let install = vault_viewing_install_begin();
    assert_eq!(install.status, VaultNativeStatus::Ok);
    // SAFETY: The public synthetic payload remains readable for this exact ABI call.
    unsafe {
        assert_eq!(
            vault_custody_viewing_install_prepare(
                install.install.clone(),
                payload.as_ptr(),
                payload.len()
            ),
            VaultNativeStatus::Ok
        );
    }
    call(SESSION_CLEANUP_FAILED, 0, 0);
    let committed = vault_viewing_install_commit(install.install.clone());
    if committed != VaultNativeStatus::Ok {
        assert_eq!(
            vault_viewing_install_cancel(install.install),
            VaultNativeStatus::Ok
        );
    }
    let begun = vault_viewing_install_begin();
    assert_eq!(committed, VaultNativeStatus::Pending);
    assert_eq!(begun.status, VaultNativeStatus::Pending);
    assert_eq!(begun.install.bytes, [0; 32]);
}

#[test]
fn fence_refuses_new_admission_and_waits_for_an_admitted_native_body() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let admitted = call(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(admitted.status, VaultNativeStatus::Ok);
    let id = lock_claim(1);
    assert!(matches!(
        wallet_selection::begin_switch(),
        Err(VaultNativeStatus::Pending)
    ));
    assert_eq!(
        call(SESSION_ADMISSION_BEGIN, 2, 0).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        call(SESSION_LOCK_STEP, 2, id).status,
        VaultNativeStatus::Pending
    );
    assert!(owner().lock().unwrap().selection.base_ready.is_some());
    assert_eq!(
        call(SESSION_ADMISSION_END, 3, admitted.ticket).status,
        VaultNativeStatus::Ok
    );
    drain_lock(id, 4);
    assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_PENDING, 0);
    assert!(owner().lock().unwrap().selection.base_ready.is_none());
}

#[test]
fn an_abandoned_executor_cannot_invalidate_or_finish_its_successor() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let stale = lock_claim(0);
    let epoch = owner().lock().unwrap().selection.wallet_epoch;
    assert_eq!(
        call(SESSION_LOCK_ABANDON, 1, stale).status,
        VaultNativeStatus::Ok
    );
    let current = lock_claim(2);
    assert_ne!(stale, current);
    assert_eq!(
        call(SESSION_LOCK_STEP, 3, stale).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(owner().lock().unwrap().selection.wallet_epoch, epoch);
    assert!(owner().lock().unwrap().selection.base_ready.is_some());
    drain_lock(current, 4);
    assert_eq!(owner().lock().unwrap().selection.wallet_epoch, epoch + 1);
    assert_eq!(
        call(SESSION_LOCK_STEP, 5, current).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(owner().lock().unwrap().selection.wallet_epoch, epoch + 1);
}

#[test]
fn late_final_fence_cannot_publish_lock_after_a_new_viewing_context() {
    check_late_lock_preserves_successor(false);
}

#[test]
fn late_trusted_lock_joiner_preserves_the_successor_recovery_draft() {
    check_late_lock_preserves_successor(true);
}

fn check_late_lock_preserves_successor(trusted: bool) {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let stale = lock_claim(0);
    let (state, wake) = FINAL_FENCE.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let worker = std::thread::spawn(move || {
        if trusted {
            wallet_selection::lock()
        } else {
            call(SESSION_LOCK_STEP, 1, stale).status
        }
    });
    let observed = state.lock().unwrap();
    let (observed, timed) = wake
        .wait_timeout_while(observed, Duration::from_secs(3), |state| !state.reached)
        .unwrap();
    assert!(!timed.timed_out());
    drop(observed);
    // Gate -> Viewing must remain available while the old step has no guards.
    assert_eq!(
        call(SESSION_LOCK_ABANDON, 2, stale).status,
        VaultNativeStatus::Ok
    );
    let current = lock_claim(3);
    drain_lock(current, 4);
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let generation = owner().lock().unwrap().selection.generation;
    let fresh = crate::vault_custody_create();
    assert_eq!(fresh.status, VaultNativeStatus::Ok);
    state.lock().unwrap().released = true;
    wake.notify_all();
    assert_eq!(worker.join().unwrap(), VaultNativeStatus::ViewingStale);
    let owner = owner().lock().unwrap();
    assert_eq!(owner.selection.generation, generation);
    assert!(owner.selection.active_hidden.is_some());
    assert!(!owner.lifecycle.session_control.lock_pending);
    drop(owner);
    let words = crate::vault_custody_words(fresh.lease.clone());
    let status = words.status;
    // SAFETY: This exact native result owns the allocation and it is released once.
    unsafe { crate::vault_mobile_free(words.response) };
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_custody_abort(fresh.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn lock_absorbs_hidden_close_in_each_request_order_with_an_exact_receipt() {
    for order in 0..4 {
        let _global = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        open_hidden(&payload);
        let (close, lock) = match order {
            0 | 1 => {
                let close = call(SESSION_CLOSE_REQUEST, 0, 0);
                if order == 1 {
                    assert_eq!(
                        call(SESSION_CLOSE_STEP, 1, close.ticket).status,
                        VaultNativeStatus::Pending
                    );
                }
                (close, lock_claim(2))
            }
            2 => {
                let lock = lock_claim(0);
                (call(SESSION_CLOSE_REQUEST, 1, 0), lock)
            }
            _ => {
                let lock = lock_claim(0);
                drain_lock(lock, 1);
                (call(SESSION_CLOSE_REQUEST, 2, 0), lock)
            }
        };
        drain_lock(lock, 3);
        for _ in 0..3 {
            if call(SESSION_CLOSE_STEP, 4, close.ticket).status == VaultNativeStatus::Ok {
                break;
            }
        }
        assert_eq!(close_reply(close.ticket), LIFECYCLE_REPLY_CLOSED);
        assert_eq!(
            call(SESSION_CLOSE_STEP, 5, close.ticket).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
        crate::install_viewing_for_test(&payload);
        open_hidden(&payload);
        assert_eq!(
            call(SESSION_CLOSE_STEP, 6, close.ticket).status,
            VaultNativeStatus::ViewingStale
        );
        assert!(owner().lock().unwrap().selection.active_hidden.is_some());
    }
}

#[test]
fn switch_joins_a_close_without_fault_or_replacing_the_switch_ticket() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = call(SESSION_CLOSE_REQUEST, 0, 0);
    let switch = wallet_selection::begin_switch().unwrap();
    for _ in 0..4 {
        if call(SESSION_CLOSE_STEP, 1, close.ticket).status == VaultNativeStatus::Ok {
            break;
        }
    }
    assert_eq!(
        call(SESSION_CLOSE_STEP, 2, close.ticket).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        wallet_selection::poll_switch(&switch),
        VaultNativeStatus::Ok
    );
    let state = call(SESSION_STATE, 0, 0);
    assert_ne!(state.flags & SESSION_SWITCH_PENDING, 0);
    assert_eq!(state.flags & SESSION_CLEANUP_FAULT, 0);
    assert_eq!(
        wallet_selection::cancel_switch(&switch),
        VaultNativeStatus::Ok
    );
}

#[test]
fn absent_hidden_close_never_waits_for_or_faults_a_retryable_lock() {
    for pending_lock in [false, true] {
        let _global = crate::global_c_abi_test_guard();
        let permit = call(SESSION_ADMISSION_BEGIN, 0, 0).ticket;
        let lock = pending_lock.then(|| lock_claim(0));
        let close = call(SESSION_CLOSE_REQUEST, 1, 0);
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close_reply(close.ticket), LIFECYCLE_REPLY_NOT_OPEN);
        assert_ne!(close.ticket, 0);
        assert_eq!(close.flags & SESSION_CLOSE_PENDING, 0);
        assert_eq!(
            call(SESSION_CLOSE_STEP, DRAIN_BUDGET_MS + 2, close.ticket).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
        if let Some(lock) = lock {
            assert_eq!(
                call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
                VaultNativeStatus::Expired
            );
        }
        assert_eq!(
            call(SESSION_ADMISSION_END, DRAIN_BUDGET_MS + 3, permit).status,
            VaultNativeStatus::Ok
        );
        let retry = lock_claim(DRAIN_BUDGET_MS + 4);
        drain_lock(retry, DRAIN_BUDGET_MS + 5);
        assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
    }
}

#[test]
fn lock_expiry_keeps_a_retryable_fence_but_close_failure_is_sticky() {
    let _global = crate::global_c_abi_test_guard();
    let permit = call(SESSION_ADMISSION_BEGIN, 0, 0).ticket;
    let expired = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, expired).status,
        VaultNativeStatus::Expired
    );
    let state = call(SESSION_STATE, 0, 0);
    assert_ne!(state.flags & SESSION_LOCK_PENDING, 0);
    assert_ne!(state.flags & SESSION_LOCK_FAILURE, 0);
    assert_eq!(
        state.flags & (SESSION_LOCK_IN_FLIGHT | SESSION_CLEANUP_FAULT),
        0
    );
    assert_eq!(
        call(SESSION_ADMISSION_END, DRAIN_BUDGET_MS, permit).status,
        VaultNativeStatus::Ok
    );
    let retry = lock_claim(DRAIN_BUDGET_MS);
    drain_lock(retry, DRAIN_BUDGET_MS + 1);
    let close = call(SESSION_CLOSE_REQUEST, DRAIN_BUDGET_MS + 2, 0);
    assert_eq!(
        call(SESSION_CLEANUP_FAILED, 0, close.ticket).status,
        VaultNativeStatus::Internal
    );
    let retry = lock_claim(DRAIN_BUDGET_MS + 3);
    drain_lock(retry, DRAIN_BUDGET_MS + 4);
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
    assert_eq!(
        call(SESSION_ADMISSION_BEGIN, 0, 0).status,
        VaultNativeStatus::Internal
    );
}

#[test]
fn native_result_layout_and_input_rejection_preserve_the_live_owner() {
    use std::mem::{offset_of, size_of};
    assert_eq!(size_of::<VaultSessionTransitionResult>(), 40);
    assert_eq!(offset_of!(VaultSessionTransitionResult, ticket), 8);
    assert_eq!(offset_of!(VaultSessionTransitionResult, wallet_epoch), 32);
    let _global = crate::global_c_abi_test_guard();
    // Lock and close have no command here; they are lifecycle events.
    let retired = (1..8).chain([0, 12, 13]).map(|event| (event, 0));
    for (event, ticket) in retired.chain([(SESSION_STATE, 1), (SESSION_ADMISSION_END, 0)]) {
        assert_eq!(
            vault_session_transition(event, ticket).status,
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(call(SESSION_STATE, 0, 0).flags, 0);
    }
}

#[test]
fn superseded_close_ids_and_late_begin_cannot_retire_a_successor() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let old = call(SESSION_CLOSE_REQUEST, 0, 0).ticket;
    let lock = lock_claim(1);
    drain_lock(lock, 2);
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let current = call(SESSION_CLOSE_REQUEST, 3, 0).ticket;
    assert_ne!(old, current);
    assert_eq!(
        call(SESSION_CLOSE_STEP, 4, old).status,
        VaultNativeStatus::ViewingStale
    );
    let mut late = passphrase_context::close_begin_for_request(Some(old));
    assert_eq!(late.status, VaultNativeStatus::ViewingStale);
    late.close.zeroize();
    assert!(owner().lock().unwrap().selection.active_hidden.is_some());
    assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
}

#[test]
fn a_borrowed_hidden_authorization_survives_until_actual_lock_drain() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let hidden = crate::viewing_api::snapshot().unwrap();
    let claim = authorization_claim(hidden.generation).unwrap();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, 1, lock).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    assert!(owner().lock().unwrap().selection.closing_hidden.is_some());
    assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
    drop(claim);
    drop(hidden);
    let retry = lock_claim(DRAIN_BUDGET_MS + 1);
    drain_lock(retry, DRAIN_BUDGET_MS + 2);
    assert!(owner().lock().unwrap().selection.closing_hidden.is_none());
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, retry).status,
        VaultNativeStatus::Ok
    );
}

#[test]
fn a_late_primitive_retirement_cannot_acknowledge_a_successor_close() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let retirement = {
        let mut viewing = healthy_lock().unwrap();
        let mut session = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .unwrap();
        begin_invalidation(&mut viewing, &mut session, None, true, true).unwrap()
    }
    .release();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = call(SESSION_CLOSE_REQUEST, 0, 0).ticket;
    let mut viewing = healthy_lock().unwrap();
    assert_eq!(
        finish_invalidation(&mut viewing, retirement, None),
        Err(VaultNativeStatus::ViewingStale)
    );
    assert!(viewing.selection.active_hidden.is_some());
    assert!(viewing.lifecycle.session_control.owns_close(close));
}

#[test]
fn an_undelivered_admission_does_not_strand_the_next_lock() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let permit = call(SESSION_ADMISSION_BEGIN, 5, 0);
    session_delivery_failed(SESSION_ADMISSION_BEGIN, &permit);
    let current = lock_claim(7);
    drain_lock(current, 8);
    assert_eq!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
}

#[test]
fn duplicate_completed_close_requests_preserve_the_receipt_until_a_new_hidden_owner() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let original = call(SESSION_CLOSE_REQUEST, 0, 0).ticket;
    let lock = lock_claim(1);
    drain_lock(lock, 2);
    let duplicate = call(SESSION_CLOSE_REQUEST, 3, 0);
    assert_eq!(duplicate.ticket, original);
    assert_eq!(close_reply(duplicate.ticket), LIFECYCLE_REPLY_CLOSED);
    assert_eq!(
        call(SESSION_CLOSE_STEP, 4, original).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(duplicate.flags & SESSION_CLOSE_PENDING, 0);

    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = call(SESSION_CLOSE_REQUEST, 5, 0).ticket;
    assert_ne!(close, original);
    for _ in 0..4 {
        if call(SESSION_CLOSE_STEP, 6, close).status == VaultNativeStatus::Ok {
            break;
        }
    }
    assert_eq!(
        call(SESSION_CLOSE_STEP, 6, close).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(call(SESSION_CLOSE_REQUEST, 7, 0).ticket, close);
    let pending = vault_passphrase_context_begin();
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    let successor = call(SESSION_CLOSE_REQUEST, 8, 0).ticket;
    assert_ne!(successor, close);
    assert_eq!(
        call(SESSION_CLOSE_STEP, 9, close).status,
        VaultNativeStatus::ViewingStale
    );
    assert!(owner().lock().unwrap().selection.pending_hidden.is_some());
}
