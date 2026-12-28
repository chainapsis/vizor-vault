use super::*;

const UNREADABLE: u64 = u64::MAX;

fn background(_delay: u64) -> AutoLockEvent {
    AutoLockEvent::Background
}

fn configured(delay: u64) -> AutoLock {
    let mut machine = AutoLock::default();
    machine.set_delay_seconds(delay);
    machine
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
    for delay in [30, 60] {
        let mut machine = configured(delay);
        let started = machine.step(background(delay), 1_000, true);
        let deadline = 1_000 + delay * 1_000;
        assert!(started.entered && started.background && !started.lock);
        assert_eq!(machine.grace_ms(1_000), Some(deadline - 1_000));
        let early = machine.step(AutoLockEvent::Wake, deadline - 1, true);
        assert!(!early.lock, "a wake one millisecond early must look again");
        assert_eq!(machine.grace_ms(deadline - 1), Some(1));
        let due = machine.step(AutoLockEvent::Wake, deadline, true);
        assert_eq!(due, decision(true, true));
        assert_eq!(machine.grace_ms(deadline), None);
    }
    let mut machine = configured(0);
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
        let mut machine = configured(delay);
        let result = machine.step(background(delay), 1_000, true);
        assert!(
            result.lock && result.entered && machine.grace_ms(1_000).is_none(),
            "{delay}"
        );
    }
    let mut machine = configured(60);
    let result = machine.step(background(60), 1_000, false);
    assert!(result.lock && machine.grace_ms(1_000).is_none());
    let mut machine = configured(30);
    let overflow = machine.step(background(30), u64::MAX - 1, true);
    assert!(overflow.lock && machine.grace_ms(u64::MAX - 1).is_none());
}

#[test]
fn duplicate_background_callbacks_share_one_epoch() {
    let mut machine = configured(30);
    machine.step(background(30), 0, true);
    machine.set_delay_seconds(60);
    let duplicate = machine.step(background(60), 10_000, true);
    assert_eq!(duplicate, decision(false, true));
    let unsafe_duplicate = machine.step(background(0), 10_000, false);
    assert_eq!(unsafe_duplicate, decision(false, true));
    assert!(!machine.step(AutoLockEvent::Wake, 29_999, true).lock);
    assert!(machine.step(AutoLockEvent::Wake, 30_000, true).lock);
}

#[test]
fn return_before_expiry_keeps_the_session_and_stale_timers_do_nothing() {
    let mut machine = configured(30);
    machine.step(background(30), 0, true);
    assert_eq!(
        machine.step(AutoLockEvent::Active, 29_999, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Wake, 30_000, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 100_000, true),
        decision(false, false)
    );
    machine.set_delay_seconds(60);
    machine.step(background(60), 40_000, true);
    assert_eq!(machine.grace_ms(40_000), Some(60_000));
    // The wake of the first grace arrives late, inside the second one.
    let stale = machine.step(AutoLockEvent::Wake, 50_000, true);
    assert_eq!(stale, decision(false, true));
    assert_eq!(machine.grace_ms(50_000), Some(50_000));
    assert!(machine.step(AutoLockEvent::Wake, 100_000, true).lock);
}

#[test]
fn expiry_is_rechecked_without_a_timer_on_return_and_admission() {
    let mut machine = configured(60);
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

    let mut machine = configured(30);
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
    let mut machine = configured(30);
    machine.step(background(30), 5_000, true);
    for _ in 0..3 {
        let result = machine.step(AutoLockEvent::Wake, 5_000, true);
        assert_eq!(machine.grace_ms(5_000), Some(30_000));
        assert!(!result.lock);
    }
    assert!(!machine.step(AutoLockEvent::Admission, 5_000, true).lock);
}

#[test]
fn device_lock_overrides_grace_and_invalidates_its_timer() {
    let mut machine = configured(60);
    machine.step(background(60), 0, true);
    assert_eq!(
        machine.step(AutoLockEvent::Admission, 1, false),
        decision(true, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Wake, 60_000, true),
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
    machine.set_delay_seconds(60);
    machine.step(background(60), 1, true);
    assert_eq!(
        machine.step(AutoLockEvent::LockNow, 2, true),
        decision(true, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Wake, 100_000, true),
        decision(false, true)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Active, 100_000, true),
        decision(false, false)
    );
}

#[test]
fn temporary_inactivity_never_starts_or_cancels_grace() {
    let mut machine = configured(30);
    assert_eq!(
        machine.step(AutoLockEvent::Inactive, 0, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Active, 3_600_000, true),
        decision(false, false)
    );
    machine.step(AutoLockEvent::Inactive, 3_600_001, true);
    machine.step(background(30), 3_600_002, true);
    assert_eq!(
        machine.step(AutoLockEvent::Inactive, 3_600_003, true),
        decision(false, true)
    );
    assert!(machine.step(AutoLockEvent::Wake, 3_630_002, true).lock);
}

#[test]
fn inactivity_with_an_unsafe_device_locks() {
    let mut machine = AutoLock::default();
    let off = machine.apply(AutoLockEvent::Inactive, 0, false, false);
    assert!(off.lock && off.request && !off.admitted);
}

#[test]
fn each_background_captures_its_own_preference() {
    let mut machine = configured(30);
    machine.step(background(30), 0, true);
    assert_eq!(machine.grace_ms(0), Some(30_000));
    machine.step(AutoLockEvent::Active, 1, true);
    machine.set_delay_seconds(60);
    machine.step(background(60), 1, true);
    assert_eq!(machine.grace_ms(1), Some(60_000));
}

#[test]
fn a_fresh_owner_restores_no_deadline() {
    let mut machine = AutoLock::default();
    assert_eq!(
        machine.step(AutoLockEvent::Active, u64::MAX, true),
        decision(false, false)
    );
    assert_eq!(
        machine.step(AutoLockEvent::Wake, u64::MAX, true),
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
    let mut machine = configured(30);
    let grace = machine.apply(background(30), 0, true, false);
    assert!(!grace.admitted && machine.grace_ms(0).is_some());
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
        let mut machine = configured(30);
        machine.requested = true;
        let stopped = machine.apply(background(30), 4, true, pending);
        assert!(stopped.entered && machine.grace_ms(4).is_none());
        assert!(!stopped.request && !stopped.admitted);
        let returned = machine.apply(AutoLockEvent::Active, 3_600_000, true, pending);
        assert!(!returned.request);
        assert_eq!(returned.admitted, !pending);
    }
}

#[test]
fn internal_prompt_does_not_arm_hidden_grace_but_background_does() {
    let mut machine = configured(30);
    machine.observe_hidden(AutoLockEvent::Inactive, 0, true, true);
    machine.apply(AutoLockEvent::Inactive, 0, true, false);
    assert_eq!(machine.grace_ms(0), None);
    machine.observe_hidden(AutoLockEvent::Background, 40_000, true, true);
    machine.apply(AutoLockEvent::Background, 40_000, true, false);
    assert_eq!(machine.grace_ms(40_000), Some(15_000));
    assert!(
        machine
            .apply(AutoLockEvent::Active, 55_000, true, false)
            .lock
    );
}

#[test]
fn immediate_hidden_lock_exempts_internal_prompts_and_covers_late_publication() {
    let mut machine = configured(0);
    machine.observe_hidden(AutoLockEvent::Inactive, 1, true, true);
    assert!(!machine.apply(AutoLockEvent::Inactive, 1, true, false).lock);
    machine.observe_hidden(AutoLockEvent::Background, 2, true, true);
    assert!(
        machine
            .apply(AutoLockEvent::Background, 2, true, false)
            .lock
    );

    let mut machine = configured(0);
    machine.observe_hidden(AutoLockEvent::Inactive, 1, false, false);
    machine.apply(AutoLockEvent::Inactive, 1, true, false);
    machine.arm_hidden_if_inactive();
    assert!(machine.apply(AutoLockEvent::Admission, 1, true, false).lock);
}

#[test]
fn external_inactivity_before_hidden_publish_arms_original_15s_deadline() {
    for expired in [false, true] {
        let mut machine = configured(60);
        machine.observe_hidden(AutoLockEvent::Inactive, 1_000, false, false);
        machine.apply(AutoLockEvent::Inactive, 1_000, true, false);
        assert_eq!(machine.grace_ms(1_000), None);
        machine.arm_hidden_if_inactive();
        assert_eq!(machine.grace_ms(2_000), Some(14_000));
        let return_at = if expired { 16_000 } else { 15_999 };
        assert_eq!(
            machine
                .apply(AutoLockEvent::Active, return_at, true, false)
                .lock,
            expired
        );
    }
}
