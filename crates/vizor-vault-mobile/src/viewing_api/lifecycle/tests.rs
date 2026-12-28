use super::{
    super::{
        camera_permission::{
            LIFECYCLE_PERMISSION_REQUEST, SCAN_SIGNAL_PERMISSION_CHANGED,
            VAULT_CAMERA_OS_NOT_DETERMINED, vault_permission_snapshot,
        },
        private_work::*,
        session::{
            test_commands::*,
            tests::{open_hidden, payload},
            *,
        },
    },
    *,
};

const FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
const REFRESHED: u32 = LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_REFRESH_COVER;
const BUDGET: u64 = 120_000;

fn user_lock_at(now: u64, facts: u32) -> VaultLifecycleResult {
    vault_lifecycle_event(LIFECYCLE_USER_LOCK, now, facts, 0)
}

fn drain_at(now: u64) -> VaultLifecycleResult {
    vault_lifecycle_event(LIFECYCLE_DRAIN, now, 0, 0)
}

fn wake_at(now: u64, ticket: u64) -> VaultLifecycleResult {
    vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, ticket)
}

fn drains(result: &VaultLifecycleResult) -> bool {
    result.flags & LIFECYCLE_FLAG_DRAIN != 0
}

fn lock_fence() -> bool {
    owner()
        .lock()
        .unwrap()
        .lifecycle
        .session_control
        .lock_pending()
}

/// A short admission keeps every Lock step waiting until it ends.
fn hold_locks() -> u64 {
    let permit = session_command(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(permit.status, VaultNativeStatus::Ok);
    permit.ticket
}

fn release_locks(permit: u64) {
    assert_eq!(
        session_command(SESSION_ADMISSION_END, 0, permit).status,
        VaultNativeStatus::Ok
    );
}

/// Runs the drains and wakes native would, then returns the answering wake.
fn settle_at(now: u64, ticket: u64) -> VaultLifecycleResult {
    for _ in 0..8 {
        drain_at(now);
        let wake = wake_at(now, ticket);
        if wake.reply != 0 || ticket == 0 && wake.effects != 0 {
            return wake;
        }
    }
    panic!("the request never settled");
}

/// One lifecycle report as the earlier rules describe it.
#[derive(Debug)]
pub(crate) struct AutoLockReport {
    pub(crate) status: VaultNativeStatus,
    pub(crate) lock: u32,
    pub(crate) admitted: u32,
    pub(crate) timer_ms: u64,
}

pub(crate) fn auto_lock_event(event: u32, now: u64, safe: u32, delay: u32) -> AutoLockReport {
    let facts = if safe == 1 { VAULT_FACT_DEVICE_SAFE } else { 0 };
    if event == LIFECYCLE_BACKGROUND {
        crate::viewing_api::set_auto_lock_delay_seconds(if matches!(delay, 0 | 30 | 60) {
            delay
        } else {
            0
        });
    }
    let result = vault_lifecycle_event(event, now, facts, 0);
    AutoLockReport {
        status: result.status,
        lock: (result.effects & LOCK_EFFECTS == LOCK_EFFECTS).into(),
        admitted: (result.flags & LIFECYCLE_FLAG_ADMITTED != 0).into(),
        timer_ms: result.wake_ms,
    }
}

#[test]
fn c_abi_rejects_unknown_input_and_fails_closed() {
    let _global = crate::global_c_abi_test_guard();
    auto_lock_event(LIFECYCLE_ACTIVE, 0, 1, 0);
    let refused = [
        auto_lock_event(0, 0, 1, 0),
        auto_lock_event(u32::MAX, 0, 1, 0),
    ];
    for (index, result) in refused.iter().enumerate() {
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
        assert_eq!(result.admitted, 0);
        assert_eq!(result.lock, u32::from(index == 0), "one Lock per failure");
    }

    let started = auto_lock_event(LIFECYCLE_BACKGROUND, 1_000, 1, 30);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!((started.lock, started.admitted), (0, 0));
    assert_eq!(started.timer_ms, 30_000);
    let fired = auto_lock_event(LIFECYCLE_WAKE, 31_000, 1, 0);
    assert_eq!((fired.status, fired.lock), (VaultNativeStatus::Ok, 1));
    let active = auto_lock_event(LIFECYCLE_ACTIVE, 31_001, 1, 0);
    assert_eq!(
        (active.lock, active.admitted),
        (0, 0),
        "its Lock still runs"
    );
    let invalid = auto_lock_event(0, 0, 1, 0);
    assert_eq!(invalid.lock, 1, "a working report re-arms the failure Lock");
}

#[test]
fn a_saturating_native_clock_is_rejected_without_poisoning_the_owner_clock() {
    let _global = crate::global_c_abi_test_guard();
    auto_lock_event(LIFECYCLE_ACTIVE, 0, 1, 0);
    let refused = vault_lifecycle_event(
        LIFECYCLE_BACKGROUND,
        u64::MAX - 1,
        VAULT_FACT_DEVICE_SAFE,
        30,
    );
    assert_eq!(refused.status, VaultNativeStatus::InvalidInput);
    let started = auto_lock_event(LIFECYCLE_BACKGROUND, 1_000, 1, 30);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.timer_ms, 30_000);
    let active = auto_lock_event(LIFECYCLE_ACTIVE, 1_001, 1, 0);
    assert_eq!(active.status, VaultNativeStatus::Ok);
}

#[test]
fn setup_validates_native_reports_before_counting_elapsed_time() {
    let _global = crate::global_c_abi_test_guard();
    let suspend = |now| vault_lifecycle_event(setup_flow::LIFECYCLE_SETUP_SUSPEND, now, FRONT, 1);
    let last = u64::MAX - crate::SESSION_TIMEOUT.as_millis() as u64;
    assert_eq!(suspend(last).reply, setup_flow::VAULT_SETUP_OUTCOME_ABSENT);
    std::thread::sleep(std::time::Duration::from_millis(5));
    // The running clock can now exceed the bound on raw native reports.
    assert_eq!(suspend(0).reply, setup_flow::VAULT_SETUP_OUTCOME_ABSENT);
    let rejected = suspend(u64::MAX);
    assert_eq!(rejected.status, VaultNativeStatus::InvalidInput);
    assert_eq!(
        rejected.reply,
        setup_flow::VAULT_SETUP_OUTCOME_INVALID_REQUEST
    );
    assert_eq!(owner().lock().unwrap().scans.round.reported_ms(), last);
}

#[test]
fn overflowing_acknowledgements_and_grant_reads_leave_the_clock_unchanged() {
    let _global = crate::global_c_abi_test_guard();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, 100, FRONT, 0);
    let mut grant = [0u8; 32];
    // SAFETY: The output is writable for 32 bytes for the entire call.
    let status = unsafe { crate::vault_credential_take_grant(1, grant.as_mut_ptr(), u64::MAX) };
    assert_eq!(status, VaultNativeStatus::InvalidInput);
    for result in [
        crate::vault_credential_ack_action(1, 1, u64::MAX),
        crate::vault_settings_ack_action(1, 1, u64::MAX),
        crate::vault_presentation_write_ack_action(1, 1, u64::MAX),
        crate::vault_addition_ack(1, 1, u64::MAX),
    ] {
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
    }
    assert_eq!(owner().lock().unwrap().scans.round.reported_ms(), 100);
}

#[test]
fn backward_reports_never_rearm_grace_or_admit_after_expiry() {
    let _global = crate::global_c_abi_test_guard();
    let t = 1_000;
    let start = auto_lock_event(LIFECYCLE_BACKGROUND, t, 1, 60);
    assert_eq!(start.timer_ms, 60_000);
    assert_eq!(wake_at(t + 30_000, 0).wake_ms, 30_000);
    assert_eq!(wake_at(t, 0).wake_ms, 30_000);
    // SETTLE reports time without making an auto-lock decision. Returning
    // with an older timestamp must still consume the expired grace.
    let settled = vault_lifecycle_event(LIFECYCLE_SETTLE, t + 60_000, FRONT, 0);
    assert_eq!(settled.status, VaultNativeStatus::Ok);
    let active = auto_lock_event(LIFECYCLE_ACTIVE, t, 1, 0);
    assert_eq!((active.lock, active.admitted), (1, 0));
    assert!(lock_fence());
}

#[test]
fn expiry_fences_work_before_native_delivery_and_only_the_receipt_reopens_it() {
    let _global = crate::global_c_abi_test_guard();
    let started = auto_lock_event(LIFECYCLE_BACKGROUND, 1_000, 1, 30);
    assert_eq!(started.timer_ms, 30_000);
    assert_eq!(auto_lock_event(LIFECYCLE_ACTIVE, 31_000, 1, 0).lock, 1);
    // Android reports Active at both start and resume. Neither the second
    // event nor an admission check may clear the first event's fence, ask for
    // another Lock or admit work.
    for event in [LIFECYCLE_ACTIVE, LIFECYCLE_ADMISSION] {
        let repeated = auto_lock_event(event, 31_001, 1, 0);
        assert_eq!((repeated.lock, repeated.admitted), (0, 0));
        assert!(
            owner()
                .lock()
                .unwrap()
                .lifecycle
                .session_control
                .lock_pending()
        );
        assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
        assert_eq!(
            session_command(SESSION_ADMISSION_BEGIN, 31_001, 0).status,
            VaultNativeStatus::Pending
        );
    }
    let claim = session_command(SESSION_LOCK_CLAIM, 31_002, 0);
    assert_eq!(claim.status, VaultNativeStatus::Ok);
    assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
    for _ in 0..4 {
        let step = session_command(SESSION_LOCK_STEP, 31_003, claim.ticket);
        if step.status == VaultNativeStatus::Ok {
            break;
        }
        assert_eq!(step.status, VaultNativeStatus::Pending);
    }
    assert_eq!(
        session_command(SESSION_LOCK_RECEIPT, 31_004, claim.ticket).status,
        VaultNativeStatus::Ok
    );
    let reopened = auto_lock_event(LIFECYCLE_ADMISSION, 31_005, 1, 0);
    assert_eq!((reopened.lock, reopened.admitted), (0, 1));
    let fresh = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_ne!(fresh, 0);
    assert_eq!(vault_work_end(fresh), VaultNativeStatus::Ok);
}

/// Replaces the deleted iOS driver test that checked IOSLifecycleGate after a
/// sleep jump: its ticket calls ADMISSION, which must stay refused until the
/// Lock drains and a fresh safe admission follows.
#[test]
fn sleep_jump_on_resume_fences_admission_until_lock_drain_and_next_admission() {
    let _global = crate::global_c_abi_test_guard();
    auto_lock_event(LIFECYCLE_ACTIVE, 100_000, 1, 0);
    let started = auto_lock_event(LIFECYCLE_BACKGROUND, 100_000, 1, 60);
    assert_eq!(started.timer_ms, 60_000);
    let jumped = auto_lock_event(LIFECYCLE_ACTIVE, 10_000_000, 1, 0);
    assert_eq!((jumped.lock, jumped.admitted), (1, 0));
    assert!(lock_fence());
    for event in [LIFECYCLE_ADMISSION, LIFECYCLE_ACTIVE] {
        let gate = auto_lock_event(event, 10_000_001, 1, 0);
        assert_eq!((gate.lock, gate.admitted), (0, 0), "{event}");
        assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
        assert_eq!(
            vault_admission(VAULT_ADMIT_OWNED, VAULT_FACT_FOREGROUND),
            VAULT_ADMISSION_INACTIVE
        );
    }
    let claim = session_command(SESSION_LOCK_CLAIM, 10_000_002, 0);
    assert_eq!(claim.status, VaultNativeStatus::Ok);
    while session_command(SESSION_LOCK_STEP, 10_000_003, claim.ticket).status
        == VaultNativeStatus::Pending
    {}
    assert_eq!(
        session_command(SESSION_LOCK_RECEIPT, 10_000_004, claim.ticket).status,
        VaultNativeStatus::Ok
    );
    assert!(!lock_fence());
    let reopened = auto_lock_event(LIFECYCLE_ADMISSION, 10_000_005, 1, 0);
    assert_eq!((reopened.lock, reopened.admitted), (0, 1));
    let fresh = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_ne!(fresh, 0);
    assert_eq!(vault_work_end(fresh), VaultNativeStatus::Ok);
}

/// Replaces the deleted iOS driver test for temporary inactivity: no grace
/// deadline starts, and a later safe foreground admission needs no Lock.
#[test]
fn temporary_inactivity_keeps_gate_admission_and_starts_no_grace_timer() {
    let _global = crate::global_c_abi_test_guard();
    auto_lock_event(LIFECYCLE_ACTIVE, 100_000, 1, 0);
    let paused = auto_lock_event(LIFECYCLE_INACTIVE, 100_000, 1, 0);
    assert_eq!((paused.lock, paused.timer_ms), (0, 0));
    let resumed = auto_lock_event(LIFECYCLE_ACTIVE, 3_700_000, 1, 0);
    assert_eq!(
        (resumed.lock, resumed.admitted, resumed.timer_ms),
        (0, 1, 0)
    );
    assert!(!lock_fence());
    let gate = auto_lock_event(LIFECYCLE_ADMISSION, 3_700_001, 1, 0);
    assert_eq!((gate.lock, gate.admitted), (0, 1));
    let fresh = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_ne!(fresh, 0);
    assert_eq!(vault_work_end(fresh), VaultNativeStatus::Ok);
}

/// Replaces the deleted iOS driver test for credential work in grace:
/// background retires credential work immediately without a selection Lock.
#[test]
fn background_grace_retires_credential_work_without_locking_selection() {
    let _global = crate::global_c_abi_test_guard();
    let credential = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(credential, 0);
    let left = background_event(1_000, FRONT, 30);
    assert!(left.wake_ms > 0 && left.wake_ms <= 30_000);
    assert_eq!(
        left.effects & (LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_PUBLISH),
        0
    );
    assert_ne!(left.effects & LIFECYCLE_EFFECT_RETIRE, 0);
    assert_eq!(
        vault_work_retirement(credential),
        VAULT_WORK_RETIRE_BACKGROUND
    );
    assert!(!lock_fence());
    let duplicate = background_event(1_001, FRONT, 30);
    assert_eq!(duplicate.effects, 0);
    assert_eq!(vault_work_end(credential), VaultNativeStatus::Ok);
    let back = auto_lock_event(LIFECYCLE_ACTIVE, 2_000, 1, 0);
    assert_eq!((back.lock, back.admitted), (0, 1));
    assert!(!lock_fence());
}

#[test]
fn a_completed_user_lock_never_hides_the_next_auto_lock_request() {
    let _global = crate::global_c_abi_test_guard();
    auto_lock_event(LIFECYCLE_ACTIVE, 0, 1, 0);
    let user = session_command(SESSION_LOCK_CLAIM, 1, 0);
    assert_eq!(user.status, VaultNativeStatus::Ok);
    // Joining the user's running Lock asks native for nothing.
    assert_eq!(auto_lock_event(LIFECYCLE_LOCK_NOW, 2, 1, 0).lock, 0);
    while session_command(SESSION_LOCK_STEP, 3, user.ticket).status == VaultNativeStatus::Pending {}
    assert_eq!(
        session_command(SESSION_LOCK_RECEIPT, 4, user.ticket).status,
        VaultNativeStatus::Ok
    );
    // Native clears the user Lock's retry policy on exactly this request.
    let next = auto_lock_event(LIFECYCLE_LOCK_NOW, 5, 1, 0);
    assert_eq!((next.lock, next.admitted), (1, 0));
    assert!(
        owner()
            .lock()
            .unwrap()
            .lifecycle
            .session_control
            .lock_pending()
    );
}

#[test]
fn public_header_matches_the_result_layout() {
    let compact = include_str!("../../../include/vault_mobile.h")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    for declaration in [
        "typedef struct VaultLifecycleResult { uint32_t status; uint32_t effects; /* VAULT_LIFECYCLE_EFFECT_* */ uint32_t dirty_owners; uint32_t reply;",
        "uint64_t ticket; /* a USER_LOCK, CLOSE_HIDDEN or SETTLE that waits; else 0 */ uint64_t wake_ms;",
        "VaultLifecycleResult vault_lifecycle_event(uint32_t event, uint64_t now_ms, uint32_t facts, uint64_t arg);",
    ] {
        assert!(compact.contains(declaration), "{declaration}");
    }
    assert_eq!(std::mem::size_of::<VaultLifecycleResult>(), 40);
}

fn fixed_no_slot(event: u32, now: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    crate::reset_process_owner_for_test();
    vault_lifecycle_event(event, now, facts, arg)
}

#[test]
fn fixed_expected_no_slot_results() {
    let _global = crate::global_c_abi_test_guard();
    assert_eq!(
        fixed_no_slot(LIFECYCLE_ACTIVE, 1_000, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: LIFECYCLE_EFFECT_IDLE_RESET,
            dirty_owners: 0,
            reply: 0,
            flags: LIFECYCLE_FLAG_ADMITTED,
            ticket: 0,
            wake_ms: 0,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_INACTIVE, 1_001, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: LIFECYCLE_EFFECT_IDLE_RESET | LIFECYCLE_EFFECT_STOP | LIFECYCLE_EFFECT_RETIRE,
            dirty_owners: 0,
            reply: 0,
            flags: LIFECYCLE_FLAG_ADMITTED,
            ticket: 0,
            wake_ms: 0,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_BACKGROUND, 1_002, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            dirty_owners: 0,
            effects: LIFECYCLE_EFFECT_HOLD
                | LIFECYCLE_EFFECT_PUBLISH
                | LIFECYCLE_EFFECT_STOP
                | LIFECYCLE_EFFECT_RETIRE
                | LIFECYCLE_EFFECT_COVER,
            reply: 0,
            flags: LIFECYCLE_FLAG_DRAIN,
            ticket: 0,
            wake_ms: 50,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_WAKE, 1_003, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: 0,
            dirty_owners: 0,
            reply: 0,
            flags: LIFECYCLE_FLAG_ADMITTED,
            ticket: 0,
            wake_ms: 0,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_LOCK_NOW, 1_004, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: LIFECYCLE_EFFECT_PUBLISH | LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_COVER,
            dirty_owners: 0,
            reply: 0,
            flags: LIFECYCLE_FLAG_DRAIN,
            ticket: 0,
            wake_ms: 120_000,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_USER_LOCK, 1_005, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_COVER,
            dirty_owners: 0,
            reply: 0,
            flags: LIFECYCLE_FLAG_DRAIN,
            ticket: 1,
            wake_ms: 120_000,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_DETACHED, 1_006, FRONT, 0),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: LIFECYCLE_EFFECT_END_OWNERS,
            dirty_owners: 0,
            reply: 0,
            flags: 0,
            ticket: 0,
            wake_ms: 0,
        }
    );
    assert_eq!(
        fixed_no_slot(LIFECYCLE_DETACHED, 1_007, FRONT, 1),
        VaultLifecycleResult {
            status: VaultNativeStatus::Ok,
            effects: LIFECYCLE_EFFECT_END_OWNERS | LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_STOP,
            dirty_owners: 0,
            reply: 0,
            flags: 0,
            ticket: 0,
            wake_ms: 0,
        }
    );
}

fn without_camera_follow(event: u32, now: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    let mut post = PostLockActions::default();
    let Ok(mut owner) = transition_lock() else {
        let mut result = VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
        if result.effects != 0 {
            result.merge_scan(
                address_flow::CLOSE_EFFECTS
                    | address_flow::SCAN_SIGNAL_FLOW_CHANGED
                    | super::super::unified_flow::LIFECYCLE_EFFECT_UNIFIED_COVER
                    | super::super::unified_flow::LIFECYCLE_EFFECT_UNIFIED_RETIRE
                    | super::super::unified_flow::SCAN_SIGNAL_UNIFIED_CHANGED,
            );
        }
        return result;
    };
    let mut result = lifecycle_event(&mut owner, &mut post, event, now, facts, arg);
    address_flow::follow_locked(&mut owner, &mut post, now, &mut result);
    camera_permission::follow_locked(&mut owner, event, &mut result);
    crate::viewing_api::unified_flow::follow_locked(&mut owner, now, &mut result);
    drop(owner);
    post.run(now, &mut result);
    if result.status != VaultNativeStatus::Ok
        && matches!(event, LIFECYCLE_ACTIVE..=LIFECYCLE_LOCK_NOW)
    {
        result.effects |= LEAVE_EFFECTS;
    }
    result
}

fn poison_viewing_owner() {
    let _ = std::thread::spawn(|| {
        let _held = owner().lock().unwrap();
        panic!("synthetic poison");
    })
    .join();
}

#[test]
fn no_slot_entries_keep_todays_results_healthy_and_poisoned() {
    let _global = crate::global_c_abi_test_guard();
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0).status,
        VaultNativeStatus::Ok
    );

    let address_event = address_flow::LIFECYCLE_SCAN_CANCEL;
    assert_eq!(
        vault_lifecycle_event(address_event, 50, FRONT, 999),
        address_flow::event(address_event, 50, FRONT, 999)
    );
    let unified_event = crate::viewing_api::unified_flow::LIFECYCLE_UNIFIED_CANCEL;
    assert_eq!(
        vault_lifecycle_event(unified_event, 50, FRONT, 999),
        crate::viewing_api::unified_flow::event(unified_event, 50, FRONT, 999)
    );
    let permission_event = camera_permission::LIFECYCLE_PERMISSION_GRANTED;
    assert_eq!(
        vault_lifecycle_event(permission_event, 50, FRONT, 999),
        camera_permission::event(permission_event, 50, FRONT, 999)
    );
    // SAFETY: A null pointer with zero length is never read.
    let fragment = unsafe { crate::vault_flow_fragment(0, std::ptr::null(), 0) };
    let mut no_frame = VaultLifecycleResult::new(0, 0);
    no_frame.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED;
    assert_eq!(fragment, no_frame);
    let mut report = VaultLifecycleResult::new(0, 0);
    report.status = VaultNativeStatus::InvalidHandle;
    assert_eq!(crate::vault_unified_report(999, 1, 0, 0), report);
    let mut selected = VaultLifecycleResult::new(0, 0);
    selected.status = VaultNativeStatus::InvalidInput;
    let empty: [u8; 0] = [];
    // SAFETY: Empty slices with zero lengths are never read.
    assert_eq!(
        unsafe { crate::vault_flow_selected_event(999, empty.as_ptr(), 0, empty.as_ptr(), 0, 0) },
        selected
    );
    super::FAILED_REPORT_LOCK.store(false, std::sync::atomic::Ordering::SeqCst);
    let lifecycle = without_camera_follow(LIFECYCLE_SETTLE, 60, FRONT, 0);
    super::FAILED_REPORT_LOCK.store(false, std::sync::atomic::Ordering::SeqCst);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_SETTLE, 60, FRONT, 0),
        lifecycle
    );

    poison_viewing_owner();
    assert_eq!(
        vault_lifecycle_event(address_event, 50, FRONT, 999),
        address_flow::event(address_event, 50, FRONT, 999)
    );
    assert_eq!(
        vault_lifecycle_event(unified_event, 50, FRONT, 999),
        crate::viewing_api::unified_flow::event(unified_event, 50, FRONT, 999)
    );
    assert_eq!(
        vault_lifecycle_event(permission_event, 50, FRONT, 999),
        camera_permission::event(permission_event, 50, FRONT, 999)
    );
    // SAFETY: A null pointer with zero length is never read.
    let mut no_frame = VaultLifecycleResult::new(0, 0);
    no_frame.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED;
    assert_eq!(
        unsafe { crate::vault_flow_fragment(0, std::ptr::null(), 0) },
        no_frame
    );
    let mut report = VaultLifecycleResult::new(0, 0);
    report.status = VaultNativeStatus::Internal;
    report.dirty_owners = VAULT_DIRTY_UNIFIED_FLOW;
    assert_eq!(crate::vault_unified_report(999, 1, 0, 0), report);
    let mut selected = VaultLifecycleResult::new(0, 0);
    selected.status = VaultNativeStatus::InvalidInput;
    // SAFETY: Empty slices with zero lengths are never read.
    assert_eq!(
        unsafe { crate::vault_flow_selected_event(999, empty.as_ptr(), 0, empty.as_ptr(), 0, 0) },
        selected
    );
    super::FAILED_REPORT_LOCK.store(false, std::sync::atomic::Ordering::SeqCst);
    let lifecycle = without_camera_follow(LIFECYCLE_SETTLE, 60, FRONT, 0);
    super::FAILED_REPORT_LOCK.store(false, std::sync::atomic::Ordering::SeqCst);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_SETTLE, 60, FRONT, 0),
        lifecycle
    );
}

#[test]
fn poisoned_custody_admits_nothing_and_requests_one_lock() {
    let _global = crate::global_c_abi_test_guard();
    auto_lock_event(LIFECYCLE_ACTIVE, 0, 1, 0);
    let panic = catch_unwind(|| {
        let _owner = owner().lock().unwrap();
        panic!("poison the viewing owner for this test");
    });
    assert!(panic.is_err());
    for (event, lock) in [
        (LIFECYCLE_ACTIVE, 1),
        (LIFECYCLE_INACTIVE, 0),
        (LIFECYCLE_ADMISSION, 0),
    ] {
        let result = auto_lock_event(event, 0, 1, 0);
        assert_eq!(result.status, VaultNativeStatus::Internal);
        assert_eq!((result.lock, result.admitted), (lock, 0));
    }
}

#[test]
fn a_user_lock_answers_after_the_drain_and_the_exact_cleanup_it_joined() {
    let _global = crate::global_c_abi_test_guard();
    let work = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    let lock = user_lock_at(0, FRONT);
    assert_ne!(lock.ticket, 0);
    assert_eq!(
        (lock.effects, lock.reply, drains(&lock)),
        (LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE, 0, true)
    );
    assert_eq!(vault_work_retirement(work), VAULT_WORK_RETIRE_LOCK);
    // Early and repeated wakes answer nothing and queue no second step.
    for _ in 0..2 {
        let early = wake_at(0, lock.ticket);
        assert_eq!((early.reply, early.effects, drains(&early)), (0, 0, false));
    }
    while lock_fence() {
        assert_ne!(drain_at(1).wake_ms, 0);
    }
    let owed = wake_at(1, lock.ticket);
    assert_eq!((owed.reply, owed.effects), (0, 0), "cleanup is still owed");
    assert_ne!(owed.wake_ms, 0);
    assert_eq!(vault_work_end(work), VaultNativeStatus::Ok);
    let answer = wake_at(2, lock.ticket);
    assert_eq!(
        (answer.reply, answer.effects),
        (LIFECYCLE_REPLY_LOCKED, REFRESHED)
    );
    // The answer can be read again, and its effects run once.
    let again = wake_at(3, lock.ticket);
    assert_eq!(
        (again.reply, again.effects, again.wake_ms, drains(&again)),
        (LIFECYCLE_REPLY_LOCKED, 0, 0, false)
    );
}

#[test]
fn cleanup_owed_at_the_deadline_is_a_sticky_storage_failure() {
    let _global = crate::global_c_abi_test_guard();
    assert_ne!(vault_work_begin(VAULT_WORK_SECRET_REVEAL), 0);
    let lock = user_lock_at(0, FRONT);
    while lock_fence() {
        drain_at(1);
    }
    assert_eq!(wake_at(BUDGET - 1, lock.ticket).reply, 0);
    let answer = wake_at(BUDGET, lock.ticket);
    assert_eq!(
        (answer.reply, answer.effects),
        (LIFECYCLE_REPLY_STORAGE, LIFECYCLE_EFFECT_LOCK_FAILED)
    );
    assert_eq!(vault_work_faults(), 1 << VAULT_WORK_SECRET_REVEAL);
    let retry = user_lock_at(BUDGET + 1, FRONT);
    assert_eq!(
        settle_at(BUDGET + 1, retry.ticket).reply,
        LIFECYCLE_REPLY_STORAGE,
        "a later drain cannot attest the lost cleanup"
    );
}

#[test]
fn a_reported_cleanup_fault_never_answers_locked() {
    let _global = crate::global_c_abi_test_guard();
    let lock = user_lock_at(0, FRONT);
    while lock_fence() {
        drain_at(1);
    }
    let answer = vault_lifecycle_event(
        LIFECYCLE_WAKE,
        1,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        lock.ticket,
    );
    assert_eq!(answer.reply, LIFECYCLE_REPLY_STORAGE);
    assert_eq!(answer.effects, LIFECYCLE_EFFECT_LOCK_FAILED);
}

#[test]
fn a_failed_user_lock_waits_for_another_deliberate_request() {
    let _global = crate::global_c_abi_test_guard();
    let permit = hold_locks();
    let lock = user_lock_at(0, FRONT);
    drain_at(0);
    assert_eq!(wake_at(1, lock.ticket).reply, 0);
    let answer = settle_at(BUDGET, lock.ticket);
    assert_eq!(
        (answer.reply, answer.effects),
        (LIFECYCLE_REPLY_BUSY, LIFECYCLE_EFFECT_LOCK_FAILED)
    );
    release_locks(permit);
    assert!(lock_fence());
    // Neither a wake nor a foreground return retries it.
    for event in [LIFECYCLE_WAKE, LIFECYCLE_INACTIVE, LIFECYCLE_ACTIVE] {
        assert!(!drains(&vault_lifecycle_event(event, BUDGET + 1, FRONT, 0)));
    }
    let retry = user_lock_at(BUDGET + 2, FRONT);
    assert_ne!(retry.ticket, lock.ticket);
    assert_eq!(
        settle_at(BUDGET + 2, retry.ticket).reply,
        LIFECYCLE_REPLY_LOCKED
    );
    assert!(!lock_fence());
}

#[test]
fn the_deadline_answers_even_when_the_worker_never_runs() {
    let _global = crate::global_c_abi_test_guard();
    let lock = user_lock_at(0, FRONT);
    assert_eq!(lock.wake_ms, BUDGET, "only the deadline can answer earlier");
    let answer = wake_at(BUDGET, lock.ticket);
    assert_eq!(answer.reply, LIFECYCLE_REPLY_BUSY);
    assert!(lock_fence(), "the fence stays");
    // The late step belongs to no attempt and must not reopen anything.
    drain_at(BUDGET + 1);
    assert!(lock_fence());
    let retry = user_lock_at(BUDGET + 2, FRONT);
    assert_eq!(
        settle_at(BUDGET + 2, retry.ticket).reply,
        LIFECYCLE_REPLY_LOCKED
    );
}

#[test]
fn one_foreground_return_retries_a_lifecycle_lock_that_timed_out() {
    for returns in [true, false] {
        let _global = crate::global_c_abi_test_guard();
        let permit = hold_locks();
        assert!(drains(&vault_lifecycle_event(
            LIFECYCLE_LOCK_NOW,
            0,
            FRONT,
            0
        )));
        drain_at(0);
        for _ in 0..2 {
            vault_lifecycle_event(LIFECYCLE_ACTIVE, 1, FRONT, 0);
        }
        if !returns {
            vault_lifecycle_event(LIFECYCLE_INACTIVE, 2, FRONT, 0);
        }
        drain_at(BUDGET);
        let failed = wake_at(BUDGET, 0);
        assert_eq!(failed.effects, LIFECYCLE_EFFECT_LOCK_FAILED);
        assert_eq!(drains(&failed), returns, "inactivity discards the retry");
        if returns {
            // The retry is one attempt. Its own failure asks for no third.
            drain_at(BUDGET);
            drain_at(2 * BUDGET);
            let again = wake_at(2 * BUDGET, 0);
            assert_eq!(again.effects, LIFECYCLE_EFFECT_LOCK_FAILED);
            assert!(!drains(&again));
        }
        release_locks(permit);
        // With nothing running, a later safe return starts the retry itself.
        let back = vault_lifecycle_event(LIFECYCLE_ACTIVE, 2 * BUDGET + 1, FRONT, 0);
        assert!(drains(&back));
        assert_eq!(settle_at(2 * BUDGET + 1, 0).effects, REFRESHED);
        assert!(!lock_fence());
    }
}

#[test]
fn a_user_lock_joins_a_running_lifecycle_lock_and_takes_over_its_retry() {
    let _global = crate::global_c_abi_test_guard();
    let permit = hold_locks();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    drain_at(0);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1, FRONT, 0);
    let lock = user_lock_at(2, FRONT);
    let joined = user_lock_at(3, FRONT);
    assert_eq!(lock.ticket, joined.ticket, "one attempt answers both");
    drain_at(BUDGET);
    let answer = wake_at(BUDGET, lock.ticket);
    assert_eq!(answer.reply, LIFECYCLE_REPLY_BUSY);
    assert!(!drains(&answer), "the user owns the retry now");
    release_locks(permit);
}

#[test]
fn a_user_lock_replaces_an_attempt_that_newer_work_followed() {
    let _global = crate::global_c_abi_test_guard();
    let first = user_lock_at(0, FRONT);
    while lock_fence() {
        drain_at(0);
    }
    let work = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    assert_ne!(work, 0);
    let second = user_lock_at(1, FRONT);
    assert_ne!(first.ticket, second.ticket);
    assert_eq!(vault_work_retirement(work), VAULT_WORK_RETIRE_LOCK);
    assert_eq!(
        wake_at(1, first.ticket).reply,
        LIFECYCLE_REPLY_INTERRUPTED,
        "the older caller does not wait for the newer work"
    );
    assert_eq!(vault_work_end(work), VaultNativeStatus::Ok);
    assert_eq!(settle_at(1, second.ticket).reply, LIFECYCLE_REPLY_LOCKED);
}

#[test]
fn a_new_wallet_after_the_drain_interrupts_the_late_answer() {
    let _global = crate::global_c_abi_test_guard();
    let lock = user_lock_at(0, FRONT);
    while lock_fence() {
        drain_at(0);
    }
    crate::install_viewing_for_test(&payload());
    let late = wake_at(1, lock.ticket);
    assert_eq!(
        (late.reply, late.effects),
        (LIFECYCLE_REPLY_INTERRUPTED, 0),
        "a late answer never covers or refreshes the new wallet"
    );
}

#[test]
fn a_trusted_lock_between_steps_still_settles_the_lifecycle_lock() {
    let _global = crate::global_c_abi_test_guard();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    let trusted = session_command(SESSION_LOCK_CLAIM, 0, 0);
    assert_eq!(trusted.status, VaultNativeStatus::Ok);
    assert_eq!(user_lock_at(0, FRONT).reply, LIFECYCLE_REPLY_BUSY);
    // The worker step finds the executor taken and looks again later.
    assert_eq!(drain_at(0).effects, 0);
    assert!(drains(&wake_at(0, 0)));
    while lock_fence() {
        session_command(SESSION_LOCK_STEP, 1, trusted.ticket);
    }
    let revision = session_command(SESSION_STATE, 1, 0).wallet_epoch;
    drain_at(2);
    let settled = wake_at(2, 0);
    assert_eq!((settled.effects, settled.wake_ms), (REFRESHED, 0));
    assert_eq!(
        session_command(SESSION_STATE, 2, 0).wallet_epoch,
        revision,
        "no second Lock retires what was opened since"
    );
}

#[test]
fn each_unjoinable_owner_refuses_a_user_lock() {
    let _global = crate::global_c_abi_test_guard();
    for facts in [
        VAULT_FACT_EXCLUSIVE,
        VAULT_FACT_UNREGISTERED,
        VAULT_FACT_ROOT,
        VAULT_FACT_OPERATION,
        VAULT_FACT_PRESENTATION,
    ] {
        for (extra, reply, effects) in [
            (0, LIFECYCLE_REPLY_BUSY, 0),
            (
                VAULT_FACT_CLEANUP_FAULT,
                LIFECYCLE_REPLY_STORAGE,
                LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE,
            ),
        ] {
            let refused = user_lock_at(0, FRONT | facts | extra);
            assert_eq!((refused.reply, refused.ticket), (reply, 0), "{facts}");
            assert_eq!((refused.effects, refused.flags), (effects, 0), "{facts}");
        }
        assert!(!lock_fence(), "a refusal fences nothing");
    }
    let away = user_lock_at(0, VAULT_FACT_DEVICE_SAFE | VAULT_FACT_CLEANUP_FAULT);
    assert_eq!(away.reply, LIFECYCLE_REPLY_BUSY);
    let scan = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_eq!(user_lock_at(0, FRONT).reply, LIFECYCLE_REPLY_BUSY);
    assert_eq!(vault_work_retirement(scan), 0);
    // The registered root owns the scan, so its cleanup can be joined.
    let lock = user_lock_at(0, FRONT | VAULT_FACT_ROOT | VAULT_FACT_ROOT_REGISTERED);
    assert_ne!(lock.ticket, 0);
    assert_eq!(vault_work_end(scan), VaultNativeStatus::Ok);
    assert_eq!(settle_at(0, lock.ticket).reply, LIFECYCLE_REPLY_LOCKED);
}

#[test]
fn a_painted_public_frame_stays_only_while_it_is_uncovered() {
    for (asked, settled, effects) in [
        (VAULT_FACT_UNCOVERED, VAULT_FACT_UNCOVERED, true),
        (VAULT_FACT_UNCOVERED, 0, false),
        (0, VAULT_FACT_UNCOVERED, false),
    ] {
        let _global = crate::global_c_abi_test_guard();
        let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 0, FRONT | asked, 1);
        assert_eq!(
            lock.effects & LIFECYCLE_EFFECT_COVER == 0,
            asked != 0,
            "only a visible painted frame needs no cover"
        );
        while lock_fence() {
            drain_at(0);
        }
        let answer = vault_lifecycle_event(LIFECYCLE_WAKE, 1, FRONT | settled, lock.ticket);
        assert_eq!(answer.reply, LIFECYCLE_REPLY_LOCKED);
        assert_eq!(
            answer.effects,
            if effects {
                LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_KEEP_FRAME
            } else {
                REFRESHED
            }
        );
    }
    let _global = crate::global_c_abi_test_guard();
    let work = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    let covered = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 0, FRONT | VAULT_FACT_UNCOVERED, 1);
    assert_ne!(covered.effects & LIFECYCLE_EFFECT_COVER, 0);
    assert_eq!(vault_work_end(work), VaultNativeStatus::Ok);
    settle_at(0, covered.ticket);
}

#[test]
fn a_hidden_close_answers_what_it_closed() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let none = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    assert!(!drains(&none));
    assert_eq!(none.wake_ms, 1, "the next wake already has the answer");
    assert_eq!(wake_at(0, none.ticket).reply, LIFECYCLE_REPLY_NOT_OPEN);

    open_hidden(&payload);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 1, FRONT, 0);
    assert!(drains(&close));
    let twice = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 1, FRONT, 0);
    assert_eq!((twice.ticket, drains(&twice)), (close.ticket, false));
    let answer = settle_at(1, close.ticket);
    assert_eq!((answer.reply, answer.effects), (LIFECYCLE_REPLY_CLOSED, 0));
    assert_eq!(vault_session_snapshot(0).hidden, 0);
    assert_eq!(
        vault_session_snapshot(0).selection,
        2,
        "the base stays open"
    );
}

#[test]
fn a_late_cancel_finds_its_context_already_owned_by_the_close_or_lock() {
    for lock in [false, true] {
        let _global = crate::global_c_abi_test_guard();
        crate::install_viewing_for_test(&payload());
        let pending = vault_passphrase_context_begin();
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        let asked = if lock {
            user_lock_at(0, FRONT)
        } else {
            vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0)
        };
        // Cancel after every step: before, while and after the context closes.
        for _ in 0..3 {
            drain_at(0);
            assert_eq!(
                vault_passphrase_context_cancel(pending.context.clone()),
                VaultNativeStatus::ViewingStale,
                "lock {lock}"
            );
            wake_at(0, asked.ticket);
        }
        assert_eq!(vault_session_snapshot(0).fault, 0);
        assert_eq!(vault_session_snapshot(0).hidden, 0);
    }
}

#[test]
fn a_lock_finishes_the_hidden_close_it_overtakes() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    let lock = user_lock_at(0, FRONT);
    assert_eq!(settle_at(0, lock.ticket).reply, LIFECYCLE_REPLY_LOCKED);
    assert!(matches!(
        wake_at(0, close.ticket).reply,
        LIFECYCLE_REPLY_CLOSED | LIFECYCLE_REPLY_INTERRUPTED
    ));
    assert_eq!(vault_session_snapshot(0).hidden, 0);
}

#[test]
fn a_hidden_close_past_its_deadline_fails_and_retires_the_owner() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    drain_at(BUDGET);
    assert_eq!(wake_at(BUDGET, close.ticket).reply, LIFECYCLE_REPLY_STORAGE);
    let state = vault_session_snapshot(0);
    assert_eq!(state.hidden, 0);
    assert_ne!(state.fault, 0);
    let refused = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, BUDGET, FRONT, 0);
    assert_eq!(
        (refused.ticket, refused.reply),
        (0, LIFECYCLE_REPLY_STORAGE)
    );
}

#[test]
fn one_wake_serves_the_grace_period_and_the_close_inside_it() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let away = background_event(0, FRONT, 30);
    assert_eq!(away.wake_ms, 15_000);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    assert!(close.wake_ms <= BUDGET);
    let answer = settle_at(5, close.ticket);
    assert_eq!(answer.reply, LIFECYCLE_REPLY_CLOSED);
    assert_eq!(answer.wake_ms, 14_995, "the one timer returns to grace");
    let expired = wake_at(15_000, 0);
    assert_eq!(expired.effects, LOCK_EFFECTS | LIFECYCLE_EFFECT_HOLD);
    assert!(drains(&expired));
    assert_eq!(
        settle_at(15_000, 0).effects,
        REFRESHED | LIFECYCLE_EFFECT_RELEASE
    );
}

#[test]
fn an_undelivered_result_gives_its_worker_step_to_the_next_event() {
    let _global = crate::global_c_abi_test_guard();
    assert!(drains(&user_lock_at(0, FRONT)));
    assert!(!drains(&wake_at(0, 0)));
    lifecycle_delivery_failed();
    assert!(drains(&wake_at(0, 0)));
}

#[test]
fn a_poisoned_owner_still_answers_every_waiting_caller() {
    let _global = crate::global_c_abi_test_guard();
    let lock = user_lock_at(0, FRONT);
    let panic = catch_unwind(|| {
        let _owner = owner().lock().unwrap();
        panic!("poison the viewing owner for this test");
    });
    assert!(panic.is_err());
    assert_ne!(drain_at(1).wake_ms, 0, "a wake follows the failed step");
    assert_eq!(wake_at(1, lock.ticket).reply, LIFECYCLE_REPLY_STORAGE);
    let refused = user_lock_at(2, FRONT);
    assert_eq!(
        (refused.ticket, refused.reply),
        (0, LIFECYCLE_REPLY_STORAGE)
    );
}

#[test]
fn a_later_lock_request_retries_a_failed_lifecycle_lock_without_a_host() {
    let _global = crate::global_c_abi_test_guard();
    let permit = hold_locks();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, 0, 0);
    drain_at(0);
    // Joining the running Lock queues nothing behind it.
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 1, 0, 0);
    drain_at(BUDGET);
    let failed = vault_lifecycle_event(LIFECYCLE_WAKE, BUDGET, 0, 0);
    assert_eq!(failed.effects, LIFECYCLE_EFFECT_LOCK_FAILED);
    assert!(!drains(&failed));
    release_locks(permit);
    // The last host is gone: no facts and no foreground, only the request.
    let asked = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, BUDGET + 1, 0, 0);
    assert_eq!((asked.effects, drains(&asked)), (LEAVE_EFFECTS, true));
    for _ in 0..4 {
        drain_at(BUDGET + 2);
        vault_lifecycle_event(LIFECYCLE_WAKE, BUDGET + 2, 0, 0);
    }
    assert!(!lock_fence());
}

const IDLE_LEAVE: u32 = LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_STOP;

fn effects_at(event: u32, now: u64, facts: u32, arg: u64) -> u32 {
    if event == LIFECYCLE_BACKGROUND {
        crate::viewing_api::set_auto_lock_delay_seconds(
            u32::try_from(arg)
                .ok()
                .filter(|delay| matches!(delay, 0 | 30 | 60))
                .unwrap_or(0),
        );
    }
    vault_lifecycle_event(
        event,
        now,
        facts,
        if event == LIFECYCLE_BACKGROUND {
            0
        } else {
            arg
        },
    )
    .effects
}

fn background_event(now: u64, facts: u32, delay: u64) -> VaultLifecycleResult {
    crate::viewing_api::set_auto_lock_delay_seconds(
        u32::try_from(delay)
            .ok()
            .filter(|delay| matches!(delay, 0 | 30 | 60))
            .unwrap_or(0),
    );
    vault_lifecycle_event(LIFECYCLE_BACKGROUND, now, facts, 0)
}

#[test]
fn temporary_inactivity_resets_only_a_session_nothing_owns() {
    let _global = crate::global_c_abi_test_guard();
    let idle = IDLE_LEAVE | LIFECYCLE_EFFECT_IDLE_RESET;
    let safe = VAULT_FACT_DEVICE_SAFE;
    assert_eq!(effects_at(LIFECYCLE_INACTIVE, 0, safe, 0), idle);
    assert_eq!(
        effects_at(LIFECYCLE_INACTIVE, 0, safe, 0),
        IDLE_LEAVE,
        "one inactive interval resets once"
    );
    // Each native owner alone keeps the session; none of them keeps itself.
    for owned in [
        VAULT_FACT_CLEANUP_FAULT,
        VAULT_FACT_ROOT,
        VAULT_FACT_OPERATION,
        VAULT_FACT_PRESENTATION,
    ] {
        effects_at(LIFECYCLE_ACTIVE, 0, safe, 0);
        let effects = effects_at(LIFECYCLE_INACTIVE, 0, safe | owned, 0);
        assert_eq!(effects, IDLE_LEAVE, "fact {owned}");
    }
    // The permission prompt caused this inactivity, so its request survives.
    effects_at(LIFECYCLE_ACTIVE, 0, safe, 0);
    let request = vault_lifecycle_event(
        LIFECYCLE_PERMISSION_REQUEST,
        0,
        safe | VAULT_FACT_FOREGROUND,
        VAULT_CAMERA_OS_NOT_DETERMINED,
    );
    assert_eq!(request.reply, 0);
    let snapshot = vault_permission_snapshot(0);
    let ticket = snapshot.ticket;
    assert_ne!(ticket, 0);
    vault_lifecycle_event(
        LIFECYCLE_EFFECTS_DONE,
        0,
        safe | VAULT_FACT_FOREGROUND,
        camera_permission::ack_arg(ticket, snapshot.phase),
    );
    let prompt = safe | VAULT_FACT_ROOT;
    assert_eq!(
        effects_at(LIFECYCLE_INACTIVE, 0, prompt, 0),
        LIFECYCLE_EFFECT_RETIRE
    );
    // A real background ends it and asks native to read the revoked snapshot.
    let left = background_event(1, prompt, 30);
    assert_eq!(
        left.effects & !(LIFECYCLE_EFFECT_HOLD | SCAN_SIGNAL_PERMISSION_CHANGED),
        IDLE_LEAVE
    );
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(
        vault_lifecycle_event(
            LIFECYCLE_EFFECTS_DONE,
            1,
            prompt,
            camera_permission::ack_arg(snapshot.ticket, snapshot.phase)
        )
        .status,
        VaultNativeStatus::Ok
    );
    // Background admits no root, so its reset waits for the return or a Lock.
    effects_at(LIFECYCLE_ACTIVE, 2, safe, 0);
    assert_eq!(
        effects_at(LIFECYCLE_BACKGROUND, 3, safe, 30) & !LIFECYCLE_EFFECT_HOLD,
        IDLE_LEAVE
    );
}

#[test]
fn live_work_keeps_its_operation_and_camera_until_background() {
    let _global = crate::global_c_abi_test_guard();
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    let facts = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_ROOT;
    assert_eq!(
        effects_at(LIFECYCLE_INACTIVE, 0, facts, 0),
        LIFECYCLE_EFFECT_RETIRE
    );
    let left = background_event(1, facts, 30);
    // The retired round still owes the exact stop of its camera.
    assert_eq!(
        left.effects,
        LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_STOP | LIFECYCLE_EFFECT_HOLD
    );
    assert_eq!(
        effects_at(LIFECYCLE_BACKGROUND, 2, facts, 30),
        0,
        "a duplicate OS callback repeats nothing"
    );
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
}

#[test]
fn inactivity_with_the_screen_off_locks_and_stops_everything() {
    let _global = crate::global_c_abi_test_guard();
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    let off = vault_lifecycle_event(LIFECYCLE_INACTIVE, 0, 0, 0);
    assert_eq!(off.effects, LOCK_EFFECTS | LEAVE_EFFECTS);
    assert!(drains(&off));
    assert_eq!(vault_work_retirement(round), VAULT_WORK_RETIRE_LOCK);
    // The broadcast that follows still stops what began meanwhile.
    assert_eq!(effects_at(LIFECYCLE_LOCK_NOW, 1, 0, 0), LEAVE_EFFECTS);
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
}

#[test]
fn a_lock_stops_native_owners_only_when_the_screen_is_gone() {
    let _global = crate::global_c_abi_test_guard();
    let stays = LOCK_EFFECTS;
    for (facts, arg, effects) in [
        (FRONT, 0, stays),
        (FRONT, 1, stays | LIFECYCLE_EFFECT_STOP),
        (VAULT_FACT_FOREGROUND, 0, stays | LIFECYCLE_EFFECT_STOP),
    ] {
        auto_lock_event(LIFECYCLE_ACTIVE, 0, 1, 0);
        assert_eq!(effects_at(LIFECYCLE_LOCK_NOW, 0, facts, arg), effects);
        settle_at(0, 0);
    }
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1, FRONT, 0);
    vault_lifecycle_event(LIFECYCLE_INACTIVE, 1, FRONT, 0);
    assert_ne!(
        effects_at(LIFECYCLE_LOCK_NOW, 2, FRONT, 0) & LIFECYCLE_EFFECT_STOP,
        0
    );
}

#[test]
fn a_foreground_return_resets_an_idle_session_once_it_is_admitted() {
    let _global = crate::global_c_abi_test_guard();
    background_event(0, FRONT, 30);
    // The host starts before it is on screen.
    assert_eq!(
        effects_at(LIFECYCLE_ACTIVE, 1, VAULT_FACT_DEVICE_SAFE, 0),
        0
    );
    assert_eq!(
        effects_at(LIFECYCLE_ACTIVE, 1, FRONT, 0),
        LIFECYCLE_EFFECT_IDLE_RESET
    );
    // A permission request returning from its prompt still holds the root.
    assert_eq!(
        effects_at(LIFECYCLE_ACTIVE, 1, FRONT | VAULT_FACT_ROOT, 0),
        0
    );
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_eq!(effects_at(LIFECYCLE_ACTIVE, 1, FRONT, 0), 0);
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
    // An expired grace locks instead.
    background_event(2, FRONT, 0);
    assert_eq!(
        effects_at(LIFECYCLE_ACTIVE, 3, FRONT, 0) & LIFECYCLE_EFFECT_IDLE_RESET,
        0
    );
}

#[test]
fn background_holds_the_process_only_while_something_is_owed() {
    let _global = crate::global_c_abi_test_guard();
    let hold = LIFECYCLE_EFFECT_HOLD | LIFECYCLE_EFFECT_RELEASE;
    // An idle grace period owes nothing, so its one timer is the deadline.
    let idle = background_event(0, FRONT, 30);
    assert_eq!((idle.effects & hold, idle.wake_ms), (0, 30_000));
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1, FRONT, 0);

    let reveal = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    let busy = background_event(2, FRONT, 30);
    assert_eq!(
        (busy.effects & hold, busy.wake_ms),
        (LIFECYCLE_EFFECT_HOLD, 50)
    );
    let wake = |now, facts| vault_lifecycle_event(LIFECYCLE_WAKE, now, facts, 0);
    assert_eq!((wake(52, FRONT).effects, wake(52, FRONT).wake_ms), (0, 50));
    assert_eq!(vault_work_end(reveal), VaultNativeStatus::Ok);
    // Native cleanup that holds no registration is owed too.
    assert_eq!(wake(102, FRONT | VAULT_FACT_OPERATION).effects, 0);
    let done = wake(152, FRONT);
    assert_eq!(
        (done.effects, done.wake_ms),
        (LIFECYCLE_EFFECT_RELEASE, 29_850)
    );
    assert_eq!(wake(202, FRONT).effects, 0, "released once");
}

#[test]
fn a_process_hold_ends_at_its_budget_or_on_return() {
    let _global = crate::global_c_abi_test_guard();
    let reveal = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
    background_event(0, FRONT, 60);
    assert_eq!(effects_at(LIFECYCLE_WAKE, 29_999, FRONT, 0), 0);
    let spent = vault_lifecycle_event(LIFECYCLE_WAKE, 30_000, FRONT, 0);
    assert_eq!(
        (spent.effects, spent.wake_ms),
        (LIFECYCLE_EFFECT_RELEASE, 30_000)
    );
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 30_001, FRONT, 0);
    background_event(30_002, FRONT, 60);
    assert_eq!(
        effects_at(LIFECYCLE_ACTIVE, 30_003, FRONT, 0),
        LIFECYCLE_EFFECT_RELEASE
    );
    assert_eq!(vault_work_end(reveal), VaultNativeStatus::Ok);
}

#[test]
fn an_immediate_background_lock_holds_the_process_until_it_drains() {
    let _global = crate::global_c_abi_test_guard();
    let left = background_event(0, FRONT, u64::MAX);
    assert_eq!(
        left.effects,
        LOCK_EFFECTS | LEAVE_EFFECTS | LIFECYCLE_EFFECT_HOLD
    );
    let settled = settle_at(1, 0);
    assert_eq!(settled.effects, REFRESHED | LIFECYCLE_EFFECT_RELEASE);
}

#[test]
fn hidden_deadline_runs_from_first_focus_loss_for_every_base_setting() {
    for delay in [0, 30, 60] {
        let _global = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        open_hidden(&payload);
        crate::viewing_api::set_auto_lock_delay_seconds(delay);
        wake_at(30_000, 0);
        assert!(!lock_fence());
        let inactive = vault_lifecycle_event(LIFECYCLE_INACTIVE, 31_000, FRONT, 0);
        if delay == 0 {
            assert!(drains(&inactive));
            assert!(lock_fence());
            settle_at(31_001, 0);
            let owner = owner().lock().unwrap();
            assert!(owner.selection.active_hidden.is_none());
            assert!(owner.selection.closing_hidden.is_none());
            continue;
        }
        assert_eq!(inactive.wake_ms, 15_000);
        let left = background_event(32_000, FRONT, u64::from(delay));
        assert_eq!(left.wake_ms, 14_000);
        wake_at(45_999, 0);
        assert!(!lock_fence());
        assert!(owner().lock().unwrap().selection.active_hidden.is_some());
        let expired = wake_at(46_000, 0);
        assert!(drains(&expired));
        assert!(lock_fence());
        settle_at(46_001, 0);
        let owner = owner().lock().unwrap();
        assert!(
            owner.selection.active_hidden.is_none() && owner.selection.closing_hidden.is_none()
        );
    }
}

#[test]
fn hidden_focus_grace_cancels_on_safe_return_and_expires_without_background() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    vault_lifecycle_event(LIFECYCLE_INACTIVE, 0, FRONT, 0);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 14_999, FRONT, 0);
    wake_at(60_000, 0);
    assert!(!lock_fence());
    vault_lifecycle_event(LIFECYCLE_INACTIVE, 61_000, FRONT, 0);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 76_000, FRONT, 0);
    assert!(lock_fence());
}

#[test]
fn a_detached_screen_ends_its_owners_and_a_destroyed_one_leaves_nothing() {
    let _global = crate::global_c_abi_test_guard();
    let replaced = LIFECYCLE_EFFECT_END_OWNERS;
    assert_eq!(effects_at(LIFECYCLE_DETACHED, 0, FRONT, 0), replaced);
    assert_eq!(
        effects_at(LIFECYCLE_DETACHED, 0, FRONT, 1),
        replaced | IDLE_LEAVE
    );
    assert!(!lock_fence());
}

#[test]
fn a_lifecycle_lock_settles_once_around_a_refused_user_lock() {
    let _global = crate::global_c_abi_test_guard();
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0);
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    let refused = user_lock_at(0, FRONT | VAULT_FACT_EXCLUSIVE);
    assert_eq!((refused.reply, refused.ticket), (LIFECYCLE_REPLY_BUSY, 0));
    assert_eq!(settle_at(1, 0).effects, REFRESHED);
    for now in 2..6 {
        drain_at(now);
        assert_eq!(wake_at(now, 0).effects, 0, "one Lock settles once");
    }
    // The user's own later Lock is a second Lock with its own settlement.
    let user = user_lock_at(6, FRONT);
    let answer = settle_at(7, user.ticket);
    assert_eq!(
        (answer.reply, answer.effects),
        (LIFECYCLE_REPLY_LOCKED, REFRESHED)
    );
}

#[test]
fn a_waiting_close_always_has_a_next_wake_and_ends_behind_a_lock() {
    let _global = crate::global_c_abi_test_guard();
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0);
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let permit = hold_locks();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    assert_ne!((close.ticket, close.wake_ms), (0, 0));
    // The app returns at once, while the Lock still waits for an admission.
    for now in 1..20 {
        vault_lifecycle_event(LIFECYCLE_ACTIVE, now, FRONT, 0);
        assert_ne!(drain_at(now).wake_ms, 0);
        let wake = wake_at(now, close.ticket);
        assert!(
            wake.reply != 0 || wake.wake_ms != 0,
            "an owed answer never loses its timer"
        );
    }
    release_locks(permit);
    assert_ne!(settle_at(20, close.ticket).reply, 0);
    assert!(
        !owner()
            .lock()
            .unwrap()
            .lifecycle
            .session_control
            .presentation_flags()
            .1
    );
}

#[test]
fn a_read_after_the_drained_lock_is_busy_only_until_native_hears_its_close() {
    let _global = crate::global_c_abi_test_guard();
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0);
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1, FRONT, 0);
    // Native adds OPERATION while it still owes the caller this close.
    let waiting = VAULT_FACT_FOREGROUND | VAULT_FACT_OPERATION;
    let read = |facts| {
        vault_lifecycle_event(LIFECYCLE_ADMISSION, 2, VAULT_FACT_DEVICE_SAFE, 0);
        vault_admission(VAULT_ADMIT_READ, facts)
    };
    assert_eq!(read(waiting), VAULT_ADMISSION_INACTIVE, "the Lock runs");
    while lock_fence() {
        drain_at(2);
    }
    assert_eq!(read(waiting), VAULT_ADMISSION_BUSY, "its answer is owed");
    // A read that began before the Lock was interrupted by it, not refused.
    assert_eq!(read(waiting | VAULT_FACT_STALE), VAULT_ADMISSION_INACTIVE);
    assert_ne!(settle_at(3, close.ticket).reply, 0);
    assert_eq!(read(VAULT_FACT_FOREGROUND), VAULT_ADMISSION_OK);
}

fn settle_request(now: u64) -> VaultLifecycleResult {
    vault_lifecycle_event(LIFECYCLE_SETTLE, now, FRONT, 0)
}

#[test]
fn an_ended_switch_answers_once_its_caller_would_be_admitted() {
    let _global = crate::global_c_abi_test_guard();
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0);
    let idle = settle_request(0);
    assert_eq!((idle.reply, idle.ticket), (LIFECYCLE_REPLY_SETTLED, 0));

    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    let switch = settle_request(0);
    assert_ne!((switch.ticket, switch.wake_ms), (0, 0));
    assert_eq!(wake_at(0, switch.ticket).reply, 0, "the close still drains");
    assert_eq!(settle_at(1, close.ticket).reply, LIFECYCLE_REPLY_CLOSED);
    assert_eq!(settle_at(1, switch.ticket).reply, LIFECYCLE_REPLY_SETTLED);
    assert_eq!(
        vault_admission(VAULT_ADMIT_START, VAULT_FACT_FOREGROUND),
        VAULT_ADMISSION_OK
    );
}

#[test]
fn an_ended_switch_waits_for_a_lock_to_drain_but_not_for_its_answer() {
    let _global = crate::global_c_abi_test_guard();
    // The user Lock's answer waits for the switch's own registered cleanup.
    let switch_work = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let permit = hold_locks();
    let lock = user_lock_at(0, FRONT);
    let switch = settle_request(0);
    drain_at(1);
    assert_eq!(wake_at(1, switch.ticket).reply, 0);
    release_locks(permit);
    assert_eq!(settle_at(2, switch.ticket).reply, LIFECYCLE_REPLY_SETTLED);
    assert_eq!(
        wake_at(2, lock.ticket).reply,
        0,
        "its cleanup is still owed"
    );
    assert_eq!(vault_work_end(switch_work), VaultNativeStatus::Ok);
    assert_eq!(wake_at(3, lock.ticket).reply, LIFECYCLE_REPLY_LOCKED);
}

#[test]
fn an_ended_switch_is_answered_even_when_the_lock_fails() {
    let _global = crate::global_c_abi_test_guard();
    let permit = hold_locks();
    user_lock_at(0, FRONT);
    let switch = settle_request(0);
    drain_at(BUDGET);
    assert_eq!(
        settle_at(BUDGET, switch.ticket).reply,
        LIFECYCLE_REPLY_SETTLED
    );
    release_locks(permit);
}

#[test]
fn an_ended_switch_waits_until_native_has_the_answer_of_an_empty_close() {
    let _global = crate::global_c_abi_test_guard();
    // Nothing is open, so the close ends at once, but native still counts it.
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    assert_eq!(close.wake_ms, 1);
    let switch = settle_request(0);
    assert_eq!((switch.reply, switch.wake_ms), (0, 1));
    // Native answers its oldest ticket first.
    assert!(close.ticket < switch.ticket);
    assert_eq!(wake_at(1, close.ticket).reply, LIFECYCLE_REPLY_NOT_OPEN);
    assert_eq!(wake_at(1, switch.ticket).reply, LIFECYCLE_REPLY_SETTLED);
    assert_eq!(settle_request(2).reply, LIFECYCLE_REPLY_SETTLED);
}

fn drain_fence(now: u64) {
    while lock_fence() {
        drain_at(now);
    }
}

#[test]
fn a_return_between_the_drain_and_its_wake_starts_no_second_lock() {
    let _global = crate::global_c_abi_test_guard();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    drain_fence(0);
    for _ in 0..2 {
        let back = vault_lifecycle_event(LIFECYCLE_ACTIVE, 1, FRONT, 0);
        assert_eq!(
            (back.effects, drains(&back)),
            (LIFECYCLE_EFFECT_IDLE_RESET, false)
        );
    }
    assert_eq!(wake_at(1, 0).effects, REFRESHED);
    let idle = wake_at(2, 0);
    assert_eq!((idle.effects, idle.wake_ms), (0, 0));
}

#[test]
fn a_lifecycle_lock_after_an_uncollected_user_answer_drains_by_itself() {
    let _global = crate::global_c_abi_test_guard();
    let user = user_lock_at(0, FRONT);
    drain_fence(0);
    // Native has not heard the user's answer when the app locks again.
    let next = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 1, FRONT, 0);
    assert_eq!((next.effects, drains(&next)), (LOCK_EFFECTS, true));
    assert!(lock_fence());
    assert_eq!(
        wake_at(1, user.ticket).reply,
        LIFECYCLE_REPLY_INTERRUPTED,
        "the newer fence is not the Lock the user asked for"
    );
    assert_eq!(settle_at(2, 0).effects, REFRESHED);
    assert!(!lock_fence(), "no foreground event was needed");
}

#[test]
fn a_refused_user_lock_leaves_the_lifecycle_retry_alone() {
    let _global = crate::global_c_abi_test_guard();
    let permit = hold_locks();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 0, FRONT, 0);
    drain_at(0);
    let refused = user_lock_at(1, FRONT | VAULT_FACT_EXCLUSIVE);
    assert_eq!(refused.reply, LIFECYCLE_REPLY_BUSY);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    drain_at(BUDGET);
    let failed = wake_at(BUDGET, 0);
    assert_eq!(failed.effects, LIFECYCLE_EFFECT_LOCK_FAILED);
    assert!(drains(&failed), "the queued foreground retry still runs");
    release_locks(permit);
    assert_eq!(settle_at(BUDGET + 1, 0).effects, REFRESHED);
}

#[test]
fn no_lifecycle_event_retries_a_failed_user_lock() {
    let _global = crate::global_c_abi_test_guard();
    let permit = hold_locks();
    let lock = user_lock_at(0, FRONT);
    drain_at(0);
    assert_eq!(settle_at(BUDGET, lock.ticket).reply, LIFECYCLE_REPLY_BUSY);
    release_locks(permit);
    let now = BUDGET + 1;
    // The last host asks with LOCK_NOW, and a new one starts with ACTIVE.
    for (event, arg) in [
        (LIFECYCLE_LOCK_NOW, 0),
        (LIFECYCLE_INACTIVE, 0),
        (LIFECYCLE_BACKGROUND, 0),
        (LIFECYCLE_WAKE, 0),
        (LIFECYCLE_ACTIVE, 0),
        (LIFECYCLE_ADMISSION, 0),
    ] {
        let result = vault_lifecycle_event(event, now, FRONT, arg);
        assert!(!drains(&result), "event {event}");
        assert!(lock_fence(), "event {event}");
    }
    let retry = user_lock_at(now, FRONT);
    assert_eq!(settle_at(now, retry.ticket).reply, LIFECYCLE_REPLY_LOCKED);
    // A settled user Lock cannot suppress a later lifecycle Lock.
    vault_lifecycle_event(LIFECYCLE_ACTIVE, now, FRONT, 0);
    let later = vault_lifecycle_event(LIFECYCLE_LOCK_NOW, now, FRONT, 0);
    assert!(drains(&later));
    assert_eq!(settle_at(now, 0).effects, REFRESHED);
}

#[test]
fn a_completed_user_lock_leaves_the_next_lifecycle_lock_its_own_retry() {
    let _global = crate::global_c_abi_test_guard();
    let user = user_lock_at(0, FRONT);
    assert_eq!(settle_at(0, user.ticket).reply, LIFECYCLE_REPLY_LOCKED);
    let permit = hold_locks();
    vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 1, FRONT, 0);
    drain_at(1);
    drain_at(1 + BUDGET);
    assert_eq!(wake_at(1 + BUDGET, 0).effects, LIFECYCLE_EFFECT_LOCK_FAILED);
    release_locks(permit);
    let back = vault_lifecycle_event(LIFECYCLE_ACTIVE, 2 + BUDGET, FRONT, 0);
    assert!(drains(&back), "the earlier user request owns no retry here");
    assert_eq!(settle_at(2 + BUDGET, 0).effects, REFRESHED);
}

#[test]
fn a_second_caller_joins_the_drained_lock_and_a_failed_cleanup_answers_both() {
    for failed in [false, true] {
        let _global = crate::global_c_abi_test_guard();
        let work = vault_work_begin(VAULT_WORK_CREDENTIAL);
        let first = user_lock_at(0, FRONT);
        drain_fence(0);
        let second = user_lock_at(1, FRONT);
        assert_eq!(
            (second.ticket, drains(&second)),
            (first.ticket, false),
            "the drain is done and only its cleanup is awaited"
        );
        assert_eq!(wake_at(1, first.ticket).reply, 0);
        if failed {
            assert_eq!(
                vault_work_fault(VAULT_WORK_CREDENTIAL),
                VaultNativeStatus::Ok
            );
        }
        assert_eq!(vault_work_end(work), VaultNativeStatus::Ok);
        let expected = if failed {
            LIFECYCLE_REPLY_STORAGE
        } else {
            LIFECYCLE_REPLY_LOCKED
        };
        for _ in 0..2 {
            assert_eq!(wake_at(2, first.ticket).reply, expected);
        }
    }
}

#[test]
fn an_expired_drain_faults_the_cleanup_it_still_waits_for() {
    let _global = crate::global_c_abi_test_guard();
    let work = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let permit = hold_locks();
    let lock = user_lock_at(0, FRONT);
    drain_at(0);
    // The Rust step expires first, and the native cleanup is owed as well.
    drain_at(BUDGET);
    assert_eq!(wake_at(BUDGET, lock.ticket).reply, LIFECYCLE_REPLY_STORAGE);
    assert_eq!(vault_work_faults(), 1 << VAULT_WORK_CREDENTIAL);
    assert_eq!(vault_work_pending(), 1 << VAULT_WORK_CREDENTIAL);
    release_locks(permit);
    assert_eq!(vault_work_end(work), VaultNativeStatus::Ok);
    assert_eq!(
        vault_work_faults(),
        1 << VAULT_WORK_CREDENTIAL,
        "a late end does not forge a receipt"
    );
}

#[test]
fn the_deadline_faults_only_the_cleanup_that_lock_joined() {
    let _global = crate::global_c_abi_test_guard();
    let joined = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let lock = user_lock_at(0, FRONT);
    drain_fence(0);
    let later = vault_work_begin(VAULT_WORK_SETUP);
    assert_ne!(later, 0);
    assert_eq!(wake_at(BUDGET, lock.ticket).reply, LIFECYCLE_REPLY_STORAGE);
    assert_eq!(vault_work_faults(), 1 << VAULT_WORK_CREDENTIAL);
    for work in [joined, later] {
        assert_eq!(vault_work_end(work), VaultNativeStatus::Ok);
    }
    assert_eq!(
        wake_at(BUDGET + 1, lock.ticket).reply,
        LIFECYCLE_REPLY_STORAGE,
        "one answer, whatever ends later"
    );
}

#[test]
fn an_interrupted_lock_is_not_replayed_to_the_next_caller() {
    let _global = crate::global_c_abi_test_guard();
    let first = user_lock_at(0, FRONT);
    drain_fence(0);
    crate::install_viewing_for_test(&payload());
    assert_eq!(wake_at(1, first.ticket).reply, LIFECYCLE_REPLY_INTERRUPTED);
    let second = user_lock_at(2, FRONT);
    assert_ne!(second.ticket, first.ticket);
    assert!(drains(&second), "the new wallet gets its own drain");
    assert_eq!(settle_at(2, second.ticket).reply, LIFECYCLE_REPLY_LOCKED);
}

#[test]
fn a_joined_close_keeps_the_first_deadline() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let first = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    let joined = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 80_000, FRONT, 0);
    assert_eq!(joined.ticket, first.ticket);
    drain_at(BUDGET);
    assert_eq!(
        wake_at(BUDGET, first.ticket).reply,
        LIFECYCLE_REPLY_STORAGE,
        "joining cannot buy a new cleanup budget"
    );
}

#[test]
fn a_close_that_expires_after_it_began_fails_and_retires_the_owner() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload);
    let close = vault_lifecycle_event(LIFECYCLE_CLOSE_HIDDEN, 0, FRONT, 0);
    drain_at(0);
    assert_eq!(
        wake_at(0, close.ticket).reply,
        0,
        "the close began and is not committed"
    );
    drain_at(BUDGET);
    assert_eq!(wake_at(BUDGET, close.ticket).reply, LIFECYCLE_REPLY_STORAGE);
    let state = vault_session_snapshot(0);
    assert_eq!(state.hidden, 0);
    assert_ne!(state.fault, 0);
}

#[test]
fn detach_and_report_each_use_one_viewing_transition() {
    let _global = crate::global_c_abi_test_guard();
    for event in [LIFECYCLE_ACTIVE, LIFECYCLE_WAKE, LIFECYCLE_DETACHED] {
        LOCK_COUNT.with(|count| count.set(0));
        let result = vault_lifecycle_event(event, 100, FRONT, 0);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(LOCK_COUNT.with(|count| count.get()), 1);
    }
}

#[test]
fn timeout_request_is_consumed_after_unlock_on_early_exit() {
    let _global = crate::global_c_abi_test_guard();
    {
        let mut guard = transition_lock().unwrap();
        guard.flows.protected.lock_requested = true;
        assert!(owner().try_lock().is_err());
    }
    assert!(!owner().try_lock().unwrap().flows.protected.lock_requested);
    PostLockActions {
        session: Some(crate::SessionState::Idle),
        ..Default::default()
    }
    .run(0, &mut VaultLifecycleResult::new(0, 0));
}
