//! Approval ownership regressions using the existing public synthetic wallet.

use super::*;
use vault_store::native_vault::seed_derivations_on_this_thread;

fn complete_response(index: usize, unsigned: &Unsigned, handle: VaultRoundResponseHandle) {
    if index == 1 {
        let (_, response) = displayed_move_in(handle);
        completes_move_in(unsigned, &response, &wallet());
    } else {
        let (_, response) = displayed(handle);
        if index == 3 {
            completes_shielding(unsigned, &response, &wallet());
        } else {
            completes(unsigned, &response, &wallet());
        }
    }
}

fn review_arc() -> Arc<RoundReviewData> {
    let owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &owner.state else {
        panic!("round")
    };
    let RoundSession::Active(round) = round.as_ref() else {
        panic!("active")
    };
    let ActiveRoundPhase::Reviewing(review) = &round.phase else {
        panic!("review")
    };
    Arc::clone(&review.review)
}

#[test]
fn pq_approval_rollback_keeps_the_review_and_rejects_old_authority() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    for (index, unsigned) in each_kind().into_iter().enumerate() {
        let reviewed = review(&request(0x71, &unsigned)).unwrap();
        let frozen = review_arc();
        let first = reviewed.approve().unwrap();
        let foreign = VaultNativeToken { bytes: [7; 32] }; // RED: foreign rollback
        assert_eq!(
            crate::vault_round_rollback(foreign).status,
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            crate::vault_round_rollback(first.clone()).status,
            VaultNativeStatus::Ok
        );
        assert!(Arc::ptr_eq(&frozen, &review_arc()));
        let second = reviewed.approve().unwrap();
        assert_ne!(first.bytes, second.bytes);
        let stale = first; // RED: rolled-back lease
        let before = seed_derivations_on_this_thread();
        assert_eq!(
            finish_with(stale, &selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(seed_derivations_on_this_thread(), before);
        complete_response(
            index,
            &unsigned,
            finish_with(second.clone(), &selection).unwrap(),
        );
        let duplicate = second; // RED: consumed lease
        assert_eq!(
            finish_with(duplicate, &selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(
            crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
            VaultNativeStatus::Ok
        );
        assert_retired();
    }
}

#[test]
fn pq_approval_revoked_lease_cannot_consume_a_successor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    for (index, unsigned) in each_kind().into_iter().enumerate() {
        let old = review(&request(0x71, &unsigned)).unwrap();
        let revoked = old.approve().unwrap();
        assert_eq!(
            crate::vault_round_conceal_request(old.request_retire),
            VaultNativeStatus::Ok
        );
        let successor = review(&request(0x72, &unsigned)).unwrap();
        let current = successor.approve().unwrap();
        assert_ne!(revoked.bytes, current.bytes);
        let candidate = revoked; // RED: revoked lease
        let before = seed_derivations_on_this_thread();
        assert_eq!(
            finish_with(candidate, &selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(seed_derivations_on_this_thread(), before);
        complete_response(index, &unsigned, finish_with(current, &selection).unwrap());
        assert_eq!(
            crate::vault_round_terminal_cancel(successor.terminal_cancel),
            VaultNativeStatus::Ok
        );
        assert_retired();
    }
}

fn arm(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, _) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    *state.lock().unwrap() = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
}

fn wait(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, wake) = pause.get().unwrap();
    let mut state = state.lock().unwrap();
    while !state.reached {
        state = wake.wait(state).unwrap();
    }
}

fn release(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, wake) = pause.get().unwrap();
    state.lock().unwrap().released = true;
    wake.notify_all();
}

fn assert_no_publication() {
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
}

fn finish_and_check_drain(lease: VaultNativeToken, payload: &[u8]) -> Option<VaultNativeStatus> {
    WORKER_PAYLOAD_PROBES.with(|count| assert_eq!(count.get(), 0));
    WORKER_DRAIN_VIOLATIONS.with(|count| count.set(0));
    let result = finish(RoundLease::from_token(lease), payload).err();
    WORKER_PAYLOAD_PROBES.with(|count| assert_eq!(count.get(), 0));
    WORKER_DRAIN_VIOLATIONS.with(|count| assert_eq!(count.get(), 0));
    result
}

#[test]
fn pq_approval_selection_change_after_record_validation_refuses_before_signing() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let reviewed = review(&request(0x71, &unsigned())).unwrap();
    let lease = reviewed.approve().unwrap();
    arm(&FINISH_AUTHORIZATION_PAUSE);
    let worker = std::thread::spawn(move || {
        let before = seed_derivations_on_this_thread();
        let result = finish_and_check_drain(lease, &selection.payload);
        (result, seed_derivations_on_this_thread() - before)
    });
    wait(&FINISH_AUTHORIZATION_PAUSE);
    let invalidate = true; // RED: authorization currentness
    if invalidate {
        assert_eq!(
            crate::vault_viewing_invalidate(),
            VaultNativeStatus::Pending
        );
    }
    release(&FINISH_AUTHORIZATION_PAUSE);
    let (error, derivations) = worker.join().unwrap();
    assert_eq!(error, Some(VaultNativeStatus::ViewingStale));
    // The original custody-record validation derives once before the pause.
    // The stale authorization prevents the additional PQ signing derivation.
    assert_eq!(derivations, 1);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_no_publication();
}

#[test]
fn pq_approval_cancel_before_publication_blocks_all_four_actions() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    for unsigned in each_kind() {
        let reviewed = review(&request(0x71, &unsigned)).unwrap();
        let lease = reviewed.approve().unwrap();
        let payload = selection.payload.to_vec();
        let duplicate_lease = lease.clone();
        arm(&SIGNING_PAUSE);
        let worker = std::thread::spawn(move || finish_and_check_drain(lease, &payload));
        wait(&SIGNING_PAUSE);
        let cancel = true; // RED: publication cancellation
        if cancel {
            assert_eq!(
                crate::vault_round_conceal_request(reviewed.request_retire.clone()),
                VaultNativeStatus::Pending
            );
        }
        let duplicate = finish_with(duplicate_lease, &selection).err();
        release(&SIGNING_PAUSE);
        let result = worker.join().unwrap();
        assert_eq!(duplicate, Some(VaultNativeStatus::InvalidLease));
        assert_eq!(result, Some(VaultNativeStatus::ViewingStale));
        assert_eq!(
            crate::vault_round_conceal_request(reviewed.request_retire),
            VaultNativeStatus::Ok
        );
        assert_no_publication();
    }
}

#[test]
fn pq_approval_selection_change_before_publication_discards_the_signed_response() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let reviewed = review(&request(0x71, &unsigned())).unwrap();
    let lease = reviewed.approve().unwrap();
    arm(&SIGNING_PAUSE);
    let worker = std::thread::spawn(move || finish_and_check_drain(lease, &selection.payload));
    wait(&SIGNING_PAUSE);
    let invalidate = true; // RED: publication selection change
    if invalidate {
        assert_eq!(
            crate::vault_viewing_invalidate(),
            VaultNativeStatus::Pending
        );
    }
    release(&SIGNING_PAUSE);
    assert_eq!(
        worker.join().unwrap(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_no_publication();
}

#[test]
fn pq_approval_changed_fresh_identity_or_account_never_returns_a_response() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    enable(true);
    let request = request(0x71, &unsigned());
    let material = public_bip39_vault(NetworkId::Testnet);
    let base = material.process_viewing_identity().unwrap();
    let passphrase =
        vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(b"other".to_vec()))
            .unwrap();
    let other = material
        .process_viewing_identity_with_passphrase(&passphrase)
        .unwrap();
    let hash = base.review_pq_transparent(&request).unwrap().hash();
    let authorized = &other; // RED: changed viewing identity
    let operation = base
        .prepare_pq_transparent(request.clone())
        .unwrap()
        .approve(hash)
        .unwrap();
    let lease = Zeroizing::new(*operation.lease_bytes());
    let before = seed_derivations_on_this_thread();
    let result = public_bip39_vault(NetworkId::Testnet)
        .finish_pq_transparent_authorized(operation, &lease, None, authorized);
    assert_eq!(result.err(), Some(VaultPqError::IdentityMismatch));
    assert_eq!(seed_derivations_on_this_thread() - before, 1);
    let changed_account = true; // RED: changed selected account
    let (passphrase, authorized) = if changed_account {
        (Some(&passphrase), &other)
    } else {
        (None, &base)
    };
    let operation = base
        .prepare_pq_transparent(request)
        .unwrap()
        .approve(hash)
        .unwrap();
    let lease = Zeroizing::new(*operation.lease_bytes());
    let result = public_bip39_vault(NetworkId::Testnet)
        .finish_pq_transparent_authorized(operation, &lease, passphrase, authorized);
    assert_eq!(
        result.err(),
        Some(VaultPqError::Request(PqError::WrongAccount))
    );
}
