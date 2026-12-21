use super::*;

const FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;

fn at(event: u32, now: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(event, now, facts, arg)
}

fn with_owner<R>(f: impl FnOnce(&mut ViewingOwner) -> R) -> R {
    let mut owner = crate::viewing_api::owner().lock().unwrap();
    f(&mut owner)
}

fn foreground_at(now: u64) {
    let result = at(LIFECYCLE_ACTIVE, now, FRONT, 0);
    assert_eq!(result.status, VaultNativeStatus::Ok);
}

fn reset_slot() {
    crate::viewing_api::reset_for_test();
    foreground_at(0);
}

fn work_kind(purpose: u32) -> u32 {
    use crate::viewing_api::private_work::{
        VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_SIGNING_ROUND, VAULT_WORK_UNIFIED_SCAN,
    };
    match purpose {
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS => VAULT_WORK_ADDRESS_SCAN,
        VAULT_CAMERA_PURPOSE_UNIFIED => VAULT_WORK_UNIFIED_SCAN,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW => VAULT_WORK_SIGNING_ROUND,
        _ => panic!("unknown camera purpose"),
    }
}

fn live_work(purpose: u32) -> u64 {
    let ticket = crate::vault_work_begin(work_kind(purpose));
    assert_ne!(ticket, 0);
    ticket
}

fn register_slot(ticket: u64, purpose: u32) {
    with_owner(|owner| {
        assert_eq!(register(owner, ticket, purpose), Ok(()));
    });
}

fn reserve_at(ticket: u64, view_id: i64, now: u64) -> VaultLifecycleResult {
    crate::vault_camera_reserve(ticket, view_id, now, FRONT)
}

fn reserve_ok(ticket: u64, purpose: u32, view_id: i64) -> u64 {
    register_slot(ticket, purpose);
    let result = reserve_at(ticket, view_id, 0);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.reply, 0);
    assert_ne!(result.ticket, 0);
    result.ticket
}

fn ack_arg(camera: u64, revision: u32) -> u64 {
    (u64::from(revision) << 32) | camera
}

fn ack_at(camera: u64, now: u64) -> VaultLifecycleResult {
    let snapshot = crate::vault_camera_snapshot(camera);
    at(
        LIFECYCLE_CAMERA_EFFECTS_DONE,
        now,
        FRONT,
        ack_arg(camera, snapshot.revision),
    )
}

fn ack_revision(camera: u64, revision: u32, now: u64) -> VaultLifecycleResult {
    at(
        LIFECYCLE_CAMERA_EFFECTS_DONE,
        now,
        FRONT,
        ack_arg(camera, revision),
    )
}

fn started(ticket: u64, purpose: u32, view_id: i64) -> u64 {
    let camera = reserve_ok(ticket, purpose, view_id);
    let result = at(LIFECYCLE_CAMERA_START, 0, FRONT, camera);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    camera
}

fn streaming(ticket: u64, purpose: u32, view_id: i64) -> u64 {
    let camera = started(ticket, purpose, view_id);
    assert_eq!(ack_at(camera, 0).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_CAMERA_OPENED, 1, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let streamed = at(LIFECYCLE_CAMERA_STREAMING, 2, FRONT, camera);
    assert_eq!(streamed.status, VaultNativeStatus::Ok);
    assert_ne!(streamed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    assert_eq!(ack_at(camera, 2).status, VaultNativeStatus::Ok);
    camera
}

fn close_owned_at(ticket: u64, epoch: u64, refusal: VaultNativeStatus) -> bool {
    with_owner(|owner| close_owned(owner, ticket, epoch, refusal))
}

fn complete_close(camera: u64, now: u64, hidden_first: bool, released: bool) {
    if hidden_first {
        assert_eq!(
            at(LIFECYCLE_CAMERA_HIDDEN, now, FRONT, camera).status,
            VaultNativeStatus::Ok
        );
        let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, now + 1, FRONT, camera);
        assert_eq!(closed.status, VaultNativeStatus::Ok);
        let snap = crate::vault_camera_snapshot(camera);
        assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RELEASING);
        assert_eq!(snap.actions, VAULT_CAMERA_ACTION_RELEASE_HOST);
        assert_ne!(closed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    } else {
        let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, now, FRONT, camera);
        assert_eq!(closed.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_camera_snapshot(camera).phase,
            VAULT_CAMERA_PHASE_CLOSED
        );
        let hidden = at(LIFECYCLE_CAMERA_HIDDEN, now + 1, FRONT, camera);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let snap = crate::vault_camera_snapshot(camera);
        assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RELEASING);
        assert_eq!(snap.actions, VAULT_CAMERA_ACTION_RELEASE_HOST);
        assert_ne!(hidden.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    }
    if released {
        let released = at(LIFECYCLE_CAMERA_RELEASED, now + 2, FRONT, camera);
        assert_eq!(released.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_camera_snapshot(0),
            VaultCameraSnapshot::default()
        );
    }
}

#[test]
fn reserve_register_and_start_budget_order() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);

    // No registration means no camera alias can be reserved.
    let missing = reserve_at(7, 101, 0);
    assert_eq!(missing.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(missing.ticket, 0);

    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    let registered = crate::vault_camera_snapshot(0);
    assert_eq!(registered.phase, VAULT_CAMERA_PHASE_REGISTERED);
    assert_eq!(registered.ticket, 0);
    assert_eq!(registered.purpose, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(registered.revision, 0);

    let wrong = reserve_at(8, 101, 0);
    assert_eq!(wrong.status, VaultNativeStatus::InvalidHandle);

    let reserved = reserve_at(work, 101, 0);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    assert_eq!(reserved.reply, 0);
    assert_eq!(reserved.ticket, 1);
    let snap = crate::vault_camera_snapshot(0);
    assert_eq!(snap.ticket, 1);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RESERVED);
    assert_eq!(snap.purpose, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(snap.consumer_epoch, 1);
    assert_eq!(snap.revision, 1);
    assert_eq!(snap.actions, 0);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_NONE);

    // Lost reserve result: the same ticket/view returns the same camera id.
    let retry = reserve_at(work, 101, 1);
    assert_eq!(
        (retry.status, retry.ticket, retry.reply),
        (VaultNativeStatus::Ok, 1, 0)
    );
    // Another view cannot take the reserved slot.
    let other_view = reserve_at(work, 102, 1);
    assert_eq!(
        (other_view.status, other_view.reply, other_view.ticket),
        (VaultNativeStatus::Ok, LIFECYCLE_REPLY_BUSY, 0)
    );
    // Neither can a second flow while the slot is occupied.
    with_owner(|owner| {
        assert_eq!(
            register(owner, 9, VAULT_CAMERA_PURPOSE_UNIFIED),
            Err(VaultNativeStatus::Pending)
        );
    });

    let start = at(LIFECYCLE_CAMERA_START, 100, FRONT, 1);
    assert_eq!(start.status, VaultNativeStatus::Ok);
    assert_ne!(start.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    assert_eq!(start.wake_ms, CAMERA_START_MS);
    let snap = crate::vault_camera_snapshot(1);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STARTING);
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_RUN);
    assert_eq!(snap.revision, 2);

    // Acknowledgement means the run action started, not that it finished.
    let acked = ack_at(1, 101);
    assert_eq!(acked.status, VaultNativeStatus::Ok);
    assert_eq!(acked.scan_commands(), 0);
    let snap = crate::vault_camera_snapshot(1);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STARTING);
    assert_eq!(snap.actions, 0);
    assert_eq!(snap.revision, 2);

    // A duplicate start is harmless and does not rearm a new action.
    let duplicate = at(LIFECYCLE_CAMERA_START, 102, FRONT, 1);
    assert_eq!(duplicate.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_camera_snapshot(1), snap);
}

#[test]
fn reserve_requires_a_live_work_ticket_and_issues_no_camera_id_otherwise() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(crate::vault_work_end(work), VaultNativeStatus::Ok);
    let refused = reserve_at(work, 7, 0);
    assert_eq!(
        (refused.status, refused.ticket, refused.reply),
        (VaultNativeStatus::InvalidHandle, 0, 0)
    );
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );

    let next_work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    register_slot(next_work, VAULT_CAMERA_PURPOSE_UNIFIED);
    let reserved = reserve_at(next_work, 7, 0);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    assert_eq!(
        reserved.ticket, 1,
        "the refused reserve consumed no camera id"
    );
}

#[test]
fn round_scan_binds_registered_slot_before_view_reserve() {
    let _guard = crate::global_c_abi_test_guard();
    reset_slot();
    let work = live_work(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    register_slot(work, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    let scan = crate::round_api::RoundScanHandle::from_token(VaultNativeToken { bytes: [9; 32] });
    assert!(with_owner(|owner| {
        crate::viewing_api::camera::bind_round_scan_to_waiting_slot(owner, scan)
    }));
    let reserved = reserve_at(work, 7, 0);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    assert_ne!(reserved.ticket, 0);
}

#[test]
fn opened_streaming_first_frame_and_old_ack_after_newer_action() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(ack_at(camera, 0).status, VaultNativeStatus::Ok);
    let old_revision = crate::vault_camera_snapshot(camera).revision;

    let opened = at(LIFECYCLE_CAMERA_OPENED, 5, FRONT, camera);
    assert_eq!(opened.status, VaultNativeStatus::Ok);
    assert_eq!(opened.wake_ms, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_OPENED);
    assert_eq!(snap.actions, 0);

    let streamed = at(LIFECYCLE_CAMERA_STREAMING, 6, FRONT, camera);
    assert_eq!(streamed.status, VaultNativeStatus::Ok);
    assert_ne!(streamed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STREAMING);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_FIRST_FRAME | VAULT_CAMERA_ACTION_TORCH
    );
    assert!(snap.revision > old_revision);

    // An acknowledgement for the older revision is ignored, never an error.
    let stale = ack_revision(camera, old_revision, 7);
    assert_eq!(stale.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_camera_snapshot(camera), snap);

    let current = ack_at(camera, 8);
    assert_eq!(current.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.actions, 0);
    let revision = snap.revision;

    // The first frame is not issued twice.
    let duplicate = at(LIFECYCLE_CAMERA_STREAMING, 9, FRONT, camera);
    assert_eq!(duplicate.status, VaultNativeStatus::Ok);
    assert_eq!(duplicate.scan_commands(), 0);
    assert_eq!(crate::vault_camera_snapshot(camera).revision, revision);
    assert_eq!(crate::vault_camera_snapshot(camera).actions, 0);
}

#[test]
fn pause_resume_refuses_frames_and_reopens_only_current_epoch() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    with_owner(|owner| {
        assert!(frame_admitted(owner, 1, VAULT_CAMERA_PURPOSE_UNIFIED, None));
        assert!(frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(1)
        ));
        assert!(!frame_admitted(
            owner,
            2,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            None
        ));
        assert!(!frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            None
        ));
        assert!(!frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(2)
        ));
    });

    let paused = at(LIFECYCLE_INACTIVE, 100, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert_ne!(paused.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH
    );
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            None
        ));
        assert!(!frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(1)
        ));
    });
    assert_eq!(ack_at(camera, 101).status, VaultNativeStatus::Ok);

    let resumed = at(LIFECYCLE_ACTIVE, 200, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    assert_ne!(resumed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STREAMING);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH
    );
    with_owner(|owner| {
        assert!(frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(1)
        ));
        assert!(!frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(2)
        ));
        assert!(!frame_admitted(
            owner,
            99,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(1)
        ));
    });
    assert_eq!(ack_at(camera, 201).status, VaultNativeStatus::Ok);
}

#[test]
fn lock_closes_frames_repeats_close_and_orders_hidden_release() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);

    let locked = at(LIFECYCLE_LOCK_NOW, 50, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_ne!(locked.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(locked.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
    assert!(locked.wake_ms > 1);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.actions, 0);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            1,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            None
        ));
    });

    // An unacknowledged close repeats on the next event and keeps a wake.
    let wake = at(LIFECYCLE_WAKE, 51, FRONT, 0);
    assert_ne!(wake.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert!(wake.wake_ms > locked.wake_ms && wake.wake_ms <= CAMERA_CLOSE_WAKE_MAX_MS);

    // Late physical callbacks never reopen capture or create a first-frame action.
    for (event, now) in [
        (LIFECYCLE_CAMERA_OPENED, 52),
        (LIFECYCLE_CAMERA_STREAMING, 53),
    ] {
        let late = at(event, now, FRONT, camera);
        assert_eq!(late.status, VaultNativeStatus::Ok);
        assert_ne!(late.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
        let snap = crate::vault_camera_snapshot(camera);
        assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
        assert_eq!(snap.actions, 0);
    }

    // Hidden before physical closed: release_host waits for CLOSED.
    assert_eq!(
        at(LIFECYCLE_CAMERA_HIDDEN, 54, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.actions, 0);

    let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 55, FRONT, camera);
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_ne!(closed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    assert_eq!(closed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(closed.wake_ms, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RELEASING);
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_RELEASE_HOST);

    assert_eq!(
        at(LIFECYCLE_CAMERA_RELEASED, 56, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
}

#[test]
fn start_timeout_is_expired_ordinary_close_and_rearms_after_resume() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(ack_at(camera, 0).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_CAMERA_START, 0, FRONT, camera).wake_ms,
        CAMERA_START_MS
    );

    let early = at(LIFECYCLE_WAKE, CAMERA_START_MS - 1, FRONT, 0);
    assert_eq!(early.status, VaultNativeStatus::Ok);
    assert_eq!(early.wake_ms, 1);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_STARTING
    );

    let expired = at(LIFECYCLE_WAKE, CAMERA_START_MS, FRONT, 0);
    assert_eq!(expired.status, VaultNativeStatus::Ok);
    assert_ne!(expired.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.refusal, VaultNativeStatus::Expired as u32);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_NONE);
    complete_close(camera, 10_001, false, true);

    // A fresh scan reserves after the ordinary close released the slot.
    let next_work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let next = reserve_ok(next_work, VAULT_CAMERA_PURPOSE_UNIFIED, 8);
    assert_eq!(next, 2);
    reset_slot();

    // A transient pause before OPENED cancels the deadline; resume re-arms it.
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 71);
    assert_eq!(ack_at(camera, 0).status, VaultNativeStatus::Ok);
    let paused = at(LIFECYCLE_INACTIVE, 100, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_PAUSED
    );
    assert_eq!(ack_at(camera, 101).status, VaultNativeStatus::Ok);
    let awake = at(LIFECYCLE_WAKE, 20_000, FRONT, 0);
    assert_eq!(awake.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_PAUSED
    );
    assert_eq!(awake.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let resumed = at(LIFECYCLE_ACTIVE, 20_001, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    assert_eq!(resumed.wake_ms, CAMERA_START_MS);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STARTING);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH,
        "a run acknowledged before the pause resumes instead of running again"
    );
    let late = at(LIFECYCLE_WAKE, 20_001 + CAMERA_START_MS, FRONT, 0);
    assert_ne!(late.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(
        crate::vault_camera_snapshot(camera).refusal,
        VaultNativeStatus::Expired as u32
    );
}

#[test]
fn pause_drops_unacknowledged_run_and_never_resumes_before_run_ack() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let start = at(LIFECYCLE_CAMERA_START, 5, FRONT, camera);
    assert_eq!(start.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).actions,
        VAULT_CAMERA_ACTION_RUN
    );

    // The pause drops the unacknowledged run so capture cannot start under cover.
    let paused = at(LIFECYCLE_INACTIVE, 6, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert_eq!(paused.wake_ms, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH
    );
    assert_eq!(snap.actions & VAULT_CAMERA_ACTION_RUN, 0);
    assert_eq!(ack_at(camera, 7).status, VaultNativeStatus::Ok);
    let resumed = at(LIFECYCLE_ACTIVE, 8, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STARTING);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RUN | VAULT_CAMERA_ACTION_TORCH
    );
    assert_eq!(snap.actions & VAULT_CAMERA_ACTION_RESUME, 0);
    assert_eq!(resumed.wake_ms, CAMERA_START_MS);

    // After an acknowledged run, resume sends resume and never run again.
    reset_slot();
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(
        at(LIFECYCLE_CAMERA_START, 5, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(ack_at(camera, 6).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_INACTIVE, 7, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(ack_at(camera, 8).status, VaultNativeStatus::Ok);
    let resumed = at(LIFECYCLE_ACTIVE, 9, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_STARTING);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH
    );
    assert_eq!(snap.actions & VAULT_CAMERA_ACTION_RUN, 0);
    assert_eq!(resumed.wake_ms, CAMERA_START_MS);
}

#[test]
fn ordinary_failures_and_cancels_release_for_the_next_reserve() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);

    // Work failure without the cleanup-fault fact is an ordinary close.
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let failed = at(LIFECYCLE_CAMERA_WORK_FAILED, 10, FRONT, camera);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.refusal, VaultNativeStatus::Unavailable as u32);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_NONE);
    complete_close(camera, 11, true, true);
    let next_work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let next = reserve_ok(next_work, VAULT_CAMERA_PURPOSE_UNIFIED, 8);
    assert_eq!(next, 2);

    // Cancelling while reserved (before START) is ordinary and releases.
    reset_slot();
    let work = live_work(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS);
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, 71);
    let snap = crate::vault_camera_snapshot(camera);
    assert!(close_owned_at(
        work,
        snap.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_CLOSING
    );
    complete_close(camera, 20, false, true);
    let next_work = live_work(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS);
    let next = reserve_ok(next_work, VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, 72);
    assert_eq!(next, 2);

    // Cancelling during STARTING also releases; a late OPENED/STREAMING stays ignored.
    reset_slot();
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 81);
    let snap = crate::vault_camera_snapshot(camera);
    assert!(close_owned_at(
        work,
        snap.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    for (event, now) in [
        (LIFECYCLE_CAMERA_OPENED, 1),
        (LIFECYCLE_CAMERA_STREAMING, 2),
    ] {
        assert_eq!(at(event, now, FRONT, camera).status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_camera_snapshot(camera).actions,
            0,
            "no action is created after close"
        );
    }
    complete_close(camera, 30, true, true);
    let next_work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let next = reserve_ok(next_work, VAULT_CAMERA_PURPOSE_UNIFIED, 82);
    assert_eq!(next, 2);
}

#[test]
fn cleanup_fault_is_sticky_against_reset_lock_background_and_new_scan() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);

    let faulted = at(
        LIFECYCLE_CAMERA_WORK_FAILED,
        10,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        camera,
    );
    assert_eq!(faulted.status, VaultNativeStatus::Ok);
    assert_eq!(faulted.wake_ms, 0, "a cleanup fault keeps no timer");
    assert_ne!(faulted.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLEANUP_FAULT);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_CLEANUP);
    assert_eq!(snap.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(ack_at(camera, 10).status, VaultNativeStatus::Ok);
    let hour_later = at(LIFECYCLE_WAKE, 3_600_010, FRONT, 0);
    assert_eq!(hour_later.status, VaultNativeStatus::Ok);
    assert_eq!(
        hour_later.wake_ms, 0,
        "acknowledged cleanup fault still has no timer"
    );
    assert_ne!(
        hour_later.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0
    );

    // The faulted slot refuses a new reserve even while foreground admission
    // itself is still OK, and even after the full cleanup sequence.
    with_owner(|owner| {
        assert_eq!(
            register(owner, 99, VAULT_CAMERA_PURPOSE_UNIFIED),
            Err(VaultNativeStatus::Internal)
        );
    });
    let refused = reserve_at(99, 991, 10);
    assert_eq!(
        (refused.status, refused.reply, refused.ticket),
        (VaultNativeStatus::Ok, LIFECYCLE_REPLY_STORAGE, 0)
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_HIDDEN, 11, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 12, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_RELEASED, 13, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLEANUP_FAULT);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_CLEANUP);
    assert_eq!(snap.ticket, camera);

    // Even the full cleanup sequence and ordinary lifecycle events never clear it.
    for (event, now, facts) in [
        (LIFECYCLE_ACTIVE, 20, FRONT),
        (LIFECYCLE_INACTIVE, 21, FRONT),
        (LIFECYCLE_BACKGROUND, 22, FRONT),
        (LIFECYCLE_WAKE, 24, FRONT),
        (LIFECYCLE_DETACHED, 25, FRONT),
    ] {
        let result = at(event, now, facts, 1);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_camera_snapshot(camera).fault,
            VAULT_CAMERA_FAULT_CLEANUP
        );
    }
    foreground_at(30);
    let refused = reserve_at(99, 991, 30);
    assert_eq!(
        (refused.status, refused.ticket, refused.reply != 0),
        (VaultNativeStatus::Ok, 0, true)
    );
    let locked = at(LIFECYCLE_LOCK_NOW, 31, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).fault,
        VAULT_CAMERA_FAULT_CLEANUP
    );
}

#[test]
fn cleanup_fault_reports_the_slot_purpose_work_fault() {
    use crate::viewing_api::private_work::{
        VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_SIGNING_ROUND, VAULT_WORK_UNIFIED_SCAN,
    };
    let _guard = crate::global_c_abi_test_guard();
    for (purpose, kind, other) in [
        (
            VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS,
            VAULT_WORK_ADDRESS_SCAN,
            VAULT_WORK_UNIFIED_SCAN,
        ),
        (
            VAULT_CAMERA_PURPOSE_UNIFIED,
            VAULT_WORK_UNIFIED_SCAN,
            VAULT_WORK_SIGNING_ROUND,
        ),
        (
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            VAULT_WORK_SIGNING_ROUND,
            VAULT_WORK_ADDRESS_SCAN,
        ),
    ] {
        reset_slot();
        let ticket = crate::vault_work_begin(kind);
        assert_ne!(ticket, 0);
        let camera = streaming(ticket, purpose, 7);
        let faulted = at(
            LIFECYCLE_CAMERA_WORK_FAILED,
            10,
            FRONT | VAULT_FACT_CLEANUP_FAULT,
            camera,
        );
        assert_eq!(faulted.status, VaultNativeStatus::Ok);
        assert_eq!(faulted.wake_ms, 0);
        assert_eq!(
            crate::vault_work_faults(),
            1 << kind,
            "the fault names the slot purpose's work kind"
        );
        assert_eq!(
            crate::vault_work_begin(other),
            0,
            "the latched fault refuses other private work"
        );
    }
}

#[test]
fn handoff_fault_needs_full_proof_and_handoff_keeps_two_purposes_closed() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let snap = crate::vault_camera_snapshot(camera);
    let epoch = snap.consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_FENCING);
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_FENCE);
    assert_eq!(ack_at(camera, 10).status, VaultNativeStatus::Ok);
    let fenced = at(LIFECYCLE_CAMERA_FENCED, 11, FRONT, camera);
    assert_eq!(fenced.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_FENCED
    );

    // Rebind moves the consumer epoch, but neither old nor new purpose opens
    // ingress during HANDOFF.
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_HANDOFF);
    assert_eq!(snap.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_eq!(snap.consumer_epoch, epoch + 1);
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_REBIND);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            None
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            None
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch)
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch + 1)
        ));
    });
    let rebound = at(LIFECYCLE_CAMERA_REBOUND, 12, FRONT, camera);
    assert_eq!(rebound.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_camera_snapshot(camera).actions, 0);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_HANDOFF
    );

    // Selection seen opens only the new purpose/epoch.
    assert!(with_owner(|owner| selection_seen(owner, work, epoch + 1)));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_ACTIVE);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            None
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch)
        ));
        assert!(frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch + 1)
        ));
        assert!(!frame_admitted(
            owner,
            2,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch + 1)
        ));
    });
    // A former owner epoch cannot close the selected capture.
    let snap = crate::vault_camera_snapshot(camera);
    assert!(!close_owned_at(work, epoch, VaultNativeStatus::Ok));
    assert!(!close_owned_at(
        2,
        snap.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_ACTIVE
    );

    reset_slot();
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 71);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(
        at(LIFECYCLE_CAMERA_FENCED, 3, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    let failed = at(LIFECYCLE_CAMERA_WORK_FAILED, 4, FRONT, camera);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_HANDOFF_FAULT);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_HANDOFF);
    assert_eq!(snap.refusal, VaultNativeStatus::Unavailable as u32);
    assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert!(failed.wake_ms > 1 && failed.wake_ms <= CAMERA_CLOSE_WAKE_MAX_MS);

    // No release before closed, then hidden, then release_host, then RELEASED.
    let premature = at(LIFECYCLE_CAMERA_RELEASED, 5, FRONT, camera);
    assert_eq!(premature.status, VaultNativeStatus::Pending);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_HANDOFF_FAULT
    );
    let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 6, FRONT, camera);
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_HANDOFF_FAULT
    );
    let hidden = at(LIFECYCLE_CAMERA_HIDDEN, 7, FRONT, camera);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RELEASING);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_HANDOFF);
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_RELEASE_HOST);
    assert_eq!(
        at(LIFECYCLE_CAMERA_RELEASED, 8, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
    let next_work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let next = reserve_ok(next_work, VAULT_CAMERA_PURPOSE_UNIFIED, 72);
    assert_eq!(next, 2);
}

#[test]
fn work_failed_during_paused_handoff_is_a_handoff_fault() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(ack_at(camera, 10).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_CAMERA_FENCED, 11, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    assert_eq!(
        at(LIFECYCLE_INACTIVE, 12, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_PAUSED
    );
    let failed = at(LIFECYCLE_CAMERA_WORK_FAILED, 13, FRONT, camera);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert!(failed.wake_ms > 1 && failed.wake_ms <= CAMERA_CLOSE_WAKE_MAX_MS);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_HANDOFF_FAULT);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_HANDOFF);
    assert_eq!(snap.refusal, VaultNativeStatus::Unavailable as u32);
}

#[test]
fn close_cancels_pending_actions_and_disposed_counts_as_hidden() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    // Pending actions exist before the close.
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(ack_at(camera, 0).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_CAMERA_OPENED, 1, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let streamed = at(LIFECYCLE_CAMERA_STREAMING, 2, FRONT, camera);
    assert_ne!(streamed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    let before = crate::vault_camera_snapshot(camera);
    assert_ne!(before.actions, 0);

    let snap = crate::vault_camera_snapshot(camera);
    assert!(close_owned_at(
        work,
        snap.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    let closing = at(LIFECYCLE_CAMERA_WORK_FAILED, 3, FRONT, camera);
    assert_ne!(closing.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let after = crate::vault_camera_snapshot(camera);
    assert_eq!(after.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(after.actions, 0);
    assert!(after.revision > before.revision);

    // Old action ack is ignored; even the newer revision cannot reopen actions.
    let old = ack_revision(camera, before.revision, 4);
    assert_eq!(old.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_camera_snapshot(camera).actions, 0);
    let newer = ack_at(camera, 5);
    assert_eq!(newer.status, VaultNativeStatus::Ok);
    assert_eq!(
        newer.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        LIFECYCLE_EFFECT_CAMERA_CLOSE
    );

    // DISPOSED counts as hidden; host release follows physical close.
    assert_eq!(
        at(LIFECYCLE_CAMERA_DISPOSED, 6, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 7, FRONT, camera);
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RELEASING);
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_RELEASE_HOST);
    assert_eq!(
        at(LIFECYCLE_CAMERA_RELEASED, 8, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
}

#[test]
fn registered_no_view_and_foreign_events_and_equal_ids() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    // A flow can register without creating a view; closing it stays in Rust.
    register_slot(11, VAULT_CAMERA_PURPOSE_UNIFIED);
    let registered = crate::vault_camera_snapshot(0);
    assert_eq!(registered.phase, VAULT_CAMERA_PHASE_REGISTERED);
    assert_eq!(registered.ticket, 0);
    assert!(with_owner(|owner| close_owned(
        owner,
        11,
        0,
        VaultNativeStatus::Ok
    )));
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
    // Closing a registered slot with the wrong ticket does nothing.
    register_slot(12, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert!(!with_owner(|owner| close_owned(
        owner,
        11,
        0,
        VaultNativeStatus::Ok
    )));
    assert_eq!(
        crate::vault_camera_snapshot(0).phase,
        VAULT_CAMERA_PHASE_REGISTERED
    );
    assert!(with_owner(|owner| close_owned(
        owner,
        12,
        0,
        VaultNativeStatus::Ok
    )));
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
    // After closing, a fresh slot is accepted.
    register_slot(13, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(
        crate::vault_camera_snapshot(0).phase,
        VAULT_CAMERA_PHASE_REGISTERED
    );

    reset_slot();
    // A camera id and a work ticket may have the same number; camera events
    // are a separate namespace from the lifecycle/flow events.
    let work = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(work, 0);
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    let reserved = reserve_at(work, 71, 0);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    let camera = reserved.ticket;
    assert_eq!(camera, 1);
    assert_eq!(camera, work);
    for event in [
        LIFECYCLE_CAMERA_START,
        LIFECYCLE_CAMERA_OPENED,
        LIFECYCLE_CAMERA_STREAMING,
        LIFECYCLE_CAMERA_FENCED,
        LIFECYCLE_CAMERA_REBOUND,
        LIFECYCLE_CAMERA_RELEASED,
        LIFECYCLE_CAMERA_DISPOSED,
        LIFECYCLE_CAMERA_CAPTURE_CLOSED,
        LIFECYCLE_CAMERA_HIDDEN,
        LIFECYCLE_CAMERA_WORK_FAILED,
        LIFECYCLE_CAMERA_EFFECTS_DONE,
    ] {
        assert!((57..=67).contains(&event));
        assert!(![33, 37, 39, 40].contains(&event));
    }
    assert_eq!(
        at(LIFECYCLE_CAMERA_START, 0, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_OPENED, 2, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_OPENED
    );

    // A foreign id is ignored without changing the slot or starting a new one.
    let before = crate::vault_camera_snapshot(camera);
    let foreign = at(LIFECYCLE_CAMERA_STREAMING, 3, FRONT, 999);
    assert_eq!(foreign.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(crate::vault_camera_snapshot(camera), before);
    // A stale duplicate after release cannot affect the next camera id.
    assert!(close_owned_at(
        work,
        before.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    complete_close(camera, 10, true, true);
    assert_eq!(crate::vault_work_end(work), VaultNativeStatus::Ok);
    foreground_at(20);
    let next_work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let next = reserve_ok(next_work, VAULT_CAMERA_PURPOSE_UNIFIED, 72);
    assert_eq!(next, 2);
    let stale = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 21, FRONT, camera);
    assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(
        crate::vault_camera_snapshot(next).phase,
        VAULT_CAMERA_PHASE_RESERVED
    );
}

#[test]
fn lost_reserve_delivery_resends_and_undelivered_close_survives_unrelated_event() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    let reserved = reserve_at(work, 51, 0);
    assert_eq!(reserved.ticket, 1);
    // The reserve reply was lost on the native side.
    with_owner(undelivered);
    let active = at(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    assert_ne!(active.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    let snap = crate::vault_camera_snapshot(0);
    assert_eq!(snap.ticket, 1);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RESERVED);
    assert_eq!(ack_at(1, 3).status, VaultNativeStatus::Ok);
    let next = at(LIFECYCLE_ACTIVE, 4, FRONT, 0);
    assert_eq!(next.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
}

#[test]
fn start_then_background_before_first_frame_has_no_first_frame_and_waits_for_close() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(ack_at(camera, 0).status, VaultNativeStatus::Ok);
    let background = at(LIFECYCLE_BACKGROUND, 1, FRONT, 0);
    assert_eq!(background.status, VaultNativeStatus::Ok);
    assert_ne!(
        background.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0
    );
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.actions, 0);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_NONE);
    for (event, now) in [
        (LIFECYCLE_CAMERA_OPENED, 2),
        (LIFECYCLE_CAMERA_STREAMING, 3),
    ] {
        let late = at(event, now, FRONT, camera);
        assert_eq!(late.status, VaultNativeStatus::Ok);
        assert_ne!(late.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
        let snap = crate::vault_camera_snapshot(camera);
        assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
        assert_eq!(snap.actions & VAULT_CAMERA_ACTION_FIRST_FRAME, 0);
    }
    let wake = at(LIFECYCLE_WAKE, 4, FRONT, 0);
    assert!(wake.wake_ms > 1 && wake.wake_ms <= CAMERA_CLOSE_WAKE_MAX_MS);
    assert_ne!(wake.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
}

#[test]
fn pause_during_fence_resumes_to_fenced_and_reject_former_owner_epoch() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(ack_at(camera, 3).status, VaultNativeStatus::Ok);
    let paused = at(LIFECYCLE_INACTIVE, 4, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_ne!(snap.actions & VAULT_CAMERA_ACTION_PAUSE, 0);
    assert_eq!(ack_at(camera, 5).status, VaultNativeStatus::Ok);
    // The last fragment's fence completion arrives during the pause and is kept.
    let fenced = at(LIFECYCLE_CAMERA_FENCED, 6, FRONT, camera);
    assert_eq!(fenced.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_PAUSED
    );
    let resumed = at(LIFECYCLE_ACTIVE, 7, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_FENCED
    );
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_HANDOFF);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH | VAULT_CAMERA_ACTION_REBIND,
        "a resumed capture keeps RESUME pending across handoff"
    );
    // A former ticket cannot fence, handoff, select or close.
    let new_epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(!with_owner(|owner| fence(owner, 2, new_epoch)));
    assert!(!with_owner(|owner| handoff(
        owner,
        2,
        new_epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    assert!(!with_owner(|owner| selection_seen(owner, 2, new_epoch)));
}

#[test]
fn fence_during_pause_keeps_pause_pending() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let paused = at(LIFECYCLE_INACTIVE, 100, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH | VAULT_CAMERA_ACTION_FENCE,
        "a fence during pause keeps PAUSE pending"
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_FENCED, 101, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH
    );
}

#[test]
fn fence_after_resume_keeps_resume_pending() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let paused = at(LIFECYCLE_INACTIVE, 100, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert_eq!(ack_at(camera, 101).status, VaultNativeStatus::Ok);
    let resumed = at(LIFECYCLE_ACTIVE, 102, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    // The frame queue fences before native reads the snapshot.
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_FENCING);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH | VAULT_CAMERA_ACTION_FENCE,
        "a fence right after ACTIVE keeps RESUME pending"
    );
}

#[test]
fn handoff_and_selection_seen_survive_pause_and_require_rebound() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(
        at(LIFECYCLE_CAMERA_FENCED, 1, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let paused = at(LIFECYCLE_INACTIVE, 2, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    // Ingress stays closed until the rebound completion arrives, even when the
    // acknowledgement itself arrives during the pause.
    assert!(with_owner(|owner| selection_seen(owner, work, epoch + 1)));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_eq!(snap.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_eq!(snap.consumer_epoch, epoch + 1);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch + 1)
        ));
    });
    let rebound = at(LIFECYCLE_CAMERA_REBOUND, 3, FRONT, camera);
    assert_eq!(rebound.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH
    );
    let resumed = at(LIFECYCLE_ACTIVE, 4, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_ACTIVE);
    assert_eq!(snap.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_eq!(snap.consumer_epoch, epoch + 1);
    with_owner(|owner| {
        assert!(frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(epoch + 1)
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(epoch)
        ));
    });
}

#[test]
fn selection_acknowledgement_before_rebound_opens_on_rebound() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(
        at(LIFECYCLE_CAMERA_FENCED, 1, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    let new_epoch = epoch + 1;
    assert!(with_owner(|owner| selection_seen(owner, work, new_epoch)));
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(
        snap.phase, VAULT_CAMERA_PHASE_HANDOFF,
        "ingress stays closed until REBOUND arrives"
    );
    assert_eq!(snap.actions, VAULT_CAMERA_ACTION_REBIND);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(new_epoch)
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(epoch)
        ));
    });
    assert_eq!(
        at(LIFECYCLE_CAMERA_REBOUND, 2, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_ACTIVE);
    assert_eq!(snap.actions, 0);
    with_owner(|owner| {
        assert!(frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
            Some(new_epoch)
        ));
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(epoch)
        ));
    });
}

#[test]
fn automatic_lock_and_background_drop_a_registered_slot_without_a_view() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(
        crate::vault_camera_snapshot(0).phase,
        VAULT_CAMERA_PHASE_REGISTERED
    );
    let locked = at(LIFECYCLE_LOCK_NOW, 10, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(
        crate::vault_camera_snapshot(0).phase,
        VAULT_CAMERA_PHASE_REGISTERED
    );

    reset_slot();
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    let background = at(LIFECYCLE_BACKGROUND, 11, FRONT, 0);
    assert_eq!(background.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_eq!(
        crate::vault_camera_snapshot(0).phase,
        VAULT_CAMERA_PHASE_REGISTERED
    );
}

#[test]
fn start_while_inactive_is_refused_without_run_action_or_budget() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 71);
    let inactive = at(LIFECYCLE_INACTIVE, 1, FRONT, 0);
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    let refused = at(LIFECYCLE_CAMERA_START, 2, VAULT_FACT_DEVICE_SAFE, camera);
    assert_eq!(refused.status, VaultNativeStatus::ViewingStale);
    assert_eq!(refused.wake_ms, 0);
    assert_eq!(refused.scan_commands(), 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RESERVED);
    assert_eq!(snap.actions, 0);
    assert_eq!(snap.revision, 1);
    foreground_at(3);
    let started = at(LIFECYCLE_CAMERA_START, 4, FRONT, camera);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_STARTING
    );
    assert_eq!(started.wake_ms, CAMERA_START_MS);
}

#[test]
fn refused_start_resends_on_return_to_foreground_and_accepts_start_again() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 71);
    let inactive = at(LIFECYCLE_INACTIVE, 1, FRONT, 0);
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    let refused = at(LIFECYCLE_CAMERA_START, 2, VAULT_FACT_DEVICE_SAFE, camera);
    assert_eq!(refused.status, VaultNativeStatus::ViewingStale);
    assert_eq!(refused.scan_commands(), 0);
    assert_eq!(refused.wake_ms, 0);
    let beyond = at(LIFECYCLE_WAKE, 100_000, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(beyond.scan_commands(), 0);
    assert_eq!(beyond.wake_ms, 0);
    let returned = at(LIFECYCLE_ACTIVE, 100_001, FRONT, 0);
    assert_eq!(returned.status, VaultNativeStatus::Ok);
    assert_ne!(
        returned.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED,
        0,
        "returning to the foreground asks native to read the reserved snapshot again"
    );
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_RESERVED);
    assert_eq!(snap.actions, 0);
    assert_eq!(
        ack_revision(camera, snap.revision, 100_002).status,
        VaultNativeStatus::Ok
    );
    let started = at(LIFECYCLE_CAMERA_START, 100_003, FRONT, camera);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_STARTING
    );
    assert_eq!(started.wake_ms, CAMERA_START_MS);
}

#[test]
fn acknowledged_close_that_fails_reports_cleanup_fault_cover_and_stays_closed_for_slot() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let snap = crate::vault_camera_snapshot(camera);
    assert!(close_owned_at(
        work,
        snap.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    assert_eq!(ack_at(camera, 10).status, VaultNativeStatus::Ok);
    let failed = at(
        LIFECYCLE_CAMERA_WORK_FAILED,
        11,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        camera,
    );
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    assert_eq!(failed.wake_ms, 0);
    assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_COVER, 0);
    assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_RETIRE, 0);
    assert_eq!(crate::vault_work_faults(), 1 << VAULT_WORK_UNIFIED_SCAN);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLEANUP_FAULT);
    assert_eq!(snap.fault, VAULT_CAMERA_FAULT_CLEANUP);
    assert_eq!(snap.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(at(LIFECYCLE_WAKE, 12, FRONT, 0).wake_ms, 0);
    let refused = reserve_at(work, 99, 13);
    assert_eq!(
        (refused.status, refused.reply, refused.ticket),
        (VaultNativeStatus::Ok, LIFECYCLE_REPLY_STORAGE, 0)
    );
}

#[test]
fn destroy_during_start_closes_and_ignores_late_physical_callbacks() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = started(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let disposed = at(LIFECYCLE_CAMERA_DISPOSED, 1, FRONT, camera);
    assert_eq!(disposed.status, VaultNativeStatus::Ok);
    assert_ne!(disposed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert!(disposed.wake_ms > 1 && disposed.wake_ms <= CAMERA_CLOSE_WAKE_MAX_MS);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.actions, 0);
    for (event, now) in [
        (LIFECYCLE_CAMERA_OPENED, 2),
        (LIFECYCLE_CAMERA_STREAMING, 3),
    ] {
        let late = at(event, now, FRONT, camera);
        assert_eq!(late.status, VaultNativeStatus::Ok);
        assert_eq!(crate::vault_camera_snapshot(camera).actions, 0);
    }
    let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 4, FRONT, camera);
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_RELEASING
    );
    assert_eq!(
        crate::vault_camera_snapshot(camera).actions,
        VAULT_CAMERA_ACTION_RELEASE_HOST
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_RELEASED, 5, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(0),
        VaultCameraSnapshot::default()
    );
}

#[test]
fn close_wake_steps_up_and_acknowledgement_ends_the_timer() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let locked = at(LIFECYCLE_LOCK_NOW, 50, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(locked.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
    assert_ne!(locked.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let wake_one = at(LIFECYCLE_WAKE, 150, FRONT, 0);
    assert!(wake_one.wake_ms > locked.wake_ms);
    let wake_two = at(LIFECYCLE_WAKE, 350, FRONT, 0);
    assert!(wake_two.wake_ms > wake_one.wake_ms);
    assert!(wake_two.wake_ms <= CAMERA_CLOSE_WAKE_MAX_MS);
    // Acknowledging the close effect stops the timer, while CLOSE still repeats
    // until physical capture closed.
    let acked = ack_at(camera, 400);
    assert_eq!(acked.status, VaultNativeStatus::Ok);
    assert_ne!(acked.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    with_owner(|owner| {
        assert_eq!(owner.scans.camera.wake(500), None);
        assert_ne!(
            owner.scans.camera.pending_effects() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
            0
        );
    });
    let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 501, FRONT, camera);
    assert_eq!(closed.wake_ms, 0);
    assert_eq!(closed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
}

#[test]
fn pending_camera_effects_and_wake_reach_every_direct_entry() {
    let _guard = crate::global_c_abi_test_guard();
    let closing = || {
        reset_slot();
        let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
        let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
        let closed = at(LIFECYCLE_CAMERA_WORK_FAILED, 50, FRONT, camera);
        assert_ne!(closed.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
        assert_eq!(closed.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
        (work, camera)
    };

    closing();
    let lifecycle = at(LIFECYCLE_ACTIVE, 60, FRONT, 0);
    assert_ne!(lifecycle.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(lifecycle.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    closing();
    let address = at(
        crate::viewing_api::address_flow::LIFECYCLE_SCAN_CANCEL,
        60,
        FRONT,
        999,
    );
    assert_eq!(address.status, VaultNativeStatus::InvalidHandle);
    assert_ne!(address.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(address.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    closing();
    let unified = at(LIFECYCLE_UNIFIED_CANCEL, 60, FRONT, 999);
    assert_eq!(unified.status, VaultNativeStatus::InvalidHandle);
    assert_ne!(unified.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(unified.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    closing();
    let permission = at(
        crate::viewing_api::camera_permission::LIFECYCLE_PERMISSION_GRANTED,
        60,
        FRONT,
        999,
    );
    assert_ne!(
        permission.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0
    );
    assert_eq!(permission.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    let (work, _) = closing();
    let reserved = crate::vault_camera_reserve(work, 999, 60, FRONT);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    assert_eq!(reserved.reply, LIFECYCLE_REPLY_BUSY);
    assert_ne!(reserved.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(reserved.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    closing();
    // SAFETY: A null pointer with zero length is never read.
    let address_frame = unsafe { crate::vault_flow_fragment(0, std::ptr::null(), 0) };
    assert_ne!(
        address_frame.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0
    );
    assert_eq!(address_frame.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    closing();
    let report = crate::vault_unified_report(999, 1, 0, 0);
    assert_eq!(report.status, VaultNativeStatus::InvalidHandle);
    assert_ne!(report.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(report.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);

    closing();
    let empty: [u8; 0] = [];
    // SAFETY: Empty slices with zero lengths are never read.
    let selected =
        unsafe { crate::vault_flow_selected_event(999, empty.as_ptr(), 0, empty.as_ptr(), 0, 0) };
    assert_eq!(selected.status, VaultNativeStatus::InvalidInput);
    assert_ne!(selected.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(selected.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
}

#[test]
fn camera_follow_runs_last_after_unified_follow() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let _camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    crate::viewing_api::unified_flow::close_camera_after_follow_for_test();
    let event = at(LIFECYCLE_ACTIVE, 20, FRONT, 0);
    assert_eq!(event.status, VaultNativeStatus::Ok);
    assert_ne!(event.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(event.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
}

#[test]
fn poisoned_owner_without_a_slot_keeps_camera_event_and_reserve_close_answers() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let panic = std::panic::catch_unwind(|| {
        let _owner = crate::viewing_api::owner().lock().unwrap();
        panic!("poison the viewing owner for this test");
    });
    assert!(panic.is_err());
    let event = at(LIFECYCLE_CAMERA_START, 1, FRONT, 1);
    assert_eq!(event.status, VaultNativeStatus::Internal);
    assert_ne!(event.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let follow = at(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    assert_eq!(follow.status, VaultNativeStatus::Internal);
    assert_eq!(
        follow.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0,
        "follow must not invent a close effect without a held slot"
    );
    let reserve = crate::vault_camera_reserve(1, 7, 3, FRONT);
    assert_eq!(reserve.status, VaultNativeStatus::Internal);
    assert_ne!(reserve.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
}

#[test]
fn poisoned_owner_with_a_held_slot_requests_the_close_effect() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let panic = std::panic::catch_unwind(|| {
        let _owner = crate::viewing_api::owner().lock().unwrap();
        panic!("poison the viewing owner for this test");
    });
    assert!(panic.is_err());
    let event = at(LIFECYCLE_CAMERA_WORK_FAILED, 20, FRONT, camera);
    assert_eq!(event.status, VaultNativeStatus::Internal);
    assert_ne!(event.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let follow = at(LIFECYCLE_USER_LOCK, 21, FRONT, 0);
    assert_eq!(follow.status, VaultNativeStatus::Internal);
    assert_ne!(follow.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert!(
        crate::viewing_api::cleanup_lock()
            .scans
            .camera
            .slot
            .as_ref()
            .is_some_and(|slot| slot.live()),
        "terminal erase keeps the held slot"
    );
}

#[test]
fn user_lock_and_detached_close_a_held_camera() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let locked = at(LIFECYCLE_USER_LOCK, 10, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_ne!(locked.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    assert_eq!(locked.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.actions, 0);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(1)
        ));
    });
    assert_eq!(
        at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 11, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_CLOSED
    );

    for destroyed in [0, 1] {
        reset_slot();
        let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
        let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
        let detached = at(LIFECYCLE_DETACHED, 5, FRONT, destroyed);
        assert_eq!(detached.status, VaultNativeStatus::Ok);
        assert_ne!(detached.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
        assert_eq!(detached.wake_ms, CAMERA_CLOSE_WAKE_BASE_MS);
        let snap = crate::vault_camera_snapshot(camera);
        assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
        assert_eq!(snap.actions, 0);
        with_owner(|owner| {
            assert!(!frame_admitted(
                owner,
                work,
                VAULT_CAMERA_PURPOSE_UNIFIED,
                Some(1)
            ));
        });
    }
}

#[test]
fn lock_prevents_resume_and_frames_after_unsafe_device_state() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_UNIFIED);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let paused = at(LIFECYCLE_INACTIVE, 100, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_PAUSED
    );
    // Returning on an unsafe device locks and closes instead of resuming.
    let unsafe_return = at(LIFECYCLE_ACTIVE, 101, VAULT_FACT_FOREGROUND, 0);
    assert_eq!(unsafe_return.status, VaultNativeStatus::Ok);
    assert_ne!(
        unsafe_return.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0
    );
    assert_eq!(
        crate::vault_camera_snapshot(camera).phase,
        VAULT_CAMERA_PHASE_CLOSING
    );
    // A later safe return cannot reopen frames without a new start.
    let safe_return = at(LIFECYCLE_ACTIVE, 102, FRONT, 0);
    assert_eq!(safe_return.status, VaultNativeStatus::Ok);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_ne!(snap.phase, VAULT_CAMERA_PHASE_PAUSED);
    with_owner(|owner| {
        assert!(!frame_admitted(
            owner,
            work,
            VAULT_CAMERA_PURPOSE_UNIFIED,
            Some(1)
        ));
    });
}

#[test]
fn layout_header_and_fixture_constants_are_explicit() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(std::mem::size_of::<VaultCameraSnapshot>(), 40);
    assert_eq!(std::mem::align_of::<VaultCameraSnapshot>(), 8);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, ticket), 0);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, consumer_epoch), 8);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, phase), 16);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, purpose), 20);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, actions), 24);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, refusal), 28);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, revision), 32);
    assert_eq!(std::mem::offset_of!(VaultCameraSnapshot, fault), 36);
    let actions = [
        VAULT_CAMERA_ACTION_RUN,
        VAULT_CAMERA_ACTION_PAUSE,
        VAULT_CAMERA_ACTION_RESUME,
        VAULT_CAMERA_ACTION_FENCE,
        VAULT_CAMERA_ACTION_REBIND,
        VAULT_CAMERA_ACTION_FIRST_FRAME,
        VAULT_CAMERA_ACTION_TORCH,
        VAULT_CAMERA_ACTION_RELEASE_HOST,
    ];
    for (index, bit) in actions.iter().enumerate() {
        assert_eq!(*bit, 1 << index);
    }
    let header = include_str!("../../../include/vault_mobile.h")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    for declaration in [
        "typedef struct VaultCameraSnapshot { uint64_t ticket; /* camera id; zero without a capture */ uint64_t consumer_epoch; uint32_t phase; /* VAULT_CAMERA_PHASE_* */ uint32_t purpose; /* VAULT_CAMERA_PURPOSE_* */ uint32_t actions; /* ordered VAULT_CAMERA_ACTION_* bits */ uint32_t refusal; /* VaultNativeStatus value or 0 */ uint32_t revision; /* action revision acknowledged by CAMERA_EFFECTS_DONE */ uint32_t fault; /* VAULT_CAMERA_FAULT_* */ } VaultCameraSnapshot;",
        "VaultCameraSnapshot vault_camera_snapshot(uint64_t camera);",
        "VaultLifecycleResult vault_camera_reserve(uint64_t ticket, int64_t view_id, uint64_t now_ms, uint32_t facts);",
    ] {
        assert!(header.contains(declaration), "{declaration}");
    }
}

fn fixture_snapshot_json(snapshot: &VaultCameraSnapshot) -> String {
    format!(
        "{{\"ticket\": {}, \"consumerEpoch\": {}, \"phase\": {}, \"purpose\": {}, \"actions\": {}, \"refusal\": {}, \"fault\": {}}}",
        snapshot.ticket,
        snapshot.consumer_epoch,
        snapshot.phase,
        snapshot.purpose,
        snapshot.actions,
        snapshot.refusal,
        snapshot.fault
    )
}

fn fixture_result_json(result: &VaultLifecycleResult) -> String {
    let camera_effects =
        result.scan_commands() & (SCAN_SIGNAL_CAMERA_CHANGED | LIFECYCLE_EFFECT_CAMERA_CLOSE);
    format!(
        "{{\"status\": {}, \"effects\": {}, \"reply\": {}, \"flags\": {}, \"ticket\": {}, \"wakeMs\": {}}}",
        result.status as u32,
        camera_effects,
        result.reply,
        result.flags,
        result.ticket,
        result.wake_ms
    )
}

fn fixture_work() -> u64 {
    let work = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(work, 0);
    work
}

#[test]
fn revision_increases_after_every_action_or_close_change() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let reserved = crate::vault_camera_snapshot(camera).revision;
    assert!(reserved >= 1);
    let start = at(LIFECYCLE_CAMERA_START, 1, FRONT, camera);
    assert_eq!(start.status, VaultNativeStatus::Ok);
    let starting = crate::vault_camera_snapshot(camera).revision;
    assert!(starting > reserved, "START adds the run action");
    assert_eq!(ack_at(camera, 2).status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_camera_snapshot(camera).revision,
        starting,
        "acknowledgement clears actions without a new revision"
    );
    assert_eq!(
        at(LIFECYCLE_CAMERA_OPENED, 3, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let opened = crate::vault_camera_snapshot(camera).revision;
    assert_eq!(opened, starting, "OPENED changes no action");
    let streamed = at(LIFECYCLE_CAMERA_STREAMING, 4, FRONT, camera);
    assert_ne!(streamed.scan_commands() & SCAN_SIGNAL_CAMERA_CHANGED, 0);
    let streaming = crate::vault_camera_snapshot(camera).revision;
    assert!(
        streaming > opened,
        "STREAMING adds first-frame and torch actions"
    );
    assert_eq!(ack_at(camera, 5).status, VaultNativeStatus::Ok);
    let locked = at(LIFECYCLE_LOCK_NOW, 6, FRONT, 0);
    assert_ne!(locked.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    let closing = crate::vault_camera_snapshot(camera).revision;
    assert!(
        closing > streaming,
        "close cancels actions and advances the revision"
    );
}

#[test]
fn camera_fixture_matches_rust() {
    let _guard = crate::global_c_abi_test_guard();
    let mut cases = Vec::new();
    let mut push =
        |name: &str, event: Option<VaultLifecycleResult>, snapshot: VaultCameraSnapshot| {
            let event = event.map_or("null".to_owned(), |value| fixture_result_json(&value));
            cases.push(format!(
                "    {{\"name\": \"{name}\", \"event\": {event}, \"snapshot\": {}}}",
                fixture_snapshot_json(&snapshot)
            ));
        };

    reset_slot();
    let missing = reserve_at(41, 1, 0);
    push(
        "missing_registration",
        Some(missing),
        crate::vault_camera_snapshot(0),
    );

    reset_slot();
    let work = fixture_work();
    register_slot(work, VAULT_CAMERA_PURPOSE_UNIFIED);
    let reserved = reserve_at(work, 7, 0);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    push("reserved", Some(reserved), crate::vault_camera_snapshot(0));

    reset_slot();
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let start = at(LIFECYCLE_CAMERA_START, 100, FRONT, camera);
    push("start", Some(start), crate::vault_camera_snapshot(camera));
    push(
        "start_ack",
        Some(ack_at(camera, 101)),
        crate::vault_camera_snapshot(0),
    );
    let opened = at(LIFECYCLE_CAMERA_OPENED, 102, FRONT, camera);
    push("opened", Some(opened), crate::vault_camera_snapshot(camera));
    let streamed = at(LIFECYCLE_CAMERA_STREAMING, 103, FRONT, camera);
    push(
        "streaming",
        Some(streamed),
        crate::vault_camera_snapshot(camera),
    );
    let stale_revision = crate::vault_camera_snapshot(camera).revision;
    let acked = ack_at(camera, 104);
    push(
        "streaming_ack",
        Some(acked),
        crate::vault_camera_snapshot(camera),
    );
    push(
        "stale_ack",
        Some(ack_revision(camera, stale_revision.saturating_sub(1), 105)),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let inactive = at(LIFECYCLE_INACTIVE, 10, FRONT, 0);
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    let inactive_start = at(LIFECYCLE_CAMERA_START, 11, VAULT_FACT_DEVICE_SAFE, camera);
    push(
        "start_inactive",
        Some(inactive_start),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let paused = at(LIFECYCLE_INACTIVE, 105, FRONT, 0);
    assert_eq!(
        paused.scan_commands() & (LIFECYCLE_EFFECT_STOP | LIFECYCLE_EFFECT_IDLE_RESET),
        0,
        "a retained scan keeps no stop or idle reset"
    );
    push("paused", Some(paused), crate::vault_camera_snapshot(camera));

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(ack_at(camera, 20).status, VaultNativeStatus::Ok);
    let paused = at(LIFECYCLE_INACTIVE, 21, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    assert_eq!(ack_at(camera, 22).status, VaultNativeStatus::Ok);
    let fenced_while_paused = at(LIFECYCLE_CAMERA_FENCED, 23, FRONT, camera);
    push(
        "fenced_while_paused",
        Some(fenced_while_paused),
        crate::vault_camera_snapshot(camera),
    );
    let resumed_fenced = at(LIFECYCLE_ACTIVE, 24, FRONT, 0);
    push(
        "resumed_after_paused_fence",
        Some(resumed_fenced),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(
        at(LIFECYCLE_CAMERA_START, 0, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let paused_unacknowledged = at(LIFECYCLE_INACTIVE, 1, FRONT, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH
    );
    push(
        "paused_unacknowledged_run",
        Some(paused_unacknowledged),
        snap,
    );
    let resumed_unacknowledged = at(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RUN | VAULT_CAMERA_ACTION_TORCH
    );
    push(
        "resumed_unacknowledged_run",
        Some(resumed_unacknowledged),
        snap,
    );

    reset_slot();
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(
        at(LIFECYCLE_CAMERA_START, 0, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(ack_at(camera, 1).status, VaultNativeStatus::Ok);
    assert_eq!(
        at(LIFECYCLE_INACTIVE, 2, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(ack_at(camera, 3).status, VaultNativeStatus::Ok);
    let resumed_acknowledged = at(LIFECYCLE_ACTIVE, 4, FRONT, 0);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(
        snap.actions,
        VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH
    );
    push(
        "resumed_after_acknowledged_run",
        Some(resumed_acknowledged),
        snap,
    );

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let snap = crate::vault_camera_snapshot(camera);
    assert!(close_owned_at(
        work,
        snap.consumer_epoch,
        VaultNativeStatus::Ok
    ));
    let closed = at(LIFECYCLE_CAMERA_CAPTURE_CLOSED, 20, FRONT, camera);
    push("closed", Some(closed), crate::vault_camera_snapshot(camera));
    let hidden = at(LIFECYCLE_CAMERA_HIDDEN, 21, FRONT, camera);
    push(
        "releasing",
        Some(hidden),
        crate::vault_camera_snapshot(camera),
    );
    let released = at(LIFECYCLE_CAMERA_RELEASED, 22, FRONT, camera);
    push("released", Some(released), crate::vault_camera_snapshot(0));

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let detached = at(LIFECYCLE_DETACHED, 30, FRONT, 1);
    assert_ne!(detached.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    push(
        "detached_close",
        Some(detached),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let user_lock = at(LIFECYCLE_USER_LOCK, 30, FRONT, 0);
    assert_ne!(user_lock.scan_commands() & LIFECYCLE_EFFECT_CAMERA_CLOSE, 0);
    push(
        "user_lock_close",
        Some(user_lock),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let disposed = at(LIFECYCLE_CAMERA_DISPOSED, 30, FRONT, camera);
    push(
        "disposed_close",
        Some(disposed),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    assert_eq!(
        at(LIFECYCLE_CAMERA_START, 0, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    let disposed_during_start = at(LIFECYCLE_CAMERA_DISPOSED, 1, FRONT, camera);
    let snap = crate::vault_camera_snapshot(camera);
    assert_eq!(snap.phase, VAULT_CAMERA_PHASE_CLOSING);
    assert_eq!(snap.actions, 0);
    push("disposed_during_start", Some(disposed_during_start), snap);

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    assert!(with_owner(|owner| fence(owner, work, epoch)));
    assert_eq!(
        at(LIFECYCLE_CAMERA_FENCED, 40, FRONT, camera).status,
        VaultNativeStatus::Ok
    );
    assert!(with_owner(|owner| handoff(
        owner,
        work,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    let handoff_fault = at(LIFECYCLE_CAMERA_WORK_FAILED, 41, FRONT, camera);
    push(
        "handoff_fault",
        Some(handoff_fault),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = reserve_ok(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let start = at(LIFECYCLE_CAMERA_START, 0, FRONT, camera);
    assert_eq!(start.status, VaultNativeStatus::Ok);
    let timeout = at(LIFECYCLE_WAKE, CAMERA_START_MS, FRONT, 0);
    push(
        "start_timeout",
        Some(timeout),
        crate::vault_camera_snapshot(camera),
    );

    reset_slot();
    let work = fixture_work();
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_UNIFIED, 7);
    let cleanup = at(
        LIFECYCLE_CAMERA_WORK_FAILED,
        50,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        camera,
    );
    push(
        "cleanup_fault",
        Some(cleanup),
        crate::vault_camera_snapshot(camera),
    );

    let expected = format!(
        "{{\n  \"version\": 2,\n  \"events\": {{\"start\": {}, \"opened\": {}, \"streaming\": {}, \"fenced\": {}, \"rebound\": {}, \"released\": {}, \"disposed\": {}, \"captureClosed\": {}, \"hidden\": {}, \"workFailed\": {}, \"effectsDone\": {}}},\n  \"effects\": {{\"cameraChanged\": {}, \"cameraClose\": {}}},\n  \"facts\": {{\"cleanupFault\": {}}},\n  \"phases\": {{\"none\": {}, \"registered\": {}, \"reserved\": {}, \"starting\": {}, \"opened\": {}, \"streaming\": {}, \"paused\": {}, \"fencing\": {}, \"fenced\": {}, \"handoff\": {}, \"active\": {}, \"closing\": {}, \"closed\": {}, \"releasing\": {}, \"handoffFault\": {}, \"cleanupFault\": {}}},\n  \"purposes\": {{\"receiveAddress\": {}, \"unified\": {}, \"requestReview\": {}}},\n  \"actions\": {{\"run\": {}, \"pause\": {}, \"resume\": {}, \"fence\": {}, \"rebind\": {}, \"firstFrame\": {}, \"torch\": {}, \"releaseHost\": {}}},\n  \"faults\": {{\"none\": {}, \"handoff\": {}, \"cleanup\": {}}},\n  \"limits\": {{\"cameraStartMs\": {}, \"closeWakeBaseMs\": {}, \"closeWakeMaxMs\": {}}},\n  \"revisionRule\": \"strictly increases after every action or close change; acknowledgement does not change it\",\n  \"cases\": [\n{}\n  ]\n}}\n",
        LIFECYCLE_CAMERA_START,
        LIFECYCLE_CAMERA_OPENED,
        LIFECYCLE_CAMERA_STREAMING,
        LIFECYCLE_CAMERA_FENCED,
        LIFECYCLE_CAMERA_REBOUND,
        LIFECYCLE_CAMERA_RELEASED,
        LIFECYCLE_CAMERA_DISPOSED,
        LIFECYCLE_CAMERA_CAPTURE_CLOSED,
        LIFECYCLE_CAMERA_HIDDEN,
        LIFECYCLE_CAMERA_WORK_FAILED,
        LIFECYCLE_CAMERA_EFFECTS_DONE,
        SCAN_SIGNAL_CAMERA_CHANGED,
        LIFECYCLE_EFFECT_CAMERA_CLOSE,
        VAULT_FACT_CLEANUP_FAULT,
        VAULT_CAMERA_PHASE_NONE,
        VAULT_CAMERA_PHASE_REGISTERED,
        VAULT_CAMERA_PHASE_RESERVED,
        VAULT_CAMERA_PHASE_STARTING,
        VAULT_CAMERA_PHASE_OPENED,
        VAULT_CAMERA_PHASE_STREAMING,
        VAULT_CAMERA_PHASE_PAUSED,
        VAULT_CAMERA_PHASE_FENCING,
        VAULT_CAMERA_PHASE_FENCED,
        VAULT_CAMERA_PHASE_HANDOFF,
        VAULT_CAMERA_PHASE_ACTIVE,
        VAULT_CAMERA_PHASE_CLOSING,
        VAULT_CAMERA_PHASE_CLOSED,
        VAULT_CAMERA_PHASE_RELEASING,
        VAULT_CAMERA_PHASE_HANDOFF_FAULT,
        VAULT_CAMERA_PHASE_CLEANUP_FAULT,
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS,
        VAULT_CAMERA_PURPOSE_UNIFIED,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
        VAULT_CAMERA_ACTION_RUN,
        VAULT_CAMERA_ACTION_PAUSE,
        VAULT_CAMERA_ACTION_RESUME,
        VAULT_CAMERA_ACTION_FENCE,
        VAULT_CAMERA_ACTION_REBIND,
        VAULT_CAMERA_ACTION_FIRST_FRAME,
        VAULT_CAMERA_ACTION_TORCH,
        VAULT_CAMERA_ACTION_RELEASE_HOST,
        VAULT_CAMERA_FAULT_NONE,
        VAULT_CAMERA_FAULT_HANDOFF,
        VAULT_CAMERA_FAULT_CLEANUP,
        CAMERA_START_MS,
        CAMERA_CLOSE_WAKE_BASE_MS,
        CAMERA_CLOSE_WAKE_MAX_MS,
        cases.join(",\n")
    );
    let path =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/app/camera_v1.json");
    if std::env::var_os("VAULT_WRITE_ADAPTER_CONTRACTS").is_some() {
        std::fs::write(&path, &expected).unwrap();
    }
    assert_eq!(std::fs::read_to_string(path).unwrap(), expected);
}

fn boundary_vector(kind: &str) -> String {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/qr-transport-boundaries.tsv");
    let text = std::fs::read_to_string(path).unwrap();
    text.lines()
        .filter(|line| !line.starts_with('#'))
        .map(|line| line.split('\t').collect::<Vec<_>>())
        .find(|fields| fields.get(1) == Some(&kind))
        .map(|fields| fields[6].to_owned())
        .unwrap()
}

#[test]
fn shared_mixed_case_body_is_passed_unchanged_for_rust_to_refuse() {
    let _guard = crate::global_c_abi_test_guard();
    let mixed = boundary_vector("mixed_case");
    let lower = mixed.to_lowercase();
    let frame = normalize_frame(mixed.as_bytes());
    assert!(mixed.starts_with("ur:vv-round-request/"));
    assert_ne!(mixed, lower);
    assert_eq!(*frame.bytes, mixed.as_bytes());
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
        FrameAction::Submit
    );
    // The flow keeps the mixed-case bytes unchanged and refuses uppercase framing.
    assert!(frame.bytes.iter().any(u8::is_ascii_uppercase));
}

#[test]
fn upper_case_ur_keeps_non_ascii_and_raw_length() {
    for text in ["UR:K", "UR:İ"] {
        let frame = normalize_frame(text.as_bytes());
        assert!(frame.non_ascii);
        assert_eq!(frame.bytes.len(), text.len());
        assert_ne!(
            decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
            FrameAction::Submit
        );
    }
}

#[test]
fn shared_non_ascii_length_vector_cannot_reach_native_parsing() {
    let _guard = crate::global_c_abi_test_guard();
    let text = boundary_vector("non_ascii");
    assert_eq!(text.chars().count(), 1500);
    assert_eq!(text.len(), 4500);
    let frame = normalize_frame(text.as_bytes());
    assert!(!frame.empty && frame.non_ascii && !frame.bounded && frame.valid_utf8);
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_UNIFIED, &frame),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, &frame),
        FrameAction::Ignore
    );

    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let result = crate::vault_camera_frame(camera, epoch, text.as_ptr(), text.len());
    assert_eq!(result.status, VaultNativeStatus::Ok as u32);
    assert_eq!(result.outcome, VAULT_CAMERA_FRAME_FATAL);
    assert_eq!(result.error, VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME);
    assert_eq!(result.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_ne!(result.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            result.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    reset_slot();
}

#[test]
fn fragment_policy_distinguishes_resource_limits_from_malformed_input() {
    let _guard = crate::global_c_abi_test_guard();
    let cases = [
        (
            "ur:test-request/abcd",
            FrameAction::Submit,
            FrameAction::Submit,
            FrameAction::Submit,
        ),
        (
            "",
            FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME),
            FrameAction::Ignore,
            FrameAction::Ignore,
        ),
        (
            "ur:test-request/한",
            FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME),
            FrameAction::Unsupported,
            FrameAction::Ignore,
        ),
    ];
    for (text, request, unified, address) in cases {
        let frame = normalize_frame(text.as_bytes());
        assert_eq!(
            decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
            request,
            "{text:?}"
        );
        assert_eq!(
            decide_frame(VAULT_CAMERA_PURPOSE_UNIFIED, &frame),
            unified,
            "{text:?}"
        );
        assert_eq!(
            decide_frame(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, &frame),
            address,
            "{text:?}"
        );
    }
    let at_limit = "a".repeat(vault_protocol::MAX_UR_FRAGMENT_BYTES);
    let over_limit = "a".repeat(vault_protocol::MAX_UR_FRAGMENT_BYTES + 1);
    let limit = normalize_frame(at_limit.as_bytes());
    let over = normalize_frame(over_limit.as_bytes());
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &limit),
        FrameAction::Submit
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_UNIFIED, &limit),
        FrameAction::Submit
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, &limit),
        FrameAction::Submit
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &over),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_UNIFIED, &over),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, &over),
        FrameAction::Ignore
    );
    let non_ascii_over = format!("{at_limit}é");
    let frame = normalize_frame(non_ascii_over.as_bytes());
    assert!(!frame.bounded && frame.non_ascii);
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_UNIFIED, &frame),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
    );
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS, &frame),
        FrameAction::Ignore
    );
}

#[test]
fn only_a_ur_drawn_in_uppercase_is_lowercased() {
    let _guard = crate::global_c_abi_test_guard();
    let frame = normalize_frame(b"UR:TEST-REQUEST/1-2/ABCD");
    assert_eq!(*frame.bytes, b"ur:test-request/1-2/abcd");
    for text in [
        "ur:test-request/ABCD",
        "Ur:TEST",
        "zcash:tmABC",
        "tmABC",
        "UR",
        "",
    ] {
        let frame = normalize_frame(text.as_bytes());
        assert_eq!(*frame.bytes, text.as_bytes(), "{text:?}");
    }
}

#[test]
fn shared_spend_sends_exact_bounded_raw_ur() {
    let _guard = crate::global_c_abi_test_guard();
    let fragment = b"ur:test-request/1-2/lpadamcscy";
    let frame = normalize_frame(fragment);
    assert_eq!(*frame.bytes, fragment);
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
        FrameAction::Submit
    );
    let at_limit = vec![b'a'; vault_protocol::MAX_UR_FRAGMENT_BYTES];
    let frame = normalize_frame(&at_limit);
    assert_eq!(*frame.bytes, at_limit);
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &frame),
        FrameAction::Submit
    );
    let over = vec![b'a'; vault_protocol::MAX_UR_FRAGMENT_BYTES + 1];
    assert_eq!(
        decide_frame(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, &normalize_frame(&over)),
        FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
    );
}

#[test]
fn frame_owner_gates_epoch_duplicate_backpressure_delivery_and_pause() {
    let _guard = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(crate::viewing_api::session::tests::payload().as_slice());
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(None);
    let camera = crate::vault_camera_snapshot(0).ticket;
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let duplicate_on_queue = |id, epoch, value: &[u8]| {
        // SAFETY: value remains borrowed and immutable throughout the call.
        unsafe { vault_camera_frame_duplicate(id, epoch, value.as_ptr(), value.len()) }
    };
    let first = b"unrelated";
    let wrong_epoch = crate::vault_camera_frame(camera, epoch + 1, first.as_ptr(), first.len());
    assert_eq!(
        (wrong_epoch.outcome, wrong_epoch.claim),
        (VAULT_CAMERA_FRAME_IGNORED, 0)
    );
    let missing_camera = crate::vault_camera_frame(camera + 9, epoch, first.as_ptr(), first.len());
    assert_eq!(
        (missing_camera.outcome, missing_camera.claim),
        (VAULT_CAMERA_FRAME_IGNORED, 0)
    );

    let first_result = crate::vault_camera_frame(camera, epoch, first.as_ptr(), first.len());
    assert_eq!(first_result.status, VaultNativeStatus::Ok as u32);
    assert_eq!(first_result.outcome, VAULT_CAMERA_FRAME_PROGRESS);
    assert_eq!(first_result.purpose, VAULT_CAMERA_PURPOSE_UNIFIED);
    assert_ne!(first_result.claim, 0);
    assert_ne!(
        first_result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_UNIFIED_FLOW,
        0
    );

    assert_eq!(duplicate_on_queue(camera, epoch, first), 0);
    let busy = crate::vault_camera_frame(camera, epoch, b"second".as_ptr(), 6);
    assert_eq!((busy.outcome, busy.claim), (VAULT_CAMERA_FRAME_BUSY, 0));
    assert_ne!(
        crate::vault_camera_frame_delivered(
            camera,
            first_result.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::InvalidInput as u32
    );
    // An old/foreign delivery claim never clears the live duplicate history.
    let stale_claim = crate::vault_camera_frame_delivered(
        camera,
        first_result.claim + 1,
        VAULT_CAMERA_FRAME_DELIVERY_DELIVERED,
    );
    assert_eq!(stale_claim, VaultNativeStatus::Ok as u32);

    assert_eq!(duplicate_on_queue(camera, epoch, first), 1);
    assert_eq!(duplicate_on_queue(camera + 1, epoch, first), 0);
    assert_eq!(duplicate_on_queue(camera, epoch + 1, first), 0);
    assert_eq!(duplicate_on_queue(camera, epoch, b"second"), 0);
    let duplicate = crate::vault_camera_frame(camera, epoch, first.as_ptr(), first.len());
    assert_eq!(
        (duplicate.outcome, duplicate.claim),
        (VAULT_CAMERA_FRAME_DUPLICATE, 0)
    );

    let second = b"second";
    let second_result = crate::vault_camera_frame(camera, epoch, second.as_ptr(), second.len());
    assert_eq!(second_result.outcome, VAULT_CAMERA_FRAME_PROGRESS);
    assert_ne!(second_result.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            second_result.claim,
            VAULT_CAMERA_FRAME_DELIVERY_FAILED
        ),
        VaultNativeStatus::Ok as u32
    );
    assert_eq!(duplicate_on_queue(camera, epoch, second), 0);
    let retry = crate::vault_camera_frame(camera, epoch, second.as_ptr(), second.len());
    assert_eq!(retry.outcome, VAULT_CAMERA_FRAME_PROGRESS);
    assert_ne!(retry.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            retry.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );

    let non_ascii = "한".as_bytes();
    let unsupported = crate::vault_camera_frame(camera, epoch, non_ascii.as_ptr(), non_ascii.len());
    assert_eq!(unsupported.outcome, VAULT_CAMERA_FRAME_UNSUPPORTED);
    assert_ne!(unsupported.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            unsupported.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );

    let paused = at(LIFECYCLE_INACTIVE, 100, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    let paused_frame = crate::vault_camera_frame(camera, epoch, first.as_ptr(), first.len());
    assert_eq!(
        (paused_frame.outcome, paused_frame.claim),
        (VAULT_CAMERA_FRAME_PAUSED, 0)
    );
    let resumed = at(LIFECYCLE_ACTIVE, 200, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    let after_resume = crate::vault_camera_frame(camera, epoch, first.as_ptr(), first.len());
    assert_eq!(after_resume.outcome, VAULT_CAMERA_FRAME_PROGRESS);
    assert_ne!(after_resume.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            after_resume.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    assert_eq!(
        crate::vault_camera_frame_delivered(camera, 0, 99),
        VaultNativeStatus::InvalidInput as u32
    );
    crate::viewing_api::unified_flow::test_cancel_and_end(ticket);
}

#[test]
fn address_frames_skip_non_ascii_and_measure_limit_in_utf8_bytes() {
    let _guard = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(crate::viewing_api::session::tests::payload().as_slice());
    let ticket = crate::vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    let started = at(
        crate::viewing_api::address_flow::LIFECYCLE_SCAN_START,
        1,
        FRONT,
        ticket,
    );
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let camera = crate::viewing_api::camera::test_start_flow_camera(
        ticket,
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS,
    );
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let skipped = crate::vault_camera_frame(camera, epoch, "한".as_ptr(), "한".len());
    assert_eq!(
        (skipped.outcome, skipped.claim),
        (VAULT_CAMERA_FRAME_IGNORED, 0)
    );
    let too_long = "a".repeat(vault_protocol::MAX_UR_FRAGMENT_BYTES + 1);
    let skipped = crate::vault_camera_frame(camera, epoch, too_long.as_ptr(), too_long.len());
    assert_eq!(
        (skipped.outcome, skipped.claim),
        (VAULT_CAMERA_FRAME_IGNORED, 0)
    );
    let invalid = b"unrelated";
    let progress = crate::vault_camera_frame(camera, epoch, invalid.as_ptr(), invalid.len());
    assert_eq!(progress.outcome, VAULT_CAMERA_FRAME_PROGRESS);
    assert_ne!(progress.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            progress.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    let duplicate = crate::vault_camera_frame(camera, epoch, invalid.as_ptr(), invalid.len());
    assert_eq!(
        (duplicate.outcome, duplicate.claim),
        (VAULT_CAMERA_FRAME_DUPLICATE, 0)
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn request_review_frames_are_fatal_before_round_lookup_and_keep_delivery_claims() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let non_ascii = "song한".as_bytes();
    let invalid = crate::vault_camera_frame(camera, epoch, non_ascii.as_ptr(), non_ascii.len());
    assert_eq!(invalid.outcome, VAULT_CAMERA_FRAME_FATAL);
    assert_eq!(invalid.error, VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME);
    assert_eq!(invalid.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_ne!(invalid.claim, 0);
    let busy = crate::vault_camera_frame(camera, epoch, b"a".as_ptr(), 1);
    assert_eq!((busy.outcome, busy.claim), (VAULT_CAMERA_FRAME_BUSY, 0));
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            invalid.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    let too_long = vec![b'a'; vault_protocol::MAX_UR_FRAGMENT_BYTES + 1];
    let oversize = crate::vault_camera_frame(camera, epoch, too_long.as_ptr(), too_long.len());
    assert_eq!(oversize.outcome, VAULT_CAMERA_FRAME_FATAL);
    assert_eq!(oversize.error, VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT);
    assert_ne!(oversize.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            oversize.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    // Valid ASCII with no bound round scan is ignored rather than guessed.
    let ignored = crate::vault_camera_frame(camera, epoch, b"a".as_ptr(), 1);
    assert_eq!(
        (ignored.outcome, ignored.claim),
        (VAULT_CAMERA_FRAME_IGNORED, 0)
    );
    reset_slot();
}

#[test]
fn input_over_bridge_cap_is_a_claimed_resource_fatal() {
    let _guard = crate::global_c_abi_test_guard();
    foreground_at(0);
    let work = live_work(VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    let camera = streaming(work, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW, 7);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let oversize = crate::vault_camera_frame(
        camera,
        epoch,
        std::ptr::null(),
        crate::viewing_api::camera::MAX_CAMERA_FRAME_INPUT_BYTES + 1,
    );
    assert_eq!(oversize.status, VaultNativeStatus::InvalidInput as u32);
    assert_eq!(oversize.outcome, VAULT_CAMERA_FRAME_FATAL);
    assert_eq!(oversize.error, VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT);
    assert_eq!(oversize.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_ne!(oversize.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            oversize.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    let null_input = crate::vault_camera_frame(camera, epoch, std::ptr::null(), 1);
    assert_eq!(null_input.outcome, VAULT_CAMERA_FRAME_FATAL);
    assert_eq!(null_input.error, VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME);
    assert_ne!(null_input.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            null_input.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    reset_slot();
}

#[test]
fn unified_adopted_request_review_frames_admit_only_at_handoff_epoch() {
    use crate::viewing_api::private_work::VAULT_WORK_UNIFIED_SCAN;
    let _guard = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(crate::viewing_api::session::tests::payload().as_slice());
    foreground_at(0);
    let fragments = crate::round_api::intake_tests::abi_unified_fragments(80);
    assert!(fragments.len() > 1);
    let ticket = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(ticket, 0);
    let started = at(LIFECYCLE_UNIFIED_SCAN_START, 1, FRONT, ticket);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let camera =
        crate::viewing_api::camera::test_start_flow_camera(ticket, VAULT_CAMERA_PURPOSE_UNIFIED);
    let epoch = crate::vault_camera_snapshot(camera).consumer_epoch;
    let first = fragments[0].as_bytes();
    let accepted = crate::vault_camera_frame(camera, epoch, first.as_ptr(), first.len());
    assert_eq!(accepted.status, VaultNativeStatus::Ok as u32);
    assert_eq!(accepted.outcome, VAULT_CAMERA_FRAME_TERMINAL);
    assert_ne!(accepted.claim, 0);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            accepted.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    let fenced = crate::viewing_api::camera::test_camera_event(
        crate::viewing_api::camera::LIFECYCLE_CAMERA_FENCED,
        FRONT,
    );
    assert_eq!(fenced.status, VaultNativeStatus::Ok);
    let quiet = at(
        crate::viewing_api::unified_flow::LIFECYCLE_UNIFIED_CAMERA_QUIET,
        2,
        FRONT,
        ticket,
    );
    assert_eq!(quiet.status, VaultNativeStatus::Ok);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert!(matches!(
        adopted.status,
        VaultNativeStatus::Ok | VaultNativeStatus::Pending
    ));
    assert!(with_owner(|owner| handoff(
        owner,
        ticket,
        epoch,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )));
    let rebound = crate::viewing_api::camera::test_camera_event(
        crate::viewing_api::camera::LIFECYCLE_CAMERA_REBOUND,
        FRONT,
    );
    assert_eq!(rebound.status, VaultNativeStatus::Ok);
    assert!(with_owner(|owner| selection_seen(owner, ticket, epoch + 1)));
    let second = fragments[1].as_bytes();
    let progress = crate::vault_camera_frame(camera, epoch + 1, second.as_ptr(), second.len());
    assert_eq!(progress.status, VaultNativeStatus::Ok as u32);
    assert_eq!(
        progress.outcome, VAULT_CAMERA_FRAME_PROGRESS,
        "outcome={} error={} error_status={} purpose={} claim={}",
        progress.outcome, progress.error, progress.error_status, progress.purpose, progress.claim
    );
    assert_eq!(progress.purpose, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    assert_ne!(progress.claim, 0);
    assert!(progress.unique_fragments >= 1);
    assert_eq!(
        crate::vault_camera_frame_delivered(
            camera,
            progress.claim,
            VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
        ),
        VaultNativeStatus::Ok as u32
    );
    let scan = crate::round_api::RoundScanHandle::from_token(adopted.scan);
    assert_eq!(crate::round_api::cancel_intake(&scan), Ok(()));
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn frame_result_layout_and_header_are_explicit() {
    assert_eq!(std::mem::size_of::<VaultCameraFrameResult>(), 72);
    assert_eq!(std::mem::align_of::<VaultCameraFrameResult>(), 8);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, status), 0);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, effects), 4);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, reply), 12);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, flags), 16);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, ticket), 24);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, wake_ms), 32);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, outcome), 40);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, error), 44);
    assert_eq!(
        std::mem::offset_of!(VaultCameraFrameResult, error_status),
        48
    );
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, purpose), 52);
    assert_eq!(std::mem::offset_of!(VaultCameraFrameResult, claim), 56);
    assert_eq!(
        std::mem::offset_of!(VaultCameraFrameResult, unique_fragments),
        64
    );
    assert_eq!(
        std::mem::offset_of!(VaultCameraFrameResult, expected_fragments),
        68
    );
    let header = include_str!("../../../include/vault_mobile.h")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    for declaration in [
        "typedef struct VaultCameraFrameResult { uint32_t status; /* VaultNativeStatus value */ uint32_t effects; /* lifecycle effects for the routed flow */ uint32_t dirty_owners; uint32_t reply; /* lifecycle reply */ uint32_t flags; /* lifecycle flags */ uint64_t ticket; /* lifecycle ticket, when any */ uint64_t wake_ms; /* lifecycle wake */ uint32_t outcome; /* VAULT_CAMERA_FRAME_*; 1 ignored, 2 paused, 3 progress, 4 terminal, 5 busy, 6 duplicate, 7 unsupported, 8 fatal, 9 error */ uint32_t error; /* VAULT_CAMERA_FRAME_ERROR_* for FATAL */ uint32_t error_status; /* VaultNativeStatus for round ERROR */ uint32_t purpose; /* VAULT_CAMERA_PURPOSE_* admitted purpose or 0 */ uint64_t claim; /* nonzero exact in-flight delivery claim */ uint32_t unique_fragments; /* request-review progress when routed */ uint32_t expected_fragments; /* request-review progress when routed */ } VaultCameraFrameResult;",
        "VaultCameraFrameResult vault_camera_frame(uint64_t camera, uint64_t consumer_epoch, const uint8_t *bytes, size_t len);",
        "uint32_t vault_camera_frame_delivered(uint64_t camera, uint64_t claim, uint32_t delivered);",
    ] {
        assert!(header.contains(declaration), "{declaration}");
    }
}
