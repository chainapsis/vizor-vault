//! Approval ownership regressions using the existing public synthetic wallet.

use super::*;
use crate::viewing_api::wallet_selection;
use vault_store::native_vault::seed_derivations_on_this_thread;

fn for_each_action(
    check: impl Fn(&InstalledSelection, &PqWallet, usize, &Unsigned, &PqTransparentRequest),
) {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_on(network);
        let account = account_for(network, None);
        let wallet = PqWallet::public_on(network, "").unwrap();
        for (index, unsigned) in actions_for(&wallet).iter().enumerate() {
            let request = request_for(0x71, network, account, unsigned);
            check(&selection, &wallet, index, unsigned, &request);
            assert_retired();
        }
    }
}

fn complete_response(
    wallet: &PqWallet,
    index: usize,
    unsigned: &Unsigned,
    request: &PqTransparentRequest,
    handle: VaultRoundResponseHandle,
) {
    let (_, response) = if index == 1 {
        displayed_move_in(handle)
    } else {
        displayed(handle)
    };
    response.verify_binding(request).unwrap();
    match index {
        0 | 2 => completes(unsigned, &response, wallet),
        1 => completes_move_in(unsigned, &response, wallet),
        3 => completes_shielding(unsigned, &response, wallet),
        _ => panic!("unexpected action"),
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
    for_each_action(|selection, wallet, index, unsigned, request| {
        let reviewed = review(request).unwrap();
        let frozen = review_arc();
        let first = reviewed.approve().unwrap();
        let foreign = VaultNativeToken { bytes: [7; 32] }; // RED: foreign rollback
        assert_eq!(
            crate::vault_round_rollback(foreign),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            crate::vault_round_rollback(first.clone()),
            VaultNativeStatus::Ok
        );
        assert!(Arc::ptr_eq(&frozen, &review_arc()));
        let second = reviewed.approve().unwrap();
        assert!(first.bytes != second.bytes);
        let stale = first; // RED: rolled-back lease
        let before = signing_activity();
        assert_eq!(
            finish_with(stale, selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(signing_activity(), before);
        complete_response(
            wallet,
            index,
            unsigned,
            request,
            finish_with(second.clone(), selection).unwrap(),
        );
        let duplicate = second; // RED: consumed lease
        let before = signing_activity();
        assert_eq!(
            finish_with(duplicate, selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(signing_activity(), before);
        assert_eq!(
            crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
            VaultNativeStatus::Ok
        );
    });
}

#[test]
fn pq_approval_revoked_lease_cannot_consume_a_successor() {
    for_each_action(|selection, wallet, index, unsigned, request| {
        let old = review(request).unwrap();
        let revoked = old.approve().unwrap();
        assert_eq!(
            crate::vault_round_conceal_request(old.request_retire),
            VaultNativeStatus::Ok
        );
        let next = request_for(
            0x72,
            request.network(),
            request.account_commitment(),
            unsigned,
        );
        let successor = review(&next).unwrap();
        let current = successor.approve().unwrap();
        assert!(revoked.bytes != current.bytes);
        let candidate = revoked; // RED: revoked lease
        let before = signing_activity();
        assert_eq!(
            finish_with(candidate, selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(signing_activity(), before);
        complete_response(
            wallet,
            index,
            unsigned,
            &next,
            finish_with(current, selection).unwrap(),
        );
        assert_eq!(
            crate::vault_round_terminal_cancel(successor.terminal_cancel),
            VaultNativeStatus::Ok
        );
    });
}

type Pause = OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>;

enum FinishPoint {
    AfterValidation,
    BeforePublication,
}

struct ReleaseOnDrop(&'static Pause);

impl Drop for ReleaseOnDrop {
    fn drop(&mut self) {
        let (state, wake) = self.0.get().unwrap();
        let mut state = state.lock().unwrap();
        state.armed = false;
        state.released = true;
        wake.notify_all();
    }
}

fn assert_no_publication() {
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    assert!(viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_count(), 0);
    drop(viewing);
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

/// Borrow the fixture record until the worker drains. Always release the
/// worker, even if an assertion in the interrupting operation fails.
fn interrupt_finish<T>(
    point: FinishPoint,
    lease: VaultNativeToken,
    payload: &[u8],
    interrupt: impl FnOnce() -> T,
) -> T {
    let (pause, signed) = match point {
        FinishPoint::AfterValidation => (&FINISH_AUTHORIZATION_PAUSE, 0),
        FinishPoint::BeforePublication => (&SIGNING_PAUSE, 1),
    };
    let (state, wake) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    *state.lock().unwrap() = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
    std::thread::scope(|scope| {
        let release = ReleaseOnDrop(pause);
        let worker = scope.spawn(move || {
            let before = seed_derivations_on_this_thread();
            let error = finish_and_check_drain(lease, payload);
            (
                error,
                seed_derivations_on_this_thread() - before,
                test_activity::counts(),
            )
        });
        let reached = wake
            .wait_timeout_while(state.lock().unwrap(), Duration::from_secs(90), |state| {
                !state.reached
            })
            .unwrap()
            .0
            .reached;
        assert!(reached, "finish did not reach the requested pause");
        let interrupted = interrupt();
        drop(release);
        let (error, derivations, activity) = worker.join().unwrap();
        assert_eq!(error, Some(VaultNativeStatus::ViewingStale));
        // The record is validated once. Only the later pause also reaches
        // signing and derives the seed for the fresh selected identity.
        assert_eq!(activity, (1, signed, 0));
        assert_eq!(derivations, 1 + signed);
        interrupted
    })
}

fn approved_payment(network: NetworkId, word: Option<&str>) -> VaultNativeToken {
    let wallet = PqWallet::public_on(network, word.unwrap_or_default()).unwrap();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let request = request_for(0x71, network, account_for(network, word), &unsigned);
    review(&request).unwrap().approve().unwrap()
}

#[test]
fn pq_approval_selection_change_after_record_validation_refuses_before_signing() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let lease = approved_payment(NetworkId::Testnet, None);
    interrupt_finish(
        FinishPoint::AfterValidation,
        lease,
        &selection.payload,
        || {
            assert_eq!(
                crate::vault_viewing_invalidate(),
                VaultNativeStatus::Pending
            );
        },
    );
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_no_publication();
}

#[test]
fn mainnet_lock_after_record_validation_prevents_signing() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_on(NetworkId::Mainnet);
    let lease = approved_payment(NetworkId::Mainnet, None);
    interrupt_finish(
        FinishPoint::AfterValidation,
        lease,
        &selection.payload,
        || {
            assert_eq!(wallet_selection::lock(), VaultNativeStatus::Pending);
        },
    );
    assert_eq!(wallet_selection::lock(), VaultNativeStatus::Ok);
    assert!(viewing_api::snapshot().is_err());
    assert_no_publication();
}

#[test]
fn pq_approval_cancel_before_publication_blocks_all_four_actions() {
    for_each_action(|selection, _, _, _, request| {
        let reviewed = review(request).unwrap();
        let lease = reviewed.approve().unwrap();
        let duplicate = lease.clone();
        interrupt_finish(
            FinishPoint::BeforePublication,
            lease,
            &selection.payload,
            || {
                assert_eq!(
                    crate::vault_round_conceal_request(reviewed.request_retire.clone()),
                    VaultNativeStatus::Pending
                );
                let before = signing_activity();
                assert_eq!(
                    finish_with(duplicate, selection).err(),
                    Some(VaultNativeStatus::InvalidLease)
                );
                assert_eq!(signing_activity(), before);
            },
        );
        assert_eq!(
            crate::vault_round_conceal_request(reviewed.request_retire),
            VaultNativeStatus::Ok
        );
        assert_no_publication();
    });
}

#[test]
fn pq_approval_selection_change_before_publication_discards_the_signed_response() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let lease = approved_payment(NetworkId::Testnet, None);
    interrupt_finish(
        FinishPoint::BeforePublication,
        lease,
        &selection.payload,
        || {
            assert_eq!(
                crate::vault_viewing_invalidate(),
                VaultNativeStatus::Pending
            );
        },
    );
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_no_publication();
}

#[test]
fn mainnet_wallet_switch_before_publication_discards_the_signed_response() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_on(NetworkId::Mainnet);
    let old = Arc::downgrade(&viewing_api::snapshot().unwrap().identity);
    let lease = approved_payment(NetworkId::Mainnet, None);
    let ticket = interrupt_finish(
        FinishPoint::BeforePublication,
        lease,
        &selection.payload,
        || {
            let ticket = wallet_selection::begin_switch().unwrap();
            assert_eq!(
                wallet_selection::poll_switch(&ticket),
                VaultNativeStatus::Pending
            );
            ticket
        },
    );
    assert_eq!(
        wallet_selection::cancel_switch(&ticket),
        VaultNativeStatus::Ok
    );
    assert_eq!(old.strong_count(), 0);
    assert!(viewing_api::snapshot().is_err());
    assert_no_publication();
}

#[test]
fn mainnet_completed_wallet_switch_retires_the_signing_owner() {
    use sha2::{Digest, Sha256};
    use vault_store::{multi_wallet::*, native_vault::VaultDraft};

    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Mainnet;
    // Public BIP39 vectors with all-zero and all-one entropy, both without funds.
    let a = public_bip39_vault(network);
    let mut words = [2047_u16; 24];
    words[23] = (7 << 8) | u16::from(Sha256::digest([0xff_u8; 32])[0]);
    let b = VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap();
    let account_a = a.account_export().unwrap().account_commitment;
    let account_b = b.account_export().unwrap().account_commitment;
    assert!(account_a != account_b);
    let pin_a = Passcode::from_digits(b"123456").unwrap();
    let pin_b = Passcode::from_digits(b"234567").unwrap();
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let clock = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), clock);
    let reserve = |budget: &mut AttemptBudget, kind| {
        let reserved = budget.begin(kind, clock, &root).unwrap();
        let persisted = reserved.checkpoint().to_vec();
        budget.acknowledge_reserved(reserved, &persisted).unwrap()
    };
    for (pin, material) in [(&pin_a, a), (&pin_b, b)] {
        let plain = WalletPlaintext::from_material(material, "Public fixture", 0).unwrap();
        let mut attempt = reserve(&mut budget, AttemptKind::Duplicate);
        document.add(pin, plain, &mut attempt).unwrap();
        budget.complete(attempt, clock).unwrap();
    }

    let mut select = |document: &mut VaultDocument, ticket, pin: &Passcode, expected| {
        let ready = wallet_selection::poll_switch(&ticket);
        assert_eq!(ready, VaultNativeStatus::Ok);
        let mut attempt = reserve(&mut budget, AttemptKind::Unlock);
        let opened = document.unlock(pin, &mut attempt).unwrap();
        budget.complete(attempt, clock).unwrap();
        let write = document.prepare_write(&root).unwrap();
        let persisted = write.bytes().to_vec();
        let receipt = write.acknowledge(&persisted).unwrap();
        assert_eq!(
            wallet_selection::commit_switch(ticket, opened, &receipt),
            VaultNativeStatus::Ok
        );
        let action = wallet_selection::begin_action().unwrap();
        assert!(wallet_selection::document_is_current(&action, document));
        let snapshot = viewing_api::snapshot().unwrap();
        let account = snapshot.identity.signing_account().account_context();
        assert_eq!(account.network(), network);
        assert!(account.account_commitment() == expected);
        (
            action,
            snapshot.generation,
            Arc::downgrade(&snapshot.identity),
        )
    };
    let start = wallet_selection::begin_switch().unwrap();
    let (first, generation_a, old) = select(&mut document, start, &pin_a, account_a);
    let wallet = PqWallet::public_on(network, "").unwrap();
    let payment = wallet.build(&wallet.payment().unwrap()).unwrap();
    let request = request_for(0x71, network, account_a, &payment);
    let reviewed = review(&request).unwrap();
    let lease = reviewed.approve().unwrap();
    let payload = wallet_selection::read_selected(&document)
        .unwrap()
        .canonical_payload()
        .unwrap();
    let ticket = interrupt_finish(
        FinishPoint::BeforePublication,
        lease.clone(),
        payload.as_slice(),
        || {
            let ticket = wallet_selection::begin_switch().unwrap();
            assert_eq!(
                wallet_selection::poll_switch(&ticket),
                VaultNativeStatus::Pending
            );
            ticket
        },
    );
    drop(payload);
    let (second, generation_b, other) = select(&mut document, ticket, &pin_b, account_b);
    assert_no_publication();
    assert_eq!(old.strong_count(), 0);
    assert!(first.selection() != second.selection());
    assert_ne!(generation_a, generation_b);

    let reject_old = |payload: &[u8]| {
        let before = signing_activity();
        assert!(!wallet_selection::action_is_current(&first));
        assert_eq!(
            reviewed.approve().err(),
            Some(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            finish_and_check_drain(lease.clone(), payload),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(signing_activity(), before);
    };
    let before = signing_activity();
    assert_eq!(
        scan(&request).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert_eq!(signing_activity(), before);
    assert_retired();
    {
        let read = wallet_selection::read_selected(&document).unwrap();
        assert_eq!(signing_activity().1, before.1 + 1);
        let export = read
            .with_material(|material| material.account_export())
            .unwrap()
            .unwrap();
        assert!(export.account_commitment == account_b);
        let payload = read.canonical_payload().unwrap();
        drop(read);
        reject_old(payload.as_slice());
    }

    let back = wallet_selection::begin_switch().unwrap();
    let (restored, generation, _) = select(&mut document, back, &pin_a, account_a);
    assert_eq!(other.strong_count(), 0);
    assert!(restored.selection() == first.selection());
    assert!(generation != generation_a && generation != generation_b);
    assert!(!wallet_selection::action_is_current(&second));
    let fresh = request_for(0x72, network, account_a, &payment);
    let current = review(&fresh).unwrap();
    let payload = wallet_selection::read_selected(&document)
        .unwrap()
        .canonical_payload()
        .unwrap();
    reject_old(payload.as_slice());
    let approved = current.approve().unwrap();
    let signed = finish(RoundLease::from_token(approved), payload.as_slice()).unwrap();
    drop(payload);
    complete_response(&wallet, 0, &payment, &fresh, signed.response.into());
    assert_eq!(
        crate::vault_round_terminal_cancel(current.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn mainnet_hidden_close_drains_signing_and_restores_only_the_base_account() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_on(NetworkId::Mainnet);
    open_hidden_vault(&selection);
    let hidden = Arc::downgrade(&viewing_api::snapshot().unwrap().identity);
    let lease = approved_payment(NetworkId::Mainnet, Some(HIDDEN));
    let close = interrupt_finish(
        FinishPoint::BeforePublication,
        lease.clone(),
        &selection.payload,
        || {
            let close = crate::vault_passphrase_context_close_begin();
            assert_eq!(close.status, VaultNativeStatus::Ok);
            assert_eq!(
                crate::vault_passphrase_context_close_commit(close.close.clone()),
                VaultNativeStatus::Pending
            );
            close.close
        },
    );
    assert_eq!(
        crate::vault_passphrase_context_close_commit(close),
        VaultNativeStatus::Ok
    );
    assert_eq!(hidden.strong_count(), 0);
    let restored = viewing_api::snapshot().unwrap();
    let account = restored.identity.signing_account().account_context();
    assert_eq!(account.network(), NetworkId::Mainnet);
    assert!(account.account_commitment() == selection.account_commitment);
    let before = signing_activity();
    assert_eq!(
        finish_with(lease, &selection).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert_eq!(signing_activity(), before);
    assert_retired();
}

#[test]
fn pq_approval_changed_fresh_identity_or_account_never_returns_a_response() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_on(network);
        let base = viewing_api::snapshot().unwrap().identity;
        let wallet = PqWallet::public_on(network, "").unwrap();
        let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
        let request = request_for(0x71, network, account_for(network, None), &unsigned);
        let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
            HIDDEN.as_bytes().to_vec(),
        ))
        .unwrap();
        let other = public_bip39_vault(network)
            .process_viewing_identity_with_passphrase(&passphrase)
            .unwrap();
        let hash = base.review_pq_transparent(&request).unwrap().hash();
        let finish_as = |authorized: &VaultProcessViewingIdentity| {
            let operation = base
                .prepare_pq_transparent(request.clone())
                .unwrap()
                .approve(hash)
                .unwrap();
            let lease = Zeroizing::new(*operation.lease_bytes());
            let material = public_bip39_vault(network);
            let before = seed_derivations_on_this_thread();
            let result = material.finish_pq_transparent_authorized(
                operation,
                &lease,
                Some(&passphrase),
                authorized,
            );
            (result.err(), seed_derivations_on_this_thread() - before)
        };
        // A foreign selection fails on the commitment before the seed. With
        // matching selection the wrong passphrase fails the fresh identity check.
        assert_eq!(
            finish_as(&other),
            (Some(VaultPqError::Request(PqError::WrongAccount)), 0)
        );
        assert_eq!(finish_as(&base), (Some(VaultPqError::IdentityMismatch), 1));
    }
}
