//! The one round as native drives it: reports, effects, worker steps and answers.

use super::*;
use crate::viewing_api::{
    admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND},
    lifecycle::*,
};
use flow::*;

const NOTICE: u64 = NOW_MS + 120_000;

fn at(event: u32, now_ms: u64, arg: u64) -> VaultLifecycleResult {
    let result = vault_lifecycle_event(event, now_ms, VAULT_FACT_DEVICE_SAFE, arg);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    result
}

fn send(event: u32) -> VaultLifecycleResult {
    at(event, NOW_MS, 0)
}

/// Runs the steps and wakes native would until `asked` has its answer.
fn answer(asked: VaultLifecycleResult) -> u32 {
    let ticket = asked.ticket;
    let mut result = asked;
    for _ in 0..8 {
        if result.reply != 0 {
            return result.reply;
        }
        assert_ne!(result.wake_ms, 0, "a waiting answer always has a wake");
        if result.flags & LIFECYCLE_FLAG_DRAIN != 0 {
            at(LIFECYCLE_DRAIN, NOW_MS, 0);
        }
        result = at(LIFECYCLE_WAKE, NOW_MS, ticket);
    }
    panic!("the request never settled")
}

fn begin() -> RoundScanBegin {
    scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap()
}

fn prepare(scan: &RoundScanHandle, request: &SigningRoundRequest) -> RoundPreparedBegin {
    feed(scan, request);
    let hidden = camera_stopped(scan).unwrap().hidden;
    // Native names the hidden scan by the scan token it already holds.
    assert_eq!(hidden.0, scan.0);
    prepared_candidate(prepare_hidden(&hidden).unwrap())
}

fn commit(value: &RoundPreparedBegin) -> RoundBegin {
    commit_prepared(&value.candidate, value.binding.as_bytes()).unwrap()
}

fn assert_gone() {
    assert_eq!(phase(), ROUND_PHASE_NONE);
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.accepted.is_none() && viewing.scans.round.closing.is_none());
    assert_eq!(viewing.scans.round.worker_count(), 0);
}

/// An answered response, with the next scan waiting behind it.
fn with_predecessor() -> (
    fixture_tests::InstalledSelection,
    RoundResponseHandle,
    SigningRoundRequest,
    SigningRoundRequest,
) {
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first = commit(&prepare(&begin().scan, &rounds.first));
    let response = sign_response(&first, &selection);
    assert_eq!(
        send(LIFECYCLE_ROUND_SETTLED).reply,
        LIFECYCLE_REPLY_ROUND_RESPONSE
    );
    drop(redisplay(&response, NOW_MS).unwrap());
    let later = later_request(&rounds);
    (selection, response, rounds.first, later)
}

#[test]
fn camera_stopped_locked_runs_under_the_held_viewing_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(&begun.scan, &request);
    let expected = begun.scan.0.clone();
    let scan = begun.scan;
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let mut viewing = crate::viewing_api::owner().lock().unwrap();
        let (result, deferred) =
            crate::round_api::intake::camera_stopped_locked(&mut viewing, &scan);
        let status = result.map(|hidden| hidden.hidden.0);
        drop(viewing);
        drop(deferred);
        sender.send((status, phase())).unwrap();
    });
    let (result, phase_after) = receiver
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("the locked variant must not relock the viewing owner");
    worker.join().unwrap();
    let hidden = result.expect("camera stop under the held owner");
    assert_eq!(hidden, expected);
    assert_eq!(phase_after, ROUND_PHASE_STOPPED);
}

#[test]
fn the_phase_follows_the_live_round() {
    let _guard = crate::lock_process_owner_for_test();
    let (selection, request, begun) = begin_base();
    assert_eq!(phase(), ROUND_PHASE_SCANNING);
    feed(&begun.scan, &request);
    assert_eq!(phase(), ROUND_PHASE_STOPPING);
    let hidden = camera_stopped(&begun.scan).unwrap().hidden;
    assert_eq!(phase(), ROUND_PHASE_STOPPED);
    let prepared = prepared_candidate(prepare_hidden(&hidden).unwrap());
    assert_eq!(phase(), ROUND_PHASE_PREPARING);
    let reviewed = commit(&prepared);
    assert_eq!(phase(), ROUND_PHASE_REVIEW);
    let lease = approve(reviewed.review(), prepared.binding, NOW_MS)
        .unwrap()
        .lease;
    assert_eq!(phase(), ROUND_PHASE_APPROVAL);
    finish(lease, &selection.payload, NOW_MS).unwrap();
    assert_eq!(phase(), ROUND_PHASE_RESPONSE);
    send(LIFECYCLE_ROUND_SETTLED);
    let end = send(LIFECYCLE_ROUND_END);
    assert_eq!(phase(), ROUND_PHASE_CLOSING);
    assert_eq!(answer(end), LIFECYCLE_REPLY_ROUND_CLOSED);
    assert_gone();
}

#[test]
fn cancel_and_end_close_a_first_request_at_every_phase() {
    for event in [LIFECYCLE_ROUND_CANCEL, LIFECYCLE_ROUND_END] {
        for stage in 0..5 {
            let _guard = crate::lock_process_owner_for_test();
            let (_selection, request, begun) = begin_base();
            if stage > 0 {
                feed(&begun.scan, &request);
            }
            if stage > 1 {
                let hidden = camera_stopped(&begun.scan).unwrap().hidden;
                if stage > 2 {
                    let prepared = prepared_candidate(prepare_hidden(&hidden).unwrap());
                    if stage > 3 {
                        // Committed, but the review may never have reached Flutter.
                        commit(&prepared);
                    }
                }
            }
            assert_eq!(
                answer(send(event)),
                LIFECYCLE_REPLY_ROUND_CLOSED,
                "{event} {stage}"
            );
            assert_gone();
            assert_eq!(send(event).reply, LIFECYCLE_REPLY_ROUND_ABSENT);
            cancel_intake(&begin().scan).unwrap();
        }
    }
}

#[test]
fn a_cancelled_replacement_or_replay_keeps_the_earlier_response() {
    for (replay, stage) in [(false, 0), (false, 1), (false, 2), (true, 0), (true, 1)] {
        let _guard = crate::lock_process_owner_for_test();
        let (_selection, response, first, later) = with_predecessor();
        assert_eq!(
            send(LIFECYCLE_ROUND_CANCEL).reply,
            LIFECYCLE_REPLY_ROUND_ABSENT
        );
        let staged = begin();
        if stage == 1 {
            feed(&staged.scan, if replay { &first } else { &later });
        } else if stage == 2 {
            prepare(&staged.scan, &later);
        }
        assert_eq!(
            answer(send(LIFECYCLE_ROUND_CANCEL)),
            LIFECYCLE_REPLY_ROUND_RETAINED
        );
        assert_eq!(phase(), ROUND_PHASE_RESPONSE);
        drop(redisplay(&response, NOW_MS).unwrap());
        assert_eq!(
            answer(send(LIFECYCLE_ROUND_END)),
            LIFECYCLE_REPLY_ROUND_CLOSED
        );
        assert_gone();
    }
}

#[test]
fn a_committed_replacement_has_no_response_to_return_to() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, response, _first, later) = with_predecessor();
    commit(&prepare(&begin().scan, &later));
    assert_eq!(
        answer(send(LIFECYCLE_ROUND_CANCEL)),
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert!(redisplay(&response, NOW_MS).is_err());
    assert_gone();
}

#[test]
fn an_end_joins_a_running_scan_cancel_and_wins() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _response, _first, _later) = with_predecessor();
    begin();
    let cancel = send(LIFECYCLE_ROUND_CANCEL);
    let end = send(LIFECYCLE_ROUND_END);
    assert_eq!(cancel.ticket, end.ticket);
    assert!(
        scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits()
        )
        .is_err()
    );
    assert_eq!(answer(cancel), LIFECYCLE_REPLY_ROUND_CLOSED);
    assert_gone();
}

#[test]
fn closing_waits_behind_preparation_with_one_notice_that_is_never_a_result() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(&begun.scan, &request);
    let hidden = camera_stopped(&begun.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || prepare_hidden(&hidden).is_ok());
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);

    let delayed =
        |result: &VaultLifecycleResult| result.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED != 0;
    let end = send(LIFECYCLE_ROUND_END);
    assert_ne!(end.flags & LIFECYCLE_FLAG_DRAIN, 0);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    let early = at(LIFECYCLE_WAKE, NOTICE - 1, end.ticket);
    assert!(!delayed(&early) && early.reply == 0);
    let late = at(LIFECYCLE_WAKE, NOTICE, end.ticket);
    assert!(delayed(&late) && late.reply == 0);
    assert!(!delayed(&at(LIFECYCLE_WAKE, NOTICE + 1, end.ticket)));
    // A caller that joins a late close is told too.
    let joined = at(LIFECYCLE_ROUND_END, NOTICE + 2, 0);
    assert!(delayed(&joined) && joined.ticket == end.ticket);
    assert_eq!(crate::vault_work_faults(), 0);

    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(!worker.join().unwrap());
    at(LIFECYCLE_DRAIN, NOTICE + 3, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, NOTICE + 3, end.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_eq!(crate::vault_work_faults(), 0);
    assert_gone();
    // The next close starts its own wait.
    begin();
    assert!(!delayed(&at(LIFECYCLE_ROUND_END, NOTICE + 4, 0)));
}

#[test]
fn an_unread_close_answer_does_not_block_a_later_close() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(&begun.scan, &request);
    let first = send(LIFECYCLE_ROUND_END);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    // The worker step finished the close; native never collects this answer.
    assert_eq!(phase(), ROUND_PHASE_NONE);
    assert_gone();
    let _next = begin();
    let second = send(LIFECYCLE_ROUND_END);
    assert_ne!(first.ticket, second.ticket);
    assert_eq!(answer(second), LIFECYCLE_REPLY_ROUND_CLOSED);
    assert_gone();
    assert_eq!(
        at(LIFECYCLE_WAKE, NOW_MS, first.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
}

#[test]
fn a_refused_replacement_keeps_the_response_redisplayable_and_starts_a_following_scan() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, response, _first, later) = with_predecessor();
    let staged = begin();
    prepare(&staged.scan, &later);
    assert_eq!(
        answer(send(LIFECYCLE_ROUND_CANCEL)),
        LIFECYCLE_REPLY_ROUND_RETAINED
    );
    assert_eq!(phase(), ROUND_PHASE_RESPONSE);
    drop(redisplay(&response, NOW_MS).unwrap());
    let following = begin();
    assert_eq!(
        answer(send(LIFECYCLE_ROUND_CANCEL)),
        LIFECYCLE_REPLY_ROUND_RETAINED
    );
    assert_eq!(phase(), ROUND_PHASE_RESPONSE);
    drop(redisplay(&response, NOW_MS + 1).unwrap());
    assert!(following.replacement_candidate);
    assert_eq!(
        answer(send(LIFECYCLE_ROUND_END)),
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
}

#[test]
fn hiding_waits_for_a_running_frame_worker() {
    let _guard = crate::lock_process_owner_for_test();
    crate::round_api::freeze_elapsed_time_for_test();
    let (_selection, response, _first, _later) = with_predecessor();
    assert_eq!(
        send(LIFECYCLE_ROUND_HIDE).reply,
        LIFECYCLE_REPLY_ROUND_HIDDEN
    );
    abi_arm_redisplay_pause();
    let shown = response.clone();
    let worker = std::thread::spawn(move || response_frame(&shown, 0).is_ok());
    abi_wait_redisplay_pause();
    let hide = send(LIFECYCLE_ROUND_HIDE);
    assert_eq!((hide.reply, hide.effects), (0, 0));
    assert_eq!(hide.ticket, send(LIFECYCLE_ROUND_HIDE).ticket);
    assert_eq!(at(LIFECYCLE_WAKE, NOW_MS, hide.ticket).reply, 0);
    assert_ne!(
        at(LIFECYCLE_WAKE, NOTICE, hide.ticket).effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED,
        0
    );
    abi_release_redisplay_pause();
    assert!(worker.join().unwrap());
    assert_eq!(
        at(LIFECYCLE_WAKE, NOTICE, hide.ticket).reply,
        LIFECYCLE_REPLY_ROUND_HIDDEN
    );
    // Hiding ends nothing.
    assert_eq!(phase(), ROUND_PHASE_RESPONSE);
    drop(redisplay(&response, NOTICE).unwrap());
}

#[test]
fn settled_credential_work_rolls_back_only_an_unused_kept_lease() {
    for keeps in [true, false] {
        let _guard = crate::lock_process_owner_for_test();
        let (selection, request, begun) = begin_base();
        let prepared = prepare(&begun.scan, &request);
        let reviewed = commit(&prepared);
        let lease = approve(reviewed.review(), prepared.binding, NOW_MS)
            .unwrap()
            .lease;
        // The approval proves that the review arrived, so its scan has no claim on it.
        assert_eq!(
            send(LIFECYCLE_ROUND_CANCEL).reply,
            LIFECYCLE_REPLY_ROUND_ABSENT
        );
        let settled = at(LIFECYCLE_ROUND_SETTLED, NOTICE, keeps.into());
        if !keeps {
            assert_eq!(answer(settled), LIFECYCLE_REPLY_ROUND_CLOSED);
            assert_gone();
            continue;
        }
        assert_eq!(settled.reply, LIFECYCLE_REPLY_ROUND_REVIEW);
        assert_eq!(phase(), ROUND_PHASE_REVIEW);
        assert_eq!(
            finish(lease, &selection.payload, NOTICE).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        let fresh = approve(reviewed.review(), prepared.binding, NOTICE).unwrap();
        finish(fresh.lease, &selection.payload, NOTICE).unwrap();
        assert_eq!(
            at(LIFECYCLE_ROUND_SETTLED, NOTICE, 0).reply,
            LIFECYCLE_REPLY_ROUND_RESPONSE
        );
    }
}

#[test]
fn ending_an_approval_waits_until_its_credential_work_settles() {
    let _guard = crate::lock_process_owner_for_test();
    let (selection, request, begun) = begin_base();
    let prepared = prepare(&begun.scan, &request);
    let reviewed = commit(&prepared);
    let lease = approve(reviewed.review(), prepared.binding, NOW_MS)
        .unwrap()
        .lease;
    let end = send(LIFECYCLE_ROUND_END);
    assert_ne!(end.effects & LIFECYCLE_EFFECT_CANCEL_APPROVAL, 0);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    // The lease is already useless, but the answer still waits.
    assert!(finish(lease, &selection.payload, NOW_MS).is_err());
    assert_eq!(at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply, 0);
    // Closing the prompt now cannot bring the review back.
    let settled = at(LIFECYCLE_ROUND_SETTLED, NOW_MS, 1);
    assert_eq!((settled.reply, settled.ticket), (0, end.ticket));
    assert_eq!(
        at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
}

#[test]
fn ending_during_the_signature_waits_for_its_worker() {
    let _guard = crate::lock_process_owner_for_test();
    let (selection, request, begun) = begin_base();
    let prepared = prepare(&begun.scan, &request);
    let reviewed = commit(&prepared);
    let lease = approve(reviewed.review(), prepared.binding, NOW_MS)
        .unwrap()
        .lease;
    let payload = selection.payload.to_vec();
    arm_pause(&FINISH_AUTHORIZATION_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload, NOW_MS).is_ok());
    wait_for_pause(&FINISH_AUTHORIZATION_PAUSE);
    let end = send(LIFECYCLE_ROUND_END);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert_eq!(at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply, 0);
    release_pause(&FINISH_AUTHORIZATION_PAUSE);
    assert!(!worker.join().unwrap(), "a closed round publishes nothing");
    send(LIFECYCLE_ROUND_SETTLED);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
}

#[test]
fn a_lock_that_retires_the_round_first_still_answers_native() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _response, _first, _later) = with_predecessor();
    let end = send(LIFECYCLE_ROUND_END);
    crate::vault_viewing_invalidate();
    assert_eq!(answer(end), LIFECYCLE_REPLY_ROUND_CLOSED);
    assert_gone();
}

#[test]
fn a_failed_cleanup_answers_storage_once_and_latches_the_fault() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _request, _begun) = begin_base();
    let set = |fault| {
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .set_worker_fault_for_test(fault)
    };
    let end = send(LIFECYCLE_ROUND_END);
    set(true);
    assert_eq!(answer(end), LIFECYCLE_REPLY_STORAGE);
    assert_ne!(
        crate::vault_work_faults() & 1 << crate::VAULT_WORK_SIGNING_ROUND,
        0
    );
    assert_eq!(crate::vault_work_begin(crate::VAULT_WORK_SIGNING_ROUND), 0);
    set(false);
}

#[test]
fn a_lost_step_is_asked_for_again() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _request, _begun) = begin_base();
    let end = send(LIFECYCLE_ROUND_END);
    // One step is queued at a time, and a wake still comes if it never runs.
    let wake = at(LIFECYCLE_WAKE, NOW_MS, end.ticket);
    assert_eq!(wake.flags & LIFECYCLE_FLAG_DRAIN, 0);
    assert_ne!(wake.wake_ms, 0);
    lifecycle_delivery_failed();
    assert_ne!(
        at(LIFECYCLE_WAKE, NOW_MS, end.ticket).flags & LIFECYCLE_FLAG_DRAIN,
        0
    );
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert_eq!(answer(end), LIFECYCLE_REPLY_ROUND_CLOSED);
}

#[test]
fn a_lock_and_a_round_close_each_answer_their_own_ticket() {
    for round_first in [true, false] {
        let _guard = crate::lock_process_owner_for_test();
        let (_selection, _response, _first, _later) = with_predecessor();
        let end = send(LIFECYCLE_ROUND_END);
        let front = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
        let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW_MS, front, 1);
        assert_eq!((end.reply, lock.reply), (0, 0));
        assert_ne!(end.ticket, lock.ticket);
        if round_first {
            assert_eq!(answer(end), LIFECYCLE_REPLY_ROUND_CLOSED);
            assert_eq!(answer(lock), LIFECYCLE_REPLY_LOCKED);
        } else {
            assert_eq!(answer(lock), LIFECYCLE_REPLY_LOCKED);
            assert_eq!(answer(end), LIFECYCLE_REPLY_ROUND_CLOSED);
        }
        assert_gone();
    }
}

#[test]
fn a_round_step_never_postpones_an_earlier_wake() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let prepared = prepare(&begun.scan, &request);
    let reviewed = commit(&prepared);
    let _lease = approve(reviewed.review(), prepared.binding, NOW_MS).unwrap();
    send(LIFECYCLE_ACTIVE);
    send(LIFECYCLE_ROUND_END);
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let grace = at(LIFECYCLE_BACKGROUND, NOW_MS, 0).wake_ms;
    assert!((1..=30_000).contains(&grace));
    // Only the open prompt is waited for now, and native keeps one timer.
    let step = at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert!((1..=30_000).contains(&step.wake_ms), "{}", step.wake_ms);
    send(LIFECYCLE_ROUND_SETTLED);
}

#[test]
fn a_failure_after_the_cleanup_notice_answers_storage_without_another_notice() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(&begun.scan, &request);
    let hidden = camera_stopped(&begun.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || prepare_hidden(&hidden).is_ok());
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let delayed =
        |result: &VaultLifecycleResult| result.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED != 0;
    let end = send(LIFECYCLE_ROUND_END);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    let notice = at(LIFECYCLE_WAKE, NOTICE, end.ticket);
    assert!(delayed(&notice) && notice.reply == 0);
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(!worker.join().unwrap());
    at(LIFECYCLE_DRAIN, NOTICE + 1, 0);
    let failed = at(LIFECYCLE_WAKE, NOTICE + 1, end.ticket);
    assert_eq!(failed.reply, LIFECYCLE_REPLY_STORAGE);
    assert!(!delayed(&failed));
    assert!(!delayed(&at(LIFECYCLE_WAKE, NOTICE + 2, end.ticket)));
    assert!(!delayed(&at(LIFECYCLE_WAKE, NOTICE + 3, 0)));
}

#[test]
fn cleanup_settled_before_the_notice_never_notifies_later() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(&begun.scan, &request);
    let hidden = camera_stopped(&begun.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || prepare_hidden(&hidden).is_ok());
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let end = send(LIFECYCLE_ROUND_END);
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let _ = worker.join().unwrap();
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
    for now_ms in [NOTICE - 1, NOTICE, NOTICE + 120_000] {
        let later = at(LIFECYCLE_WAKE, now_ms, 0);
        assert_eq!(later.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED, 0);
    }
}

#[test]
fn a_pending_scan_only_cancel_gets_the_single_notice_and_then_closes() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let frames = fragments(&request);
    scan_frame(&begun.scan, &frames[0]).unwrap();
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = begun.scan.clone();
    let frame = frames[1].clone();
    let worker = std::thread::spawn(move || scan_frame(&scan, &frame));
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    let cancel = send(LIFECYCLE_ROUND_CANCEL);
    assert_ne!(cancel.ticket, 0);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    let early = at(LIFECYCLE_WAKE, NOTICE - 1, cancel.ticket);
    assert_eq!(early.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED, 0);
    assert_eq!(early.reply, 0);
    let late = at(LIFECYCLE_WAKE, NOTICE, cancel.ticket);
    assert_ne!(late.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED, 0);
    assert_eq!(late.reply, 0);
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let _ = worker.join().unwrap();
    at(LIFECYCLE_DRAIN, NOTICE + 1, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, NOTICE + 1, cancel.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
}

#[test]
fn a_round_close_waits_behind_a_running_response_frame() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, response, _first, _later) = with_predecessor();
    drop(redisplay(&response, NOW_MS).unwrap());
    abi_arm_redisplay_pause();
    let shown = response.clone();
    let worker = std::thread::spawn(move || response_frame(&shown, 0).is_ok());
    abi_wait_redisplay_pause();
    let end = send(LIFECYCLE_ROUND_END);
    assert_eq!((end.reply, end.effects), (0, 0));
    assert_eq!(end.ticket, send(LIFECYCLE_ROUND_END).ticket);
    assert_eq!(at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply, 0);
    abi_release_redisplay_pause();
    assert!(worker.join().unwrap());
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, NOW_MS, end.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
}

#[test]
fn a_retained_cancel_arms_a_fresh_notice_budget_for_the_next_close() {
    let _guard = crate::lock_process_owner_for_test();
    crate::round_api::freeze_elapsed_time_for_test();
    let (_selection, response, _first, later) = with_predecessor();
    let staged = begin();
    let frames = fragments(&later);
    scan_frame(&staged.scan, &frames[0]).unwrap();
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = staged.scan.clone();
    let frame = frames[1].clone();
    let worker = std::thread::spawn(move || scan_frame(&scan, &frame));
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    let cancel = send(LIFECYCLE_ROUND_CANCEL);
    at(LIFECYCLE_DRAIN, NOW_MS, 0);
    assert_ne!(
        at(LIFECYCLE_WAKE, NOTICE, cancel.ticket).effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED,
        0
    );
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let _ = worker.join().unwrap();
    at(LIFECYCLE_DRAIN, NOTICE + 1, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, NOTICE + 1, cancel.ticket).reply,
        LIFECYCLE_REPLY_ROUND_RETAINED
    );
    assert_eq!(phase(), ROUND_PHASE_RESPONSE);
    drop(redisplay(&response, NOTICE + 1).unwrap());
    abi_arm_redisplay_pause();
    let shown = response.clone();
    let frame_worker = std::thread::spawn(move || response_frame(&shown, 0).is_ok());
    abi_wait_redisplay_pause();
    let base = NOTICE + 100_000;
    let end = at(LIFECYCLE_ROUND_END, base, 0);
    assert_eq!(end.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED, 0);
    let early = at(LIFECYCLE_WAKE, base + 119_999, end.ticket);
    assert_eq!(early.reply, 0);
    assert_eq!(early.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED, 0);
    let late = at(LIFECYCLE_WAKE, base + NOTICE, end.ticket);
    assert_ne!(late.effects & LIFECYCLE_EFFECT_CLEANUP_DELAYED, 0);
    assert_eq!(late.reply, 0);
    abi_release_redisplay_pause();
    assert!(frame_worker.join().unwrap());
    at(LIFECYCLE_DRAIN, base + NOTICE + 1, 0);
    assert_eq!(
        at(LIFECYCLE_WAKE, base + NOTICE + 1, end.ticket).reply,
        LIFECYCLE_REPLY_ROUND_CLOSED
    );
    assert_gone();
}
