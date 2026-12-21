use super::*;
use crate::viewing_api::{auto_lock::AutoLock, owner};

const FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;

fn clean_for(platform: Platform) {
    let mut state = owner().lock().unwrap();
    state.scans.camera_permission = CameraPermission {
        platform,
        ..CameraPermission::default()
    };
    state.lifecycle.auto_lock = AutoLock::default();
    drop(state);
    let result = vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0);
    assert_eq!(result.status, VaultNativeStatus::Ok);
}

fn clean() {
    clean_for(default_platform());
}

fn at(event: u32, now: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    vault_lifecycle_event(event, now, facts, arg)
}

fn ack_phase(ticket: u64, phase: u32, now: u64) -> VaultLifecycleResult {
    at(LIFECYCLE_EFFECTS_DONE, now, FRONT, ack_arg(ticket, phase))
}

fn ack(ticket: u64, now: u64) -> VaultLifecycleResult {
    let snapshot = vault_permission_snapshot(0);
    let phase = if snapshot.ticket == ticket {
        snapshot.phase
    } else {
        0
    };
    ack_phase(ticket, phase, now)
}

fn begin(now: u64) -> (u64, VaultLifecycleResult) {
    let result = at(
        LIFECYCLE_PERMISSION_REQUEST,
        now,
        FRONT,
        VAULT_CAMERA_OS_NOT_DETERMINED,
    );
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.reply, 0);
    assert_ne!(result.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_ne!(snapshot.ticket, 0);
    let expected_phase =
        if owner().lock().unwrap().scans.camera_permission.platform == Platform::Ios {
            VAULT_PERMISSION_PHASE_PROMPT
        } else {
            VAULT_PERMISSION_PHASE_ARM
        };
    assert_eq!(snapshot.phase, expected_phase);
    assert_eq!(snapshot.outcome, 0);
    assert!((REQUEST_CODE_START..=REQUEST_CODE_END).contains(&snapshot.request_code));
    (snapshot.ticket, result)
}

fn begin_acked(now: u64) -> u64 {
    let (ticket, _) = begin(now);
    assert_eq!(ack(ticket, now).status, VaultNativeStatus::Ok);
    ticket
}

fn prompt(now: u64) -> u64 {
    let ticket = begin_acked(now);
    let armed = at(LIFECYCLE_PERMISSION_ARMED, now, FRONT, ticket);
    assert_eq!(armed.status, VaultNativeStatus::Ok);
    assert_ne!(armed.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.ticket, ticket);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_PROMPT);
    assert_eq!(snapshot.outcome, 0);
    assert_eq!(ack(ticket, now).status, VaultNativeStatus::Ok);
    ticket
}

fn ios_prompt(now: u64) -> u64 {
    let ticket = begin_acked(now);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.ticket, ticket);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_PROMPT);
    assert_eq!(snapshot.outcome, 0);
    ticket
}

#[test]
fn os_statuses_answer_without_a_prompt_and_respect_preflight() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    for (status, reply) in [
        (
            VAULT_CAMERA_OS_AUTHORIZED,
            LIFECYCLE_REPLY_PERMISSION_GRANTED,
        ),
        (VAULT_CAMERA_OS_DENIED, LIFECYCLE_REPLY_PERMISSION_DENIED),
        (
            VAULT_CAMERA_OS_RESTRICTED,
            LIFECYCLE_REPLY_PERMISSION_DENIED,
        ),
    ] {
        let result = at(LIFECYCLE_PERMISSION_REQUEST, 0, FRONT, status);
        assert_eq!(
            (result.status, result.reply),
            (VaultNativeStatus::Ok, reply)
        );
        assert_eq!(result.scan_commands(), 0);
        assert_eq!(vault_permission_snapshot(0).ticket, 0);
    }
    let invalid = at(LIFECYCLE_PERMISSION_REQUEST, 0, FRONT, 0);
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
    assert_eq!(invalid.reply, 0);

    let inactive = at(
        LIFECYCLE_PERMISSION_REQUEST,
        0,
        VAULT_FACT_DEVICE_SAFE,
        VAULT_CAMERA_OS_NOT_DETERMINED,
    );
    assert_eq!(inactive.reply, LIFECYCLE_REPLY_INTERRUPTED);
    let faulty = at(
        LIFECYCLE_PERMISSION_REQUEST,
        0,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        VAULT_CAMERA_OS_NOT_DETERMINED,
    );
    assert_eq!(faulty.reply, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
    let busy = at(
        LIFECYCLE_PERMISSION_REQUEST,
        0,
        FRONT | VAULT_FACT_ROOT,
        VAULT_CAMERA_OS_NOT_DETERMINED,
    );
    assert_eq!(busy.reply, LIFECYCLE_REPLY_BUSY);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
}

#[test]
fn authorized_camera_answers_before_busy_admission_and_keeps_pending_request() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    let granted = at(
        LIFECYCLE_PERMISSION_REQUEST,
        0,
        FRONT | VAULT_FACT_ROOT,
        VAULT_CAMERA_OS_AUTHORIZED,
    );
    assert_eq!(granted.reply, LIFECYCLE_REPLY_PERMISSION_GRANTED);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
    let inactive = at(
        LIFECYCLE_PERMISSION_REQUEST,
        0,
        VAULT_FACT_DEVICE_SAFE,
        VAULT_CAMERA_OS_AUTHORIZED,
    );
    assert_eq!(inactive.reply, LIFECYCLE_REPLY_INTERRUPTED);

    clean();
    let ticket = prompt(0);
    let before = vault_permission_snapshot(0);
    let granted = at(
        LIFECYCLE_PERMISSION_REQUEST,
        1,
        FRONT | VAULT_FACT_ROOT,
        VAULT_CAMERA_OS_AUTHORIZED,
    );
    assert_eq!(granted.reply, LIFECYCLE_REPLY_PERMISSION_GRANTED);
    assert_eq!(vault_permission_snapshot(0), before);
    assert_eq!(before.ticket, ticket);
}

#[test]
fn android_prompt_answers_without_pause_and_expires_unpaused_by_deadline() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    let ticket = prompt(0);
    let granted = at(LIFECYCLE_PERMISSION_GRANTED, 1, FRONT, ticket);
    assert_ne!(granted.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_GRANTED);
    assert_eq!(ack(ticket, 1).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let ticket = prompt(0);
    let expired = at(LIFECYCLE_WAKE, PERMISSION_ARM_WINDOW_MS, FRONT, 0);
    assert_ne!(expired.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
    assert_eq!(
        ack(ticket, PERMISSION_ARM_WINDOW_MS).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let ticket = prompt(0);
    let late_pause = at(LIFECYCLE_INACTIVE, PERMISSION_ARM_WINDOW_MS, FRONT, 0);
    assert_ne!(
        late_pause.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
    assert_eq!(
        ack(ticket, PERMISSION_ARM_WINDOW_MS).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let ticket = prompt(0);
    assert_eq!(
        at(LIFECYCLE_INACTIVE, 1, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    let at_deadline = at(LIFECYCLE_WAKE, PERMISSION_ARM_WINDOW_MS, FRONT, 0);
    assert_eq!(
        at_deadline.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_PROMPT
    );
    let denied = at(
        LIFECYCLE_PERMISSION_DENIED,
        PERMISSION_ARM_WINDOW_MS + 1,
        FRONT,
        ticket,
    );
    assert_eq!(denied.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_PROMPT
    );
    let resumed = at(LIFECYCLE_ACTIVE, PERMISSION_ARM_WINDOW_MS + 2, FRONT, 0);
    assert_ne!(resumed.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_DENIED);
    assert_eq!(
        ack(ticket, PERMISSION_ARM_WINDOW_MS + 2).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let ticket = prompt(0);
    assert_eq!(
        at(LIFECYCLE_INACTIVE, 1, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(
        at(LIFECYCLE_ACTIVE, 2, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    let denied = at(LIFECYCLE_PERMISSION_DENIED, 3, FRONT, ticket);
    assert_ne!(denied.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).outcome,
        LIFECYCLE_REPLY_PERMISSION_DENIED
    );
    assert_eq!(ack(ticket, 3).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
}

#[test]
fn ios_first_use_waits_for_os_answer_and_foreground_return_in_both_orders() {
    let _guard = crate::global_c_abi_test_guard();
    for order in ["callback-first", "pair-first", "callback-during-inactive"] {
        clean_for(Platform::Ios);
        let ticket = ios_prompt(0);
        if order == "callback-first" {
            let granted = at(LIFECYCLE_PERMISSION_GRANTED, 1, FRONT, ticket);
            assert_eq!(granted.status, VaultNativeStatus::Ok);
            assert_eq!(granted.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
            assert_eq!(
                vault_permission_snapshot(0).phase,
                VAULT_PERMISSION_PHASE_PROMPT
            );
            // A foreground event before the alert's inactive half is not the return.
            assert_eq!(
                at(LIFECYCLE_ACTIVE, 1, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
                0
            );
            assert_eq!(
                vault_permission_snapshot(0).phase,
                VAULT_PERMISSION_PHASE_PROMPT
            );
        }
        if order == "pair-first" {
            let inactive = at(LIFECYCLE_INACTIVE, 1, FRONT, 0);
            assert_eq!(
                inactive.scan_commands() & LIFECYCLE_EFFECT_STOP,
                0,
                "the prompt's own inactivity must not end the waiting scan"
            );
            assert_eq!(
                at(LIFECYCLE_ACTIVE, 1, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
                0
            );
            assert_eq!(
                vault_permission_snapshot(0).phase,
                VAULT_PERMISSION_PHASE_PROMPT
            );
        }
        if order == "callback-during-inactive" {
            assert_eq!(
                at(LIFECYCLE_INACTIVE, 1, FRONT, 0).scan_commands() & LIFECYCLE_EFFECT_STOP,
                0
            );
        }
        if order == "callback-first" {
            let inactive = at(LIFECYCLE_INACTIVE, 2, FRONT, 0);
            assert_eq!(inactive.scan_commands() & LIFECYCLE_EFFECT_STOP, 0);
        } else if order == "pair-first" {
            let granted = at(LIFECYCLE_PERMISSION_GRANTED, 2, FRONT, ticket);
            assert_ne!(granted.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
            let snapshot = vault_permission_snapshot(0);
            assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
            assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_GRANTED);
            assert_eq!(ack(ticket, 2).status, VaultNativeStatus::Ok);
            assert_eq!(vault_permission_snapshot(0).ticket, 0);
            continue;
        } else {
            let denied = at(LIFECYCLE_PERMISSION_DENIED, 2, FRONT, ticket);
            assert_eq!(denied.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
            assert_eq!(
                vault_permission_snapshot(0).phase,
                VAULT_PERMISSION_PHASE_PROMPT
            );
        }
        let active = at(LIFECYCLE_ACTIVE, 3, FRONT, 0);
        assert_ne!(active.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
        let snapshot = vault_permission_snapshot(0);
        assert_eq!(snapshot.ticket, ticket);
        assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
        assert_eq!(
            snapshot.outcome,
            if order == "callback-during-inactive" {
                LIFECYCLE_REPLY_PERMISSION_DENIED
            } else {
                LIFECYCLE_REPLY_PERMISSION_GRANTED
            }
        );
        assert_eq!(ack(ticket, 3).status, VaultNativeStatus::Ok);
        assert_eq!(vault_permission_snapshot(0).ticket, 0);
    }
}

#[test]
fn android_order_arms_prompts_consumes_one_leave_hint_and_defers_its_callback() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    let ticket = prompt(0);
    assert_eq!(
        vault_admission(VAULT_ADMIT_START, FRONT),
        VAULT_ADMISSION_BUSY
    );
    let first_leave = at(LIFECYCLE_USER_LEAVE, 1, FRONT, 0);
    assert_eq!(first_leave.status, VaultNativeStatus::Ok);
    assert_ne!(first_leave.flags & LIFECYCLE_FLAG_USER_LEAVE_CONSUMED, 0);
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_PROMPT
    );
    let second_leave = at(LIFECYCLE_USER_LEAVE, 2, FRONT, 0);
    assert_eq!(second_leave.flags & LIFECYCLE_FLAG_USER_LEAVE_CONSUMED, 0);
    assert_ne!(
        second_leave.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_REVOKED
    );
    assert_eq!(
        vault_permission_snapshot(0).outcome,
        LIFECYCLE_REPLY_INTERRUPTED
    );
    assert_eq!(ack(ticket, 2).status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_REVOKED
    );
    // The late OS callback only ends exclusion; it cannot grant.
    let late = at(LIFECYCLE_PERMISSION_GRANTED, 3, FRONT, ticket);
    assert_eq!(late.status, VaultNativeStatus::Ok);
    assert_eq!(late.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let ticket = prompt(0);
    let paused = at(LIFECYCLE_INACTIVE, 1, FRONT, 0);
    assert_eq!(paused.scan_commands() & LIFECYCLE_EFFECT_STOP, 0);
    let denied = at(LIFECYCLE_PERMISSION_DENIED, 1, FRONT, ticket);
    assert_eq!(denied.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_PROMPT
    );
    let resumed = at(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    assert_ne!(resumed.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_DENIED);
    assert_eq!(ack(ticket, 2).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
}

#[test]
fn background_answers_inactive_keeps_exclusion_until_callback_and_repeats_unacked_effects() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    let ticket = prompt(0);
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let background = at(LIFECYCLE_BACKGROUND, 1, FRONT, 0);
    assert_ne!(
        background.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.ticket, ticket);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_REVOKED);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_INTERRUPTED);
    assert_eq!(ack(ticket, 1).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_ACTIVE, 2, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_REVOKED
    );
    assert_eq!(
        vault_admission(VAULT_ADMIT_START, FRONT),
        VAULT_ADMISSION_BUSY
    );
    assert_eq!(
        at(LIFECYCLE_USER_LOCK, 2, FRONT, 0).reply,
        LIFECYCLE_REPLY_BUSY
    );
    assert_ne!(
        at(
            LIFECYCLE_PERMISSION_REQUEST,
            2,
            FRONT,
            VAULT_CAMERA_OS_NOT_DETERMINED
        )
        .reply,
        LIFECYCLE_REPLY_PERMISSION_GRANTED
    );
    assert_eq!(vault_permission_snapshot(0).ticket, ticket);
    // The OS callback arrived after background: exclusion ends and no new reply.
    assert_eq!(
        at(LIFECYCLE_PERMISSION_DENIED, 3, FRONT, ticket).scan_commands()
            & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let (ticket, _) = begin(0);
    // No EFFECTS_DONE yet: the next result repeats the same effect.
    let repeated = at(LIFECYCLE_ACTIVE, 1, FRONT, 0);
    assert_ne!(repeated.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_ARM
    );
    assert_eq!(ack(ticket, 1).status, VaultNativeStatus::Ok);
    let quiet = at(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    assert_eq!(quiet.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
}

#[test]
fn stale_permission_ack_phase_cannot_clear_a_newer_effect() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    let (ticket, _) = begin(0);
    assert_eq!(
        ack_phase(ticket, VAULT_PERMISSION_PHASE_PROMPT, 0).status,
        VaultNativeStatus::Ok
    );
    assert_ne!(
        at(LIFECYCLE_ACTIVE, 1, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(
        ack_phase(ticket, VAULT_PERMISSION_PHASE_ARM, 1).status,
        VaultNativeStatus::Ok
    );
    let quiet = at(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    assert_eq!(quiet.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let armed = at(LIFECYCLE_PERMISSION_ARMED, 2, FRONT, ticket);
    assert_ne!(armed.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        ack_phase(ticket, VAULT_PERMISSION_PHASE_ARM, 2).status,
        VaultNativeStatus::Ok
    );
    let repeated = at(LIFECYCLE_ACTIVE, 3, FRONT, 0);
    assert_ne!(repeated.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_PROMPT
    );
    assert_eq!(
        ack_phase(ticket, VAULT_PERMISSION_PHASE_PROMPT, 3).status,
        VaultNativeStatus::Ok
    );
    let settled = at(LIFECYCLE_ACTIVE, 4, FRONT, 0);
    assert_eq!(settled.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
}

#[test]
fn background_after_os_answer_replaces_it_with_inactive_and_duplicates_cannot_rewrite() {
    let _guard = crate::global_c_abi_test_guard();
    clean_for(Platform::Ios);
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let ticket = ios_prompt(0);
    assert_eq!(
        at(LIFECYCLE_USER_LOCK, 1, FRONT, 0).reply,
        LIFECYCLE_REPLY_BUSY
    );
    let granted = at(LIFECYCLE_PERMISSION_GRANTED, 1, FRONT, ticket);
    assert_eq!(granted.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let duplicate = at(LIFECYCLE_PERMISSION_DENIED, 1, FRONT, ticket);
    assert_eq!(duplicate.status, VaultNativeStatus::Ok);
    assert_eq!(
        duplicate.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    let background = at(LIFECYCLE_BACKGROUND, 2, FRONT, 0);
    assert_ne!(
        background.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.ticket, ticket);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_INTERRUPTED);
    assert_eq!(ack(ticket, 2).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
    let late = at(LIFECYCLE_PERMISSION_DENIED, 3, FRONT, ticket);
    assert_eq!(late.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean_for(Platform::Ios);
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let ticket = ios_prompt(0);
    assert_eq!(
        at(LIFECYCLE_PERMISSION_GRANTED, 1, FRONT, ticket).scan_commands()
            & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(
        at(LIFECYCLE_PERMISSION_DENIED, 1, FRONT, ticket).scan_commands()
            & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(
        at(LIFECYCLE_INACTIVE, 2, FRONT, 0).scan_commands() & LIFECYCLE_EFFECT_STOP,
        0
    );
    let active = at(LIFECYCLE_ACTIVE, 3, FRONT, 0);
    assert_ne!(active.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_GRANTED);
    assert_eq!(ack(ticket, 3).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let (ticket, _) = begin(0);
    assert_eq!(ack(ticket, 0).status, VaultNativeStatus::Ok);
    let leave = at(LIFECYCLE_USER_LEAVE, 1, FRONT, 0);
    assert_eq!(leave.flags & LIFECYCLE_FLAG_USER_LEAVE_CONSUMED, 0);
    assert_ne!(leave.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_INTERRUPTED);
    assert_eq!(ack(ticket, 1).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let ticket = prompt(0);
    assert_ne!(
        at(LIFECYCLE_BACKGROUND, 1, FRONT, 0).scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED,
        0
    );
    assert_eq!(ack(ticket, 1).status, VaultNativeStatus::Ok);
    let inactive = at(LIFECYCLE_INACTIVE, 2, FRONT, 0);
    assert_ne!(
        inactive.scan_commands() & LIFECYCLE_EFFECT_STOP,
        0,
        "a revoked prompt awaiting its late callback does not pause work"
    );
    assert_eq!(
        vault_permission_snapshot(0).phase,
        VAULT_PERMISSION_PHASE_REVOKED
    );
    assert_eq!(
        at(LIFECYCLE_PERMISSION_DENIED, 3, FRONT, ticket).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
}

#[test]
fn arm_window_expires_and_rejects_late_arming_and_failure_clears() {
    let _guard = crate::global_c_abi_test_guard();
    clean();
    let (ticket, started) = begin(1_000);
    assert_eq!(started.wake_ms, PERMISSION_ARM_WINDOW_MS);
    assert_eq!(ack(ticket, 1_000).status, VaultNativeStatus::Ok);
    let almost = at(
        LIFECYCLE_WAKE,
        1_000 + PERMISSION_ARM_WINDOW_MS - 1,
        FRONT,
        0,
    );
    assert_eq!(almost.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(almost.wake_ms, 1);
    let expired = at(LIFECYCLE_WAKE, 1_000 + PERMISSION_ARM_WINDOW_MS, FRONT, 0);
    assert_ne!(expired.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    let snapshot = vault_permission_snapshot(0);
    assert_eq!(snapshot.phase, VAULT_PERMISSION_PHASE_COMPLETE);
    assert_eq!(snapshot.outcome, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
    assert_eq!(
        ack(ticket, 1_000 + PERMISSION_ARM_WINDOW_MS).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let (ticket, _) = begin(0);
    assert_eq!(ack(ticket, 0).status, VaultNativeStatus::Ok);
    let late = at(
        LIFECYCLE_PERMISSION_ARMED,
        PERMISSION_ARM_WINDOW_MS,
        FRONT,
        ticket,
    );
    assert_ne!(late.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).outcome,
        LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE
    );
    assert_eq!(
        ack(ticket, PERMISSION_ARM_WINDOW_MS).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_permission_snapshot(0).ticket, 0);

    clean();
    let ticket = begin_acked(0);
    let failed = at(LIFECYCLE_PERMISSION_FAILED, 1, FRONT, ticket);
    assert_ne!(failed.scan_commands() & SCAN_SIGNAL_PERMISSION_CHANGED, 0);
    assert_eq!(
        vault_permission_snapshot(0).outcome,
        LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE
    );
    assert_eq!(ack(ticket, 1).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
    // Stale events cannot affect a fresh request.
    let next = begin_acked(2);
    assert_ne!(next, ticket);
    let stale = at(LIFECYCLE_PERMISSION_GRANTED, 3, FRONT, ticket);
    assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(vault_permission_snapshot(0).ticket, next);
    assert_eq!(
        at(LIFECYCLE_PERMISSION_FAILED, 4, FRONT, next).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(ack(next, 4).status, VaultNativeStatus::Ok);
    assert_eq!(vault_permission_snapshot(0).ticket, 0);
}
