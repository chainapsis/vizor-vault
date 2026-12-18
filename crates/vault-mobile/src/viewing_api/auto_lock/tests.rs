use super::*;

const UNREADABLE: u32 = u32::MAX;

fn background(delay: u32) -> AutoLockEvent {
    AutoLockEvent::decode(AUTO_LOCK_BACKGROUND, delay, 0).unwrap()
}

impl AutoLock {
    /// Timing only, as if each requested Lock drained at once.
    fn step(&mut self, event: AutoLockEvent, now_ms: u64, device_safe: bool) -> AutoLockDecision {
        AutoLockDecision {
            request: false,
            admitted: false,
            ..self.apply(event, now_ms, device_safe, false)
        }
    }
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
        let started = machine.step(background(delay), 1_000, true);
        let deadline = 1_000 + u64::from(delay) * 1_000;
        assert!(started.entered && started.background && !started.lock);
        let (epoch, after) = started.timer.unwrap();
        assert_eq!(after, deadline - 1_000);
        let early = machine.step(AutoLockEvent::Timer { epoch }, deadline - 1, true);
        assert!(!early.lock, "a timer one millisecond early must recheck");
        assert_eq!(early.timer, Some((epoch, 1)));
        let due = machine.step(AutoLockEvent::Timer { epoch }, deadline, true);
        assert_eq!(due, decision(true, true));
    }
    let mut machine = AutoLock::default();
    let immediate = machine.step(background(0), 1_000, true);
    assert_eq!(
        immediate,
        AutoLockDecision {
            lock: true,
            background: true,
            entered: true,
            ..AutoLockDecision::default()
        }
    );
}

#[test]
fn unreadable_or_unsupported_preference_and_unsafe_device_lock_at_background() {
    for delay in [UNREADABLE, 1, 31, 45, 120] {
        let mut machine = AutoLock::default();
        let result = machine.step(background(delay), 1_000, true);
        assert!(
            result.lock && result.entered && result.timer.is_none(),
            "{delay}"
        );
    }
    let mut machine = AutoLock::default();
    let result = machine.step(background(60), 1_000, false);
    assert!(result.lock && result.timer.is_none());
    let mut machine = AutoLock::default();
    let overflow = machine.step(background(30), u64::MAX - 1, true);
    assert!(overflow.lock && overflow.timer.is_none());
}

#[test]
fn duplicate_background_callbacks_share_one_epoch() {
    let mut machine = AutoLock::default();
    let first = machine.step(background(30), 0, true);
    let (epoch, _) = first.timer.unwrap();
    let duplicate = machine.step(background(60), 10_000, true);
    assert_eq!(duplicate, decision(false, true));
    let unsafe_duplicate = machine.step(background(0), 10_000, false);
    assert_eq!(unsafe_duplicate, decision(false, true));
    assert!(
        !machine
            .step(AutoLockEvent::Timer { epoch }, 29_999, true)
            .lock
    );
    assert!(
        machine
            .step(AutoLockEvent::Timer { epoch }, 30_000, true)
            .lock
    );
}

#[test]
fn return_before_expiry_keeps_the_session_and_stale_timers_do_nothing() {
    let mut machine = AutoLock::default();
    let (old, _) = machine.step(background(30), 0, true).timer.unwrap();
    assert_eq!(
        machine.step(AutoLockEvent::Active, 29_999, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Timer { epoch: old }, 30_000, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 100_000, true),
        decision(false, false)
    );
    let (next, after) = machine.step(background(60), 40_000, true).timer.unwrap();
    assert_eq!(after, 60_000);
    assert_ne!(next, old);
    let stale = machine.step(AutoLockEvent::Timer { epoch: old }, 50_000, true);
    assert_eq!(stale, decision(false, true), "no lock and no extra timer");
    assert!(
        machine
            .step(AutoLockEvent::Timer { epoch: next }, 100_000, true)
            .lock
    );
}

#[test]
fn expiry_is_rechecked_without_a_timer_on_return_and_admission() {
    let mut machine = AutoLock::default();
    machine.step(background(60), 0, true);
    // The timer never ran, as when the OS suspended the process.
    assert_eq!(
        machine.step(AutoLockEvent::Active, 60_000, true),
        decision(true, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 60_001, true),
        decision(false, false)
    );

    let mut machine = AutoLock::default();
    machine.step(background(30), 0, true);
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 29_999, true),
        decision(false, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 30_000, true),
        decision(true, true)
    );
    // The deadline is consumed; a later safe check does not lock again.
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 30_001, true),
        decision(false, true)
    );
}

#[test]
fn a_clock_that_did_not_advance_never_expires_early() {
    let mut machine = AutoLock::default();
    let (epoch, _) = machine.step(background(30), 5_000, true).timer.unwrap();
    for _ in 0..3 {
        let result = machine.step(AutoLockEvent::Timer { epoch }, 5_000, true);
        assert_eq!(result.timer, Some((epoch, 30_000)));
        assert!(!result.lock);
    }
    assert!(!machine.step(AutoLockEvent::Admission, 5_000, true).lock);
}

#[test]
fn device_lock_overrides_grace_and_invalidates_its_timer() {
    let mut machine = AutoLock::default();
    let (epoch, _) = machine.step(background(60), 0, true).timer.unwrap();
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 1, false),
        decision(true, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Timer { epoch }, 60_000, true),
        decision(false, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Active, 120_000, true),
        decision(false, false)
    );
    // An unsafe device must stay locked on every check.
    assert!(machine.step(AutoLockEvent::Admission, 120_001, false).lock);
    assert!(machine.step(AutoLockEvent::Admission, 120_002, false).lock);
    assert!(machine.step(AutoLockEvent::Active, 120_003, false).lock);
    assert!(!machine.is_foreground());
}

#[test]
fn lock_now_consumes_grace_in_any_presence() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.step(AutoLockEvent::LockNow, 0, true),
        decision(true, false)
    );
    machine.step(AutoLockEvent::Admission, 1, true);
    let (epoch, _) = machine.step(background(60), 1, true).timer.unwrap();
    assert_eq!(
        machine.step(AutoLockEvent::LockNow, 2, true),
        decision(true, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Timer { epoch }, 100_000, true),
        decision(false, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Active, 100_000, true),
        decision(false, false)
    );
}

#[test]
fn temporary_inactivity_never_starts_or_cancels_grace() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.step(AutoLockEvent::Inactive, 0, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Active, 3_600_000, true),
        decision(false, false)
    );
    machine.step(AutoLockEvent::Inactive, 3_600_001, true);
    let (epoch, _) = machine.step(background(30), 3_600_002, true).timer.unwrap();
    assert_eq!(
        machine.step(AutoLockEvent::Inactive, 3_600_003, true),
        decision(false, true)
    );
    assert!(
        machine
            .step(AutoLockEvent::Timer { epoch }, 3_630_002, true)
            .lock
    );
}

#[test]
fn each_background_captures_its_own_preference() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.step(background(30), 0, true).timer.unwrap().1,
        30_000
    );
    machine.step(AutoLockEvent::Active, 1, true);
    assert_eq!(
        machine.step(background(60), 1, true).timer.unwrap().1,
        60_000
    );
}

#[test]
fn a_fresh_owner_restores_no_deadline() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.step(AutoLockEvent::Active, u64::MAX, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Timer { epoch: 0 }, u64::MAX, true),
        decision(false, false)
    );
}

#[test]
fn one_lock_is_requested_until_a_safe_foreground_is_admitted_again() {
    use AutoLockEvent::{Active, Admission, LockNow};
    // event, device safe, session fenced -> lock requested, admitted
    let steps = [
        (Admission, true, false, false, true),
        (Admission, false, false, true, false),
        // The Lock is running. Nothing asks twice or reopens admission early.
        (Admission, false, true, false, false),
        (LockNow, true, true, false, false),
        (Active, true, true, false, false),
        (Admission, true, true, false, false),
        // It drained while the device is still unsafe. A check asks for no
        // second Lock, but an explicit one always does.
        (Admission, false, false, false, false),
        (LockNow, true, false, true, false),
        // An actual return to an unsafe device asks for one more.
        (Active, false, false, true, false),
        (Active, false, true, false, false),
        // Only a safe check after the drain admits, and arms the next request.
        (Admission, true, false, false, true),
        (LockNow, true, false, true, false),
    ];
    let mut machine = AutoLock::default();
    for (index, (event, safe, pending, request, admitted)) in steps.into_iter().enumerate() {
        let result = machine.apply(event, 0, safe, pending);
        assert_eq!(
            (result.request, result.admitted),
            (request, admitted),
            "step {index}"
        );
    }
}

#[test]
fn a_user_lock_in_progress_neither_blocks_auto_lock_admission_nor_is_replaced() {
    let mut machine = AutoLock::default();
    let checked = machine.apply(AutoLockEvent::Admission, 0, true, true);
    assert_eq!((checked.request, checked.admitted), (false, true));
    let joined = machine.apply(AutoLockEvent::LockNow, 1, true, true);
    assert_eq!((joined.request, joined.admitted), (false, false));
    let drained = machine.apply(AutoLockEvent::Admission, 2, true, false);
    assert_eq!((drained.request, drained.admitted), (false, true));
}

#[test]
fn background_never_admits_and_starts_no_grace_after_a_requested_lock() {
    let mut machine = AutoLock::default();
    let grace = machine.apply(background(30), 0, true, false);
    assert!(!grace.admitted && grace.timer.is_some());
    assert!(
        !machine
            .apply(AutoLockEvent::Admission, 1, true, false)
            .admitted
    );
    assert!(
        machine
            .apply(AutoLockEvent::Active, 2, true, false)
            .admitted
    );

    // Screen off locks first; the stop that follows has no session to keep.
    assert!(
        machine
            .apply(AutoLockEvent::LockNow, 3, true, false)
            .request
    );
    for pending in [true, false] {
        let mut machine = AutoLock {
            requested: true,
            ..AutoLock::default()
        };
        let stopped = machine.apply(background(30), 4, true, pending);
        assert!(stopped.entered && stopped.timer.is_none());
        assert!(!stopped.request && !stopped.admitted);
        let returned = machine.apply(AutoLockEvent::Active, 3_600_000, true, pending);
        assert!(!returned.request);
        assert_eq!(returned.admitted, !pending);
    }
}

#[test]
fn c_abi_rejects_unknown_input_and_fails_closed() {
    let _global = crate::global_c_abi_test_guard();
    vault_auto_lock_event(AUTO_LOCK_ACTIVE, 0, 1, 0, 0);
    let refused = [
        vault_auto_lock_event(0, 0, 1, 0, 0),
        vault_auto_lock_event(7, 0, 1, 0, 0),
        vault_auto_lock_event(AUTO_LOCK_ACTIVE, 0, 2, 0, 0),
    ];
    for (index, result) in refused.iter().enumerate() {
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
        assert_eq!((result.admitted, result.entered), (0, 1));
        assert_eq!(result.lock, u32::from(index == 0), "one Lock per failure");
    }

    let started = vault_auto_lock_event(AUTO_LOCK_BACKGROUND, 1_000, 1, 30, 0);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!((started.lock, started.admitted, started.entered), (0, 0, 1));
    assert_eq!(started.timer_ms, 30_000);
    let fired = vault_auto_lock_event(AUTO_LOCK_TIMER, 31_000, 1, 0, started.timer_epoch);
    assert_eq!((fired.status, fired.lock), (VaultNativeStatus::Ok, 1));
    let active = vault_auto_lock_event(AUTO_LOCK_ACTIVE, 31_001, 1, 0, 0);
    assert_eq!(
        (active.lock, active.admitted),
        (0, 0),
        "its Lock still runs"
    );
    let invalid = vault_auto_lock_event(0, 0, 1, 0, 0);
    assert_eq!(invalid.lock, 1, "a working report re-arms the failure Lock");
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
    // event nor an admission check may clear the first event's fence, ask for
    // another Lock or admit work.
    for event in [AUTO_LOCK_ACTIVE, AUTO_LOCK_ADMISSION] {
        let repeated = vault_auto_lock_event(event, 31_001, 1, 0, 0);
        assert_eq!((repeated.lock, repeated.admitted), (0, 0));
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
    let reopened = vault_auto_lock_event(AUTO_LOCK_ADMISSION, 31_005, 1, 0, 0);
    assert_eq!((reopened.lock, reopened.admitted), (0, 1));
    let fresh = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_ne!(fresh, 0);
    assert_eq!(vault_work_end(fresh), VaultNativeStatus::Ok);
}

#[test]
fn a_completed_user_lock_never_hides_the_next_auto_lock_request() {
    use super::super::session::*;
    let _global = crate::global_c_abi_test_guard();
    vault_auto_lock_event(AUTO_LOCK_ACTIVE, 0, 1, 0, 0);
    let user = crate::vault_session_transition(SESSION_LOCK_CLAIM, 1, 0);
    assert_eq!(user.status, VaultNativeStatus::Ok);
    // Joining the user's running Lock asks native for nothing.
    assert_eq!(
        vault_auto_lock_event(AUTO_LOCK_LOCK_NOW, 2, 1, 0, 0).lock,
        0
    );
    while crate::vault_session_transition(SESSION_LOCK_STEP, 3, user.ticket).status
        == VaultNativeStatus::Pending
    {}
    assert_eq!(
        crate::vault_session_transition(SESSION_LOCK_RECEIPT, 4, user.ticket).status,
        VaultNativeStatus::Ok
    );
    // Native clears the user Lock's retry policy on exactly this request.
    let next = vault_auto_lock_event(AUTO_LOCK_LOCK_NOW, 5, 1, 0, 0);
    assert_eq!((next.lock, next.admitted), (1, 0));
    assert!(owner().lock().unwrap().session_control.lock_pending());
}

#[test]
fn public_header_matches_the_result_layout_and_event_codes() {
    let compact = include_str!("../../../include/vault_mobile.h")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    for declaration in [
        "#define VAULT_AUTO_LOCK_ACTIVE 1u",
        "#define VAULT_AUTO_LOCK_INACTIVE 2u",
        "#define VAULT_AUTO_LOCK_BACKGROUND 3u",
        "#define VAULT_AUTO_LOCK_LOCK_NOW 4u",
        "#define VAULT_AUTO_LOCK_TIMER 5u",
        "#define VAULT_AUTO_LOCK_ADMISSION 6u",
        "typedef struct VaultAutoLockResult { uint32_t status; uint32_t lock; /* 1: start the native Lock path once for this event */ uint32_t admitted;",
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
fn poisoned_custody_admits_nothing_and_requests_one_lock() {
    let _global = crate::global_c_abi_test_guard();
    vault_auto_lock_event(AUTO_LOCK_ACTIVE, 0, 1, 0, 0);
    let panic = catch_unwind(|| {
        let _owner = owner().lock().unwrap();
        panic!("poison the viewing owner for this test");
    });
    assert!(panic.is_err());
    for (event, lock) in [
        (AUTO_LOCK_ACTIVE, 1),
        (AUTO_LOCK_INACTIVE, 0),
        (AUTO_LOCK_ADMISSION, 0),
    ] {
        let result = vault_auto_lock_event(event, 0, 1, 0, 0);
        assert_eq!(result.status, VaultNativeStatus::Internal);
        assert_eq!((result.lock, result.admitted), (lock, 0));
    }
}
