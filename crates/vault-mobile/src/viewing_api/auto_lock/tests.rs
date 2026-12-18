use super::*;

const UNREADABLE: u32 = u32::MAX;

fn background(delay: u32) -> AutoLockEvent {
    AutoLockEvent::decode(AUTO_LOCK_BACKGROUND, delay, 0).unwrap()
}

fn decision(lock: bool, background: bool) -> AutoLockDecision {
    AutoLockDecision {
        lock,
        background,
        ..AutoLockDecision::default()
    }
}

#[test]
fn each_choice_starts_an_inclusive_deadline_only_at_background() {
    for delay in [30_u32, 60] {
        let mut machine = AutoLock::default();
        let started = machine.apply(background(delay), 1_000, true);
        let deadline = 1_000 + u64::from(delay) * 1_000;
        assert!(started.entered && started.background && !started.lock);
        let (epoch, after) = started.timer.unwrap();
        assert_eq!(after, deadline - 1_000);
        let early = machine.apply(AutoLockEvent::Timer { epoch }, deadline - 1, true);
        assert!(!early.lock, "a timer one millisecond early must recheck");
        assert_eq!(early.timer, Some((epoch, 1)));
        let due = machine.apply(AutoLockEvent::Timer { epoch }, deadline, true);
        assert_eq!(due, decision(true, true));
    }
    let mut machine = AutoLock::default();
    let immediate = machine.apply(background(0), 1_000, true);
    assert_eq!(
        immediate,
        AutoLockDecision {
            lock: true,
            background: true,
            entered: true,
            timer: None
        }
    );
}

#[test]
fn unreadable_or_unsupported_preference_and_unsafe_device_lock_at_background() {
    for delay in [UNREADABLE, 1, 31, 45, 120] {
        let mut machine = AutoLock::default();
        let result = machine.apply(background(delay), 1_000, true);
        assert!(
            result.lock && result.entered && result.timer.is_none(),
            "{delay}"
        );
    }
    let mut machine = AutoLock::default();
    let result = machine.apply(background(60), 1_000, false);
    assert!(result.lock && result.timer.is_none());
    let mut machine = AutoLock::default();
    let overflow = machine.apply(background(30), u64::MAX - 1, true);
    assert!(overflow.lock && overflow.timer.is_none());
}

#[test]
fn duplicate_background_callbacks_share_one_epoch() {
    let mut machine = AutoLock::default();
    let first = machine.apply(background(30), 0, true);
    let (epoch, _) = first.timer.unwrap();
    let duplicate = machine.apply(background(60), 10_000, true);
    assert_eq!(duplicate, decision(false, true));
    let unsafe_duplicate = machine.apply(background(0), 10_000, false);
    assert_eq!(unsafe_duplicate, decision(false, true));
    assert!(
        !machine
            .apply(AutoLockEvent::Timer { epoch }, 29_999, true)
            .lock
    );
    assert!(
        machine
            .apply(AutoLockEvent::Timer { epoch }, 30_000, true)
            .lock
    );
}

#[test]
fn return_before_expiry_keeps_the_session_and_stale_timers_do_nothing() {
    let mut machine = AutoLock::default();
    let (old, _) = machine.apply(background(30), 0, true).timer.unwrap();
    assert_eq!(
        machine.apply(AutoLockEvent::Active, 29_999, true),
        decision(false, false)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Timer { epoch: old }, 30_000, true),
        decision(false, false)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Admission, 100_000, true),
        decision(false, false)
    );
    let (next, after) = machine.apply(background(60), 40_000, true).timer.unwrap();
    assert_eq!(after, 60_000);
    assert_ne!(next, old);
    let stale = machine.apply(AutoLockEvent::Timer { epoch: old }, 50_000, true);
    assert_eq!(stale, decision(false, true), "no lock and no extra timer");
    assert!(
        machine
            .apply(AutoLockEvent::Timer { epoch: next }, 100_000, true)
            .lock
    );
}

#[test]
fn expiry_is_rechecked_without_a_timer_on_return_and_admission() {
    let mut machine = AutoLock::default();
    machine.apply(background(60), 0, true);
    // The timer never ran, as when the OS suspended the process.
    assert_eq!(
        machine.apply(AutoLockEvent::Active, 60_000, true),
        decision(true, false)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Admission, 60_001, true),
        decision(false, false)
    );

    let mut machine = AutoLock::default();
    machine.apply(background(30), 0, true);
    assert_eq!(
        machine.apply(AutoLockEvent::Admission, 29_999, true),
        decision(false, true)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Admission, 30_000, true),
        decision(true, true)
    );
    // The deadline is consumed; a later safe check does not lock again.
    assert_eq!(
        machine.apply(AutoLockEvent::Admission, 30_001, true),
        decision(false, true)
    );
}

#[test]
fn a_clock_that_did_not_advance_never_expires_early() {
    let mut machine = AutoLock::default();
    let (epoch, _) = machine.apply(background(30), 5_000, true).timer.unwrap();
    for _ in 0..3 {
        let result = machine.apply(AutoLockEvent::Timer { epoch }, 5_000, true);
        assert_eq!(result.timer, Some((epoch, 30_000)));
        assert!(!result.lock);
    }
    assert!(!machine.apply(AutoLockEvent::Admission, 5_000, true).lock);
}

#[test]
fn device_lock_overrides_grace_and_invalidates_its_timer() {
    let mut machine = AutoLock::default();
    let (epoch, _) = machine.apply(background(60), 0, true).timer.unwrap();
    assert_eq!(
        machine.apply(AutoLockEvent::Admission, 1, false),
        decision(true, true)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Timer { epoch }, 60_000, true),
        decision(false, true)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Active, 120_000, true),
        decision(false, false)
    );
    // An unsafe device answers lock on every check; native keeps one request.
    assert!(machine.apply(AutoLockEvent::Admission, 120_001, false).lock);
    assert!(machine.apply(AutoLockEvent::Admission, 120_002, false).lock);
    assert!(machine.apply(AutoLockEvent::Active, 120_003, false).lock);
    assert!(!machine.is_foreground());
}

#[test]
fn lock_now_consumes_grace_in_any_presence() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.apply(AutoLockEvent::LockNow, 0, true),
        decision(true, false)
    );
    let (epoch, _) = machine.apply(background(60), 1, true).timer.unwrap();
    assert_eq!(
        machine.apply(AutoLockEvent::LockNow, 2, true),
        decision(true, true)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Timer { epoch }, 100_000, true),
        decision(false, true)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Active, 100_000, true),
        decision(false, false)
    );
}

#[test]
fn temporary_inactivity_never_starts_or_cancels_grace() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.apply(AutoLockEvent::Inactive, 0, true),
        decision(false, false)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Active, 3_600_000, true),
        decision(false, false)
    );
    machine.apply(AutoLockEvent::Inactive, 3_600_001, true);
    let (epoch, _) = machine
        .apply(background(30), 3_600_002, true)
        .timer
        .unwrap();
    assert_eq!(
        machine.apply(AutoLockEvent::Inactive, 3_600_003, true),
        decision(false, true)
    );
    assert!(
        machine
            .apply(AutoLockEvent::Timer { epoch }, 3_630_002, true)
            .lock
    );
}

#[test]
fn each_background_captures_its_own_preference() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.apply(background(30), 0, true).timer.unwrap().1,
        30_000
    );
    machine.apply(AutoLockEvent::Active, 1, true);
    assert_eq!(
        machine.apply(background(60), 1, true).timer.unwrap().1,
        60_000
    );
}

#[test]
fn a_fresh_owner_restores_no_deadline() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.apply(AutoLockEvent::Active, u64::MAX, true),
        decision(false, false)
    );
    assert_eq!(
        machine.apply(AutoLockEvent::Timer { epoch: 0 }, u64::MAX, true),
        decision(false, false)
    );
}

#[test]
fn c_abi_rejects_unknown_input_and_fails_closed() {
    let _global = crate::global_c_abi_test_guard();
    let closed = VaultAutoLockResult::fail_closed(VaultNativeStatus::InvalidInput);
    assert_eq!(vault_auto_lock_event(0, 0, 1, 0, 0), closed);
    assert_eq!(vault_auto_lock_event(7, 0, 1, 0, 0), closed);
    assert_eq!(vault_auto_lock_event(AUTO_LOCK_ACTIVE, 0, 2, 0, 0), closed);

    let started = vault_auto_lock_event(AUTO_LOCK_BACKGROUND, 1_000, 1, 30, 0);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(
        (started.lock, started.background, started.entered),
        (0, 1, 1)
    );
    assert_eq!(started.timer_ms, 30_000);
    let fired = vault_auto_lock_event(AUTO_LOCK_TIMER, 31_000, 1, 0, started.timer_epoch);
    assert_eq!((fired.status, fired.lock), (VaultNativeStatus::Ok, 1));
    let active = vault_auto_lock_event(AUTO_LOCK_ACTIVE, 31_001, 1, 0, 0);
    assert_eq!((active.lock, active.background), (0, 0));
}

#[test]
fn expiry_fences_work_before_native_delivery_and_only_the_receipt_reopens_it() {
    use super::super::{private_work::*, session::*};
    let _global = crate::global_c_abi_test_guard();
    let started = vault_auto_lock_event(AUTO_LOCK_BACKGROUND, 1_000, 1, 30, 0);
    assert_eq!(started.timer_ms, 30_000);
    assert_eq!(
        vault_auto_lock_event(AUTO_LOCK_ACTIVE, 31_000, 1, 0, 0).lock,
        1
    );
    // Android reports Active at both start and resume. Neither the second
    // event nor an admission check may clear the first event's fence.
    for event in [AUTO_LOCK_ACTIVE, AUTO_LOCK_ADMISSION] {
        vault_auto_lock_event(event, 31_001, 1, 0, 0);
        assert!(owner().lock().unwrap().session_control.lock_pending());
        assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
        assert_eq!(
            crate::vault_session_transition(SESSION_ADMISSION_BEGIN, 31_001, 0).status,
            VaultNativeStatus::Pending
        );
    }
    let claim = crate::vault_session_transition(SESSION_LOCK_CLAIM, 31_002, 0);
    assert_eq!(claim.status, VaultNativeStatus::Ok);
    assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
    for _ in 0..4 {
        let step = crate::vault_session_transition(SESSION_LOCK_STEP, 31_003, claim.ticket);
        if step.status == VaultNativeStatus::Ok {
            break;
        }
        assert_eq!(step.status, VaultNativeStatus::Pending);
    }
    assert_eq!(
        crate::vault_session_transition(SESSION_LOCK_RECEIPT, 31_004, claim.ticket).status,
        VaultNativeStatus::Ok
    );
    let fresh = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_ne!(fresh, 0);
    assert_eq!(vault_work_end(fresh), VaultNativeStatus::Ok);
}

#[test]
fn public_header_matches_the_result_layout_and_event_codes() {
    let compact = include_str!("../../../include/vault_mobile.h")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    for declaration in [
        "enum { VAULT_AUTO_LOCK_ACTIVE = 1, VAULT_AUTO_LOCK_INACTIVE = 2, VAULT_AUTO_LOCK_BACKGROUND = 3, VAULT_AUTO_LOCK_LOCK_NOW = 4, VAULT_AUTO_LOCK_TIMER = 5, VAULT_AUTO_LOCK_ADMISSION = 6 };",
        "typedef struct VaultAutoLockResult { uint32_t status; uint32_t lock;",
        "uint64_t timer_epoch; /* echo with VAULT_AUTO_LOCK_TIMER */ uint64_t timer_ms;",
        "VaultAutoLockResult vault_auto_lock_event(uint32_t event, uint64_t now_ms, uint32_t device_safe, uint32_t delay_seconds, uint64_t timer_epoch);",
    ] {
        assert!(compact.contains(declaration), "{declaration}");
    }
    assert_eq!(
        [
            AUTO_LOCK_ACTIVE,
            AUTO_LOCK_INACTIVE,
            AUTO_LOCK_BACKGROUND,
            AUTO_LOCK_LOCK_NOW,
            AUTO_LOCK_TIMER,
            AUTO_LOCK_ADMISSION
        ],
        [1, 2, 3, 4, 5, 6]
    );
    assert_eq!(std::mem::size_of::<VaultAutoLockResult>(), 32);
}

#[test]
fn poisoned_custody_answers_lock_for_every_event() {
    let _global = crate::global_c_abi_test_guard();
    let panic = catch_unwind(|| {
        let _owner = owner().lock().unwrap();
        panic!("poison the viewing owner for this test");
    });
    assert!(panic.is_err());
    for event in [AUTO_LOCK_ACTIVE, AUTO_LOCK_INACTIVE, AUTO_LOCK_ADMISSION] {
        assert_eq!(
            vault_auto_lock_event(event, 0, 1, 0, 0),
            VaultAutoLockResult::fail_closed(VaultNativeStatus::Internal)
        );
    }
}
