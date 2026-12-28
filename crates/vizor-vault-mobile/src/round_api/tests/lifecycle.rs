use super::*;

#[test]
fn cancelled_public_finish_drains_before_terminal_escalation_or_selection_retirement() {
    for case in CASES {
        for invalidate in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let setup = setup(case);
            let reviewed = tolerant_intake(&setup, false);
            let snapshot = crate::vault_custody_round_review(reviewed.review.clone());
            let _bytes = Buffer(snapshot.review_json);
            assert_eq!(snapshot.status, VaultNativeStatus::Ok);
            // SAFETY: The original returned binding remains readable for the call.
            let approved = unsafe {
                crate::vault_round_approve(
                    reviewed.review.clone(),
                    snapshot.review_binding.as_ptr(),
                    snapshot.review_binding.len(),
                    NOW_MS,
                )
            };
            assert_eq!(approved.status, VaultNativeStatus::Ok);
            let record = setup.selection.payload.to_vec();
            let lease = approved.lease.clone();
            arm_signing_pause();
            let worker = std::thread::spawn(move || {
                reset_worker_drain_probe();
                // SAFETY: This owned public fixture record outlives the synchronous ABI call.
                let result = unsafe {
                    crate::vault_custody_round_finish(lease, record.as_ptr(), record.len(), NOW_MS)
                };
                assert_worker_payloads_drained_before_claim();
                result
            });
            wait_for_signing_pause();
            let counted_at_pause = viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .worker_count();
            // Always release the worker before assertions about retirement, so a
            // changed rejection status cannot strand the test's native worker.
            let retirement = if invalidate {
                crate::vault_viewing_invalidate()
            } else {
                crate::vault_round_conceal_request(reviewed.request_retire.clone())
            };
            let escalation = (!invalidate)
                .then(|| crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()));
            let still_counted = viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .worker_count();
            release_signing_pause();
            let result = worker.join().unwrap();
            assert_eq!(retirement, VaultNativeStatus::Pending);
            assert_eq!(counted_at_pause, 1);
            if let Some(escalation) = escalation {
                assert_eq!(escalation, VaultNativeStatus::Pending);
            }
            assert_eq!(still_counted, 1);
            assert_eq!(result.status, VaultNativeStatus::ViewingStale);
            assert_eq!(result.response.display.bytes, [0; 32]);
            assert_eq!(result.response.acknowledgement.bytes, [0; 32]);
            {
                let viewing = viewing_api::owner().lock().unwrap();
                assert_eq!(viewing.scans.round.worker_count(), 0);
                assert!(viewing.scans.round.accepted.is_none());
            }
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            let drained = if invalidate {
                crate::vault_viewing_invalidate()
            } else {
                crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone())
            };
            assert_eq!(drained, VaultNativeStatus::Ok);
            assert!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .scans
                    .round
                    .closing
                    .is_none()
            );
            // SAFETY: The original public record remains live and unchanged.
            let stale_lease = unsafe {
                crate::vault_custody_round_finish(
                    approved.lease,
                    setup.selection.payload.as_ptr(),
                    setup.selection.payload.len(),
                    NOW_MS,
                )
            };
            assert_eq!(
                stale_lease.status,
                if invalidate {
                    VaultNativeStatus::ViewingUnavailable
                } else {
                    VaultNativeStatus::InvalidLease
                },
            );
            assert_eq!(stale_lease.response.display.bytes, [0; 32]);
            assert_eq!(stale_lease.response.acknowledgement.bytes, [0; 32]);
            if let Some((predecessor, _)) = setup.predecessor {
                let old = crate::vault_round_redisplay(predecessor.into(), NOW_MS);
                let bytes = Buffer(old.metadata_json);
                assert_eq!(old.status, VaultNativeStatus::ViewingStale);
                assert!(bytes.bytes().is_empty());
            }
        }
    }
}
