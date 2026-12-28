use super::*;

type StagedFixture = fn() -> (
    RoundScanBegin,
    Vec<zeroize::Zeroizing<Vec<u8>>>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
);

fn stage(
    fixture: StagedFixture,
) -> (
    RoundScanBegin,
    RoundPreparedBegin,
    RoundResponseHandle,
    Weak<RoundResponsePayload>,
) {
    let (scan, fragments, response, _) = fixture();
    for fragment in fragments {
        scan_frame(&scan.scan, &fragment).unwrap();
    }
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let payload = {
        let session = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round owner");
        };
        let RoundSession::Staging(stage) = round.as_ref() else {
            panic!("staged owner");
        };
        Arc::downgrade(&stage.predecessor.value.response)
    };
    (scan, candidate, response, payload)
}

#[test]
fn decode_rejection_aborts_only_the_exact_successor_or_replacement() {
    let _guard = crate::lock_process_owner_for_test();
    for fixture in [
        abi_next_request_successor as StagedFixture,
        abi_next_request_replacement,
    ] {
        let (scan, candidate, response, payload) = stage(fixture);
        let original = Zeroizing::new(redisplay(&response, NOW_MS).unwrap().metadata().to_vec());
        assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
        assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
        assert!(matches!(
            prepared_state(&candidate.candidate),
            Ok(RoundPreparedState::Aborted { retained: true })
        ));
        assert!(payload.upgrade().is_some());
        assert_eq!(
            redisplay(&response, NOW_MS).unwrap().metadata(),
            original.as_slice()
        );
        assert!(commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).is_err());
        assert!(scan_status(&scan.scan).is_err());
        let terminal = {
            let viewing = viewing_api::owner().lock().unwrap();
            RoundTerminalCancelToken(
                viewing
                    .scans
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .terminal_cancel
                    .clone(),
            )
        };
        terminal_cancel(&terminal).unwrap();
        assert!(payload.upgrade().is_none());
    }
}

#[test]
fn initial_abort_waits_for_snapshot_drop_and_is_repeatable() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, scan) = begin_base();
    feed(&scan.scan, &request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    let payload = Arc::downgrade(snapshot.data.as_ref().unwrap());
    assert!(matches!(
        commit_prepared(&candidate.candidate, candidate.binding.as_bytes()),
        Err(VaultNativeStatus::Pending)
    ));
    assert_eq!(
        abort_prepared(&candidate.candidate),
        Err(VaultNativeStatus::Pending)
    );
    assert!(payload.upgrade().is_some());
    assert!(
        scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits()
        )
        .is_err()
    );
    drop(snapshot);
    assert!(payload.upgrade().is_none());
    assert_eq!(abort_prepared(&candidate.candidate), Ok(false));
    assert_eq!(abort_prepared(&candidate.candidate), Ok(false));
    let next = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(abort_prepared(&candidate.candidate).is_err());
    cancel_intake(&next.scan).unwrap();
}

#[test]
fn staged_abort_joins_snapshot_cleanup_before_restoring_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let (_, candidate, response, payload) = stage(abi_next_request_replacement);
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    assert_eq!(
        abort_prepared(&candidate.candidate),
        Err(VaultNativeStatus::Pending)
    );
    assert!(payload.upgrade().is_some());
    assert!(commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).is_err());
    drop(snapshot);
    assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
}

#[test]
fn initial_commit_publishes_exact_immutable_review_and_one_receipt() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, scan) = begin_base();
    feed(&scan.scan, &request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    assert!(matches!(
        prepared_state(&candidate.candidate),
        Ok(RoundPreparedState::Prepared)
    ));
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    assert_eq!(snapshot.review_json().len(), candidate.review_bytes);
    let projection = Arc::downgrade(snapshot.data.as_ref().unwrap());
    drop(snapshot);
    let wrong = RoundCandidateHandle(random_handle().unwrap());
    assert!(commit_prepared(&wrong, candidate.binding.as_bytes()).is_err());
    let mut mismatched = *candidate.binding.as_bytes();
    mismatched[0] ^= 1;
    assert!(matches!(
        commit_prepared(&candidate.candidate, &mismatched),
        Err(VaultNativeStatus::BindingMismatch)
    ));
    let committed = commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).unwrap();
    let reviewed = review(committed.review()).unwrap();
    assert!(projection.ptr_eq(&Arc::downgrade(reviewed.data.as_ref().unwrap())));
    drop(reviewed);
    let duplicate = commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).unwrap();
    assert_eq!(committed.review.0, duplicate.review.0);
    assert_eq!(committed.request_retire.0, duplicate.request_retire.0);
    assert_eq!(committed.terminal_cancel.0, duplicate.terminal_cancel.0);
    assert!(
        matches!(prepared_state(&candidate.candidate), Ok(RoundPreparedState::Committed(value)) if value.review.0 == committed.review.0)
    );
    assert!(matches!(
        commit_prepared(&candidate.candidate, &mismatched),
        Err(VaultNativeStatus::BindingMismatch)
    ));
    assert!(prepared_review(&candidate.candidate).is_err());
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    assert!(matches!(
        prepared_state(&candidate.candidate),
        Err(VaultNativeStatus::Internal)
    ));
    assert!(matches!(
        commit_prepared(&candidate.candidate, candidate.binding.as_bytes()),
        Err(VaultNativeStatus::Internal)
    ));
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(false);
    let approved = approve(committed.review(), candidate.binding, NOW_MS).unwrap();
    rollback_authorization(approved.lease).unwrap();
    terminal_cancel(committed.terminal_cancel()).unwrap();
    assert!(commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).is_err());
    assert!(matches!(
        prepared_state(&candidate.candidate),
        Ok(RoundPreparedState::Aborted { retained: false })
    ));
}

#[test]
fn staged_commit_destroys_response_only_after_commit_and_preserves_delivery_rules() {
    let _guard = crate::lock_process_owner_for_test();
    for (fixture, replacement) in [
        (abi_next_request_successor as StagedFixture, true),
        (abi_next_request_replacement, true),
    ] {
        let (_, candidate, response, payload) = stage(fixture);
        assert_eq!(candidate.replacement, replacement);
        assert!(payload.upgrade().is_some());
        let committed =
            commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).unwrap();
        assert!(payload.upgrade().is_none());
        assert!(redisplay(&response, NOW_MS).is_err());
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.scans.round.accepted.is_none());
        drop(viewing);
        assert_eq!(abort_prepared(&candidate.candidate), Ok(false));
        assert!(review(committed.review()).is_err());
    }
}

#[test]
fn original_scan_cleans_up_committed_but_undelivered_replacement() {
    let _guard = crate::lock_process_owner_for_test();
    let (scan, candidate, response, payload) = stage(abi_next_request_replacement);
    let committed = commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).unwrap();
    assert_eq!(cancel_intake(&scan.scan), Ok(()));
    assert!(payload.upgrade().is_none());
    assert!(redisplay(&response, NOW_MS).is_err());
    assert!(review(committed.review()).is_err());
    assert!(matches!(
        prepared_state(&candidate.candidate),
        Ok(RoundPreparedState::Aborted { retained: false })
    ));
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .accepted
            .is_none()
    );
}

#[test]
fn old_handoff_cannot_cancel_a_later_scan_even_after_that_scan_rolls_back() {
    let _guard = crate::lock_process_owner_for_test();
    let (selection, request, scan) = begin_base();
    feed(&scan.scan, &request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let committed = commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).unwrap();
    let response = sign_response(&committed, &selection);
    let next = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(
        cancel_intake(&scan.scan),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert!(abort_prepared(&candidate.candidate).is_err());
    cancel_intake(&next.scan).unwrap();
    assert!(abort_prepared(&candidate.candidate).is_err());
    assert!(prepared_state(&candidate.candidate).is_err());
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
}

#[test]
fn prepared_replay_keeps_exact_response_without_candidate_or_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let (scan, fragments, response, terminal) = abi_next_request_replay();
    for fragment in fragments {
        scan_frame(&scan.scan, &fragment).unwrap();
    }
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let RoundPreparationOutcome::Replay(replay) = prepare_hidden(&hidden).unwrap() else {
        panic!("exact replay");
    };
    assert_eq!(replay.response.handle, response.handle);
    assert_eq!(replay.response.acknowledgement, response.acknowledgement);
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .commit_receipt
            .is_none()
    );
    terminal_cancel(&terminal).unwrap();
}

#[test]
fn prepared_snapshot_and_predecessor_drain_after_lifecycle_invalidation() {
    let _guard = crate::lock_process_owner_for_test();
    let (_, candidate, response, payload) = stage(abi_next_request_replacement);
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    let review_payload = Arc::downgrade(snapshot.data.as_ref().unwrap());
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    assert!(commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).is_err());
    assert!(prepared_review(&candidate.candidate).is_err());
    assert!(payload.upgrade().is_none());
    assert!(review_payload.upgrade().is_some());
    drop(snapshot);
    assert!(review_payload.upgrade().is_none());
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(redisplay(&response, NOW_MS).is_err());
    assert!(prepared_state(&candidate.candidate).is_err());
}

#[test]
fn prepared_review_has_no_elapsed_presentation_deadline_or_approval_lease() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, scan) = begin_base();
    feed(&scan.scan, &request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    {
        let mut session = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut session.state else {
            panic!("round");
        };
        let RoundSession::Active(active) = round.as_mut() else {
            panic!("active");
        };
        let ActiveRoundPhase::Preparing(value) = &mut active.phase else {
            panic!("preparing");
        };
        value.opened_at = Instant::now() - Duration::from_secs(3600);
    }
    assert!(
        !prepared_review(&candidate.candidate)
            .unwrap()
            .review_json()
            .is_empty()
    );
    let committed = commit_prepared(&candidate.candidate, candidate.binding.as_bytes()).unwrap();
    terminal_cancel(committed.terminal_cancel()).unwrap();
}

#[test]
fn commit_drop_remains_counted_and_lifecycle_wins_before_receipt_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let (scan, candidate, _, payload) = stage(abi_next_request_replacement);
    arm_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let token = RoundCandidateHandle(candidate.candidate.0.clone());
    let binding = *candidate.binding.as_bytes();
    let worker = std::thread::spawn(move || commit_prepared(&token, &binding));
    wait_for_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let alive_during_drop = payload.upgrade().is_some();
    let queried = matches!(
        prepared_state(&candidate.candidate),
        Err(VaultNativeStatus::Pending)
    );
    let cancellation = cancel_intake(&scan.scan);
    let blocked = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .is_err();
    release_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    assert!(worker.join().unwrap().is_err());
    assert!(alive_during_drop && queried && blocked);
    assert_eq!(cancellation, Err(VaultNativeStatus::Pending));
    assert!(payload.upgrade().is_none());
    assert_eq!(abort_prepared(&candidate.candidate), Ok(false));
}

#[test]
fn prepared_worker_fault_refuses_commit_without_rotating_the_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let (_, candidate, response, payload) = stage(abi_next_request_replacement);
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    assert!(matches!(
        commit_prepared(&candidate.candidate, candidate.binding.as_bytes()),
        Err(VaultNativeStatus::Internal)
    ));
    assert!(payload.upgrade().is_some());
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .commit_receipt
            .is_none()
    );
    // Restore only the synthetic ledger, then use the normal exact cleanup.
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(false);
    assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
}

#[test]
fn commit_receipt_refuses_a_sticky_accounting_fault_at_the_final_drop_fence() {
    let _guard = crate::lock_process_owner_for_test();
    let (_, candidate, _, _) = stage(abi_next_request_replacement);
    arm_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let token = RoundCandidateHandle(candidate.candidate.0.clone());
    let binding = *candidate.binding.as_bytes();
    let worker = std::thread::spawn(move || commit_prepared(&token, &binding));
    wait_for_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    release_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let result = worker.join().unwrap();
    assert!(
        matches!(result, Err(VaultNativeStatus::Internal)),
        "commit published a successful receipt after a sticky drain fault"
    );
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(false);
    assert_eq!(abort_prepared(&candidate.candidate), Ok(false));
}

#[test]
fn exact_cancel_during_preparation_cannot_publish_a_candidate_or_rotate_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    for fixture in [
        abi_next_request_successor as StagedFixture,
        abi_next_request_replacement,
    ] {
        let (scan, fragments, response, terminal) = fixture();
        for fragment in fragments {
            scan_frame(&scan.scan, &fragment).unwrap();
        }
        let hidden = camera_stopped(&scan.scan).unwrap().hidden;
        arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
        let worker = std::thread::spawn(move || prepare_hidden(&hidden));
        wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
        let cancelled = cancel_intake(&scan.scan);
        release_pause(&PREPARE_FINAL_FENCE_PAUSE);
        assert!(worker.join().unwrap().is_err());
        assert_eq!(cancelled, Err(VaultNativeStatus::Pending));
        assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .commit_receipt
                .is_none()
        );
        terminal_cancel(&terminal).unwrap();
    }
}

#[test]
fn lifecycle_retirement_during_preparation_prevents_late_candidate_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let (scan, fragments, response, _) = abi_next_request_replacement();
    for fragment in fragments {
        scan_frame(&scan.scan, &fragment).unwrap();
    }
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || prepare_hidden(&hidden));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let invalidated = crate::vault_viewing_invalidate();
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(worker.join().unwrap().is_err());
    assert_eq!(invalidated, VaultNativeStatus::Pending);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(redisplay(&response, NOW_MS).is_err());
}

#[test]
fn commit_rechecks_selected_generation_and_accepted_delivery_before_rotation() {
    let _guard = crate::lock_process_owner_for_test();
    let (_, candidate, response, payload) = stage(abi_next_request_successor);
    let generation = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let generation = viewing.selection.generation;
        viewing.selection.generation += 1;
        generation
    };
    assert!(matches!(
        commit_prepared(&candidate.candidate, candidate.binding.as_bytes()),
        Err(VaultNativeStatus::ViewingStale)
    ));
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.selection.generation = generation;
        viewing.scans.round.accepted.as_mut().unwrap().delivery = RoundDeliveryState::DeliveryLost;
    }
    assert!(matches!(
        commit_prepared(&candidate.candidate, candidate.binding.as_bytes()),
        Err(VaultNativeStatus::ViewingStale)
    ));
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .accepted
        .as_mut()
        .unwrap()
        .delivery = RoundDeliveryState::AwaitingExplicitAcknowledgement;
    assert!(payload.upgrade().is_some());
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
    assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
}

#[test]
fn review_regression_original_scan_cancel_cannot_miss_an_overlapping_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let (scan, candidate, _, _) = stage(abi_next_request_replacement);
    arm_pause(&INTAKE_CLEANUP_SELECTION_PAUSE);
    let cancel_scan = RoundScanHandle(scan.scan.0.clone());
    let canceller = std::thread::spawn(move || cancel_intake(&cancel_scan));
    wait_for_pause(&INTAKE_CLEANUP_SELECTION_PAUSE);
    let committed = commit_prepared(&candidate.candidate, candidate.binding.as_bytes());
    release_pause(&INTAKE_CLEANUP_SELECTION_PAUSE);
    let cancelled = canceller.join().unwrap();
    let live_commit = matches!(
        prepared_state(&candidate.candidate),
        Ok(RoundPreparedState::Committed(_))
    );
    // Either cancellation wins before commit, or it retires the exact committed
    // handoff. It must never report absence while that same receipt stays live.
    assert!(
        !(cancelled == Err(VaultNativeStatus::InvalidHandle) && live_commit),
        "original-scan cancel missed its own live committed handoff"
    );
    assert!(cancelled.is_ok() || cancelled == Err(VaultNativeStatus::Pending));
    if committed.is_ok() {
        assert!(!live_commit);
    }
}

fn assert_early_preparation_error_keeps_payload_counted(fault: u8, expected: VaultNativeStatus) {
    let _guard = crate::lock_process_owner_for_test();
    WORKER_DRAIN_VIOLATIONS.with(|violations| violations.set(0));
    let (scan, fragments, response, terminal) = abi_next_request_successor();
    for fragment in fragments {
        scan_frame(&scan.scan, &fragment).unwrap();
    }
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    DEFERRED_PREPARATION_FAULT.with(|value| value.set(fault));
    assert!(matches!(prepare_hidden(&hidden), Err(status) if status == expected));
    let violations = WORKER_DRAIN_VIOLATIONS.with(|value| value.get());
    // Guard construction can fail before installing a rollback guard. Join the
    // exact scan normally; do not reset the owner to make the assertion pass.
    let _ = cancel_intake(&scan.scan);
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
    terminal_cancel(&terminal).unwrap();
    assert_eq!(
        violations, 0,
        "worker claim released while its actual request/prior payload was still owned"
    );
}

#[test]
fn review_regression_guard_construction_error_drops_payload_before_worker_claim() {
    assert_early_preparation_error_keeps_payload_counted(1, VaultNativeStatus::ViewingStale);
}

#[test]
fn review_regression_candidate_handle_error_drops_payload_before_worker_claim() {
    assert_early_preparation_error_keeps_payload_counted(2, VaultNativeStatus::Unavailable);
}

#[test]
fn canonical_information_replay_reuses_exact_response_without_material_sign_or_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(scan.scan, &request);
    let response = sign_response(&first, &selection);
    let metadata = redisplay(&response, NOW_MS).unwrap().metadata().to_vec();
    let predecessor = {
        let viewing = viewing_api::owner().lock().unwrap();
        Arc::downgrade(&viewing.scans.round.accepted.as_ref().unwrap().accepted)
    };
    let activity = test_activity::counts();
    for malformed in [true, false, false] {
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let frames =
            vizor_vault_test_host::round_fixture::information_variant_frames(&request, malformed);
        let count = frames.len();
        for (index, frame) in frames.iter().enumerate() {
            let result = scan_frame(&scan.scan, frame);
            if malformed && index + 1 == count {
                assert!(result.is_err());
            } else {
                assert!(result.is_ok());
            }
        }
        if malformed {
            assert!(scan_status(&scan.scan).is_err());
        } else {
            let hidden = camera_stopped(&scan.scan).unwrap().hidden;
            let RoundPreparationOutcome::Replay(replayed) = prepare_hidden(&hidden).unwrap() else {
                panic!("canonical information must replay")
            };
            assert_eq!(replayed.response.handle, response.handle);
            assert_eq!(replayed.response.acknowledgement, response.acknowledgement);
            assert!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .scans
                    .round
                    .commit_receipt
                    .is_none()
            );
        }
        assert_eq!(test_activity::counts(), activity);
        assert_eq!(redisplay(&response, NOW_MS).unwrap().metadata(), metadata);
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(predecessor.ptr_eq(&Arc::downgrade(
            &viewing.scans.round.accepted.as_ref().unwrap().accepted
        )));
    }
    terminal_cancel(first.terminal_cancel()).unwrap();
}
