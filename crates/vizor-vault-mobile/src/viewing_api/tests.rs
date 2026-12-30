use super::*;
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

fn payload() -> Zeroizing<Vec<u8>> {
    static PUBLIC: std::sync::OnceLock<[u8; 80]> = std::sync::OnceLock::new();
    Zeroizing::new(
        PUBLIC
            .get_or_init(|| {
                let mut words = Zeroizing::new([0u16; WORD_COUNT]);
                words[23] = 102;
                let draft =
                    VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();

                *draft
                    .complete_restore()
                    .unwrap()
                    .protected_payload()
                    .unwrap()
            })
            .to_vec(),
    )
}

#[test]
fn poisoned_viewing_cleanup_releases_hidden_and_base_owners_and_keeps_poison() {
    for poisoned in ["viewing", "session", "draft"] {
        let _global = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        open_hidden(
            &payload,
            b"public test passphrase",
            b"public test passphrase",
        );
        let (base, identity, authorization) = {
            let viewing = owner().lock().unwrap();
            let hidden = viewing.selection.active_hidden.as_ref().unwrap();
            (
                Arc::downgrade(viewing.selection.base_ready.as_ref().unwrap()),
                Arc::downgrade(&hidden.identity),
                Arc::downgrade(&hidden.authorization),
            )
        };
        let draft = if poisoned == "draft" {
            vault_api::poison_with_draft_for_test()
        } else {
            let result = vault_api::vault_custody_create();
            assert_eq!(result.status, VaultNativeStatus::Ok);
            let panic = catch_unwind(|| {
                if poisoned == "viewing" {
                    let _owner = owner().lock().unwrap();
                    panic!("test-only viewing poison");
                } else {
                    let _owner = OWNER.get().unwrap().lock().unwrap();
                    panic!("test-only session poison");
                }
            });
            assert!(panic.is_err());
            result.lease
        };
        // These are terminal cleanup entry points, not normal recovery.
        let status = match poisoned {
            "viewing" => vault_viewing_invalidate(),
            "session" => vault_passphrase_context_close_begin().status,
            _ => vault_api::vault_custody_abort(draft.clone()),
        };
        assert_eq!(status, VaultNativeStatus::Internal);
        assert_eq!(base.strong_count(), 0);
        assert_eq!(identity.strong_count(), 0);
        assert_eq!(authorization.strong_count(), 0);
        vault_api::assert_draft_empty_for_test();
        assert!(crate::ensure_custody_healthy().is_err());
        assert_eq!(
            crate::address_api::address_scan_begin().status,
            VaultNativeStatus::Internal
        );
        assert_eq!(
            crate::vault_native_cancel_handle(draft),
            VaultNativeStatus::Internal
        );
    }
}

#[test]
fn poisoned_worker_drops_release_claims_before_drain_accounting() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(
        &payload,
        b"public test passphrase",
        b"public test passphrase",
    );
    let (claim, authorization, identity) = {
        let mut viewing = owner().lock().unwrap();
        let hidden = viewing.selection.active_hidden.as_ref().unwrap();
        let weak_auth = Arc::downgrade(&hidden.authorization);
        let weak_identity = Arc::downgrade(&hidden.identity);
        let claim = selected_authorization_claim(&viewing, viewing.selection.generation).unwrap();
        let worker =
            round_api::arm_worker_for_test(&mut viewing, claim.identity_arc(), Some(claim));
        (worker, weak_auth, weak_identity)
    };
    assert!(
        catch_unwind(|| {
            let _owner = owner().lock().unwrap();
            panic!("test-only worker drain poison");
        })
        .is_err()
    );
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Internal);
    assert_eq!(cleanup_lock().scans.round.worker_count(), 1);
    assert!(authorization.strong_count() > 0);
    drop(claim);
    assert_eq!(cleanup_lock().scans.round.worker_count(), 0);
    assert_eq!(authorization.strong_count(), 0);
    assert_eq!(identity.strong_count(), 0);
    assert!(is_poisoned());
}

#[test]
fn poisoned_export_drop_releases_identity_before_accounting() {
    let _global = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let snapshot = snapshot().unwrap();
    let identity = Arc::downgrade(&snapshot.identity);
    let claim = SelectedExportClaim {
        viewing: Some(SelectedDisclosureClaim {
            snapshot,
            network: selected_network(),
            activation_epoch: network::activation_epoch(),
        }),
    };
    owner().lock().unwrap().selection.export_worker_claims = 1;
    assert!(
        catch_unwind(|| {
            let _owner = owner().lock().unwrap();
            panic!("test-only export drain poison");
        })
        .is_err()
    );
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Internal);
    assert_eq!(cleanup_lock().selection.export_worker_claims, 1);
    assert_eq!(identity.strong_count(), 1);
    drop(claim);
    assert_eq!(cleanup_lock().selection.export_worker_claims, 0);
    assert_eq!(identity.strong_count(), 0);
    assert!(is_poisoned());
}

#[test]
fn poisoned_draft_refuses_new_hidden_identity_before_cleanup() {
    let _global = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    vault_api::poison_with_draft_for_test();
    assert_eq!(
        vault_passphrase_context_begin().status,
        VaultNativeStatus::Internal
    );
}

#[test]
fn poisoned_draft_refuses_base_identity_reinstallation_after_cleanup() {
    let _global = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let draft = vault_api::poison_with_draft_for_test();
    assert_eq!(
        vault_api::vault_custody_abort(draft),
        VaultNativeStatus::Internal
    );
    assert_eq!(
        vault_viewing_install_begin().status,
        VaultNativeStatus::Internal
    );
}

#[test]
fn poisoned_common_cancel_erases_attached_hidden_identity_and_draft() {
    let _global = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(
        &payload,
        b"public test passphrase",
        b"public test passphrase",
    );
    let (identity, authorization) = {
        let viewing = owner().lock().unwrap();
        let hidden = viewing.selection.active_hidden.as_ref().unwrap();
        (
            Arc::downgrade(&hidden.identity),
            Arc::downgrade(&hidden.authorization),
        )
    };
    let token = vault_api::poison_with_draft_for_test();
    assert_eq!(
        crate::vault_native_cancel_handle(token),
        VaultNativeStatus::Internal
    );
    assert_eq!(identity.strong_count(), 0);
    assert_eq!(authorization.strong_count(), 0);
    vault_api::assert_draft_empty_for_test();
}

fn random_payload() -> Zeroizing<Vec<u8>> {
    let draft = VaultDraft::generate_for_network(NetworkId::Mainnet).unwrap();
    let words = draft.word_indices().unwrap();

    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
    Zeroizing::new(
        draft
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
            .to_vec(),
    )
}

fn submit(context: VaultNativeToken, first: &[u8], second: &[u8]) -> VaultNativeStatus {
    // SAFETY: Test slices remain readable for this call.
    unsafe {
        vault_passphrase_context_submit(
            context,
            first.as_ptr(),
            first.len(),
            second.as_ptr(),
            second.len(),
        )
    }
}

#[test]
fn expired_passphrase_scope_retires_authorization_before_a_protected_read() {
    let _serial = crate::global_c_abi_test_guard();
    reset_for_test();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(
        submit(begun.context.clone(), b"public fixture", b"public fixture"),
        VaultNativeStatus::Ok
    );
    {
        let mut owner = healthy_lock().unwrap();
        owner.selection.pending_hidden.as_mut().unwrap().opened_at =
            Instant::now() - crate::SESSION_TIMEOUT;
    }
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.pending_hidden.is_none());
    assert!(owner.selection.base_ready.is_some());
    drop(owner);
    assert_eq!(
        submit(begun.context, b"a", b"a"),
        VaultNativeStatus::ViewingStale
    );
    reset_for_test();
}

fn open_hidden(payload: &[u8], first: &[u8], second: &[u8]) -> VaultNativeToken {
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(
        submit(begun.context.clone(), first, second),
        VaultNativeStatus::Ok
    );
    // SAFETY: Test payload remains readable for this call.
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(begun.context.clone()),
        VaultNativeStatus::Ok
    );
    begun.context
}

fn install_public_selected_slot(payload: &[u8]) -> [u8; 16] {
    use vizor_vault_store::multi_wallet::*;
    reset_for_test();
    crate::install_viewing_for_test(payload);
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let now = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), now);
    let reserve = budget.begin(AttemptKind::Duplicate, now, &root).unwrap();
    let readback = reserve.checkpoint().to_vec();
    let mut attempt = budget.acknowledge_reserved(reserve, &readback).unwrap();
    let mut words = [0; 24];
    words[23] = 102;
    let plain = WalletPlaintext::from_material(
        VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap(),
        "public fixture",
        1,
    )
    .unwrap();
    let selected = document
        .add_opened(
            &Passcode::from_digits(b"123456").unwrap(),
            plain,
            &mut attempt,
        )
        .unwrap()
        .into_parts()
        .0;
    budget.complete(attempt, now).unwrap();
    let id = selected.selection().wallet_id();
    healthy_lock().unwrap().selection.wallet = Some(Arc::new(selected));
    id
}

#[test]
fn vault_persona_survives_network_switches_and_follows_the_extra_word() {
    let _serial = crate::global_c_abi_test_guard();
    let payload = payload();
    install_public_selected_slot(&payload);
    healthy_lock().unwrap().selection.wallet_epoch = 1;
    let session = wallet_selection::session().unwrap();
    // The vault ID, fallback avatar and name, and the account commitment
    // behind the current selection.
    let shown = || {
        let (generation, commitment) = {
            let owner = healthy_lock().unwrap();
            let identity = selected_identity(&owner).unwrap();
            (
                owner.selection.generation.to_le_bytes(),
                *identity
                    .signing_account()
                    .account_context()
                    .account_commitment()
                    .as_bytes(),
            )
        };
        let display = wallet_selection::selected_display_identity(&session, &generation).unwrap();
        (
            (
                String::from_utf8(display[..9].to_vec()).unwrap(),
                display[9],
                String::from_utf8(display[10..].to_vec()).unwrap(),
            ),
            commitment,
        )
    };
    let hidden = |word: &[u8]| {
        open_hidden(&payload, word, word);
        let result = shown();
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        result
    };
    let switch = |target: NetworkId| {
        let begun = network::begin_with_verified_fixture(target as u32, &[1; 32]);
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        if begun.requires_read != 0 {
            // SAFETY: The test payload remains readable for this call.
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_prepare(
                        begun.token.clone(),
                        payload.as_ptr(),
                        payload.len(),
                    )
                },
                VaultNativeStatus::Ok
            );
        }
        assert_eq!(
            crate::vault_network_switch_commit(begun.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(crate::selected_network(), target);
    };

    // Expected IDs and avatars were computed outside Rust from the public words.
    let main = shown();
    // The stored base name wins over a derived one.
    assert_eq!(main.0, ("E628 55DC".into(), 6, "public fixture".into()));
    let main_hidden = hidden(b"public extra word");
    assert_eq!(
        (main_hidden.0.0.as_str(), main_hidden.0.1),
        ("89A7 59DE", 3)
    );
    assert_ne!(main_hidden.0.2, main.0.2);
    let other_hidden = hidden(b"another public word");
    assert_eq!(
        (other_hidden.0.0.as_str(), other_hidden.0.1),
        ("CEC5 D642", 12)
    );
    // Opening the same hidden vault again reproduces its persona, and closing
    // it returns to the base vault's.
    assert_eq!(hidden(b"public extra word"), main_hidden);
    assert_eq!(shown(), main);

    switch(NetworkId::Testnet);
    let test = shown();
    let test_hidden = hidden(b"public extra word");
    // These really are other accounts under the same personas.
    assert_ne!(test.1, main.1);
    assert_ne!(test_hidden.1, main_hidden.1);
    assert_eq!(test.0, main.0);
    assert_eq!(test_hidden.0, main_hidden.0);

    switch(NetworkId::Mainnet);
    assert_eq!(shown(), main);
    assert_eq!(hidden(b"public extra word"), main_hidden);
    reset_for_test();
}

#[test]
fn passphrase_account_activity_stays_in_memory_and_never_reaches_the_standard_log() {
    let _serial = crate::global_c_abi_test_guard();
    let payload = payload();
    let id = install_public_selected_slot(&payload);
    healthy_lock().unwrap().selection.wallet_epoch = 1;
    let session = wallet_selection::session().unwrap();
    let current_binding = || match wallet_selection::current_activity_target(None) {
        Some(wallet_selection::ActivityTarget::Hidden { generation, .. }) => {
            Some(generation.to_le_bytes())
        }
        _ => None,
    };
    let base_generation = healthy_lock().unwrap().selection.generation.to_le_bytes();
    let base_display =
        wallet_selection::selected_display_identity(&session, &base_generation).unwrap();
    let day = 20_000;
    let signed = wallet_selection::ActivityEvent {
        kind: 3,
        day,
        count: 1,
    };
    let base = wallet_selection::activity_append_foreground(&session, &id, &[], signed).unwrap();
    assert_eq!(
        wallet_selection::activity_read_foreground(&session, &id, &base, day)
            .unwrap()
            .as_slice(),
        &[1, 1, 3, 0, 0, 0x4e, 0x20, 1]
    );
    assert!(wallet_selection::activity_is_current_foreground(&session, &id).is_ok());
    // No hidden context: there is no hidden binding and the in-memory log is unavailable.
    assert!(current_binding().is_none());
    assert!(
        wallet_selection::hidden_activity_append_foreground(&session, &base_generation, signed)
            .is_err()
    );
    open_hidden(&payload, b"public extra word", b"public extra word");
    assert!(wallet_selection::selected_display_identity(&session, &base_generation).is_err());
    let extra_generation = healthy_lock().unwrap().selection.generation.to_le_bytes();
    let binding = current_binding().unwrap();
    assert_eq!(binding, extra_generation);
    let extra_display =
        wallet_selection::selected_display_identity(&session, &extra_generation).unwrap();
    assert_ne!(&base_display[..10], &extra_display[..10]);
    for prefix in [&base_display[..10], &extra_display[..10]] {
        assert_eq!(prefix[4], b' ');
        assert!(
            prefix[..4]
                .iter()
                .chain(&prefix[5..9])
                .all(u8::is_ascii_hexdigit)
        );
        assert!((1..=15).contains(&prefix[9]));
    }
    assert_eq!(&base_display[10..], b"public fixture");
    let expected_hidden_name = {
        let viewing = healthy_lock().unwrap();
        let identity = &viewing.selection.active_hidden.as_ref().unwrap().identity;
        account_name_for_origin(
            identity,
            SelectedOrigin::Passphrase,
            viewing.selection.wallet.as_deref(),
        )
        .unwrap()
    };
    assert_eq!(&extra_display[10..], expected_hidden_name.as_bytes());
    // While the passphrase-account vault is open, the standard log can be neither written nor read.
    assert!(wallet_selection::activity_is_current_foreground(&session, &id).is_err());
    assert!(wallet_selection::activity_append_foreground(&session, &id, &base, signed).is_err());
    assert!(wallet_selection::activity_read_foreground(&session, &id, &base, day).is_err());
    // The passphrase-account log follows the same rules but lives only in the hidden context.
    assert_eq!(
        wallet_selection::hidden_activity_read_foreground(&session, &binding, day)
            .unwrap()
            .as_slice(),
        &[1, 0]
    );
    for _ in 0..2 {
        wallet_selection::hidden_activity_append_foreground(&session, &binding, signed).unwrap();
    }
    assert_eq!(
        wallet_selection::hidden_activity_read_foreground(&session, &binding, day)
            .unwrap()
            .as_slice(),
        &[1, 1, 3, 0, 0, 0x4e, 0x20, 2]
    );
    // A ticket from another session cannot reach the hidden log.
    assert!(wallet_selection::hidden_activity_read_foreground(&[9; 8], &binding, day).is_err());
    assert!(
        wallet_selection::hidden_activity_read_foreground(&session, &base_generation, day).is_err()
    );
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert!(wallet_selection::hidden_activity_read_foreground(&session, &binding, day).is_err());
    assert!(wallet_selection::selected_display_identity(&session, &extra_generation).is_err());
    let restored_generation = healthy_lock().unwrap().selection.generation.to_le_bytes();
    assert_eq!(
        wallet_selection::selected_display_identity(&session, &restored_generation).unwrap(),
        base_display
    );
    // The standard log is unchanged by anything the passphrase-account vault did.
    assert_eq!(
        wallet_selection::activity_read_foreground(&session, &id, &base, day)
            .unwrap()
            .as_slice(),
        &[1, 1, 3, 0, 0, 0x4e, 0x20, 1]
    );
    // Reopening the passphrase-account vault starts an empty log.
    open_hidden(&payload, b"public extra word", b"public extra word");
    // Work queued for the closed context must not reach the reopened one.
    assert!(
        wallet_selection::hidden_activity_append_foreground(&session, &binding, signed).is_err()
    );
    let reopened = current_binding().unwrap();
    assert_ne!(reopened, binding);
    assert_eq!(
        wallet_selection::hidden_activity_read_foreground(&session, &reopened, day)
            .unwrap()
            .as_slice(),
        &[1, 0]
    );
    let close = vault_passphrase_context_close_begin();
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert!(wallet_selection::activity_append_foreground(&session, &[0; 16], &[], signed).is_err());
    wallet_selection::lock();
    assert!(wallet_selection::activity_append_foreground(&session, &id, &[], signed).is_err());
    reset_for_test();
}

// Observe selection under the mutex without constructing an admitted snapshot.
fn assert_pending_base_selection(base: &ViewingSnapshot) -> u64 {
    assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
    let owner = owner().lock().unwrap();
    assert_eq!(selected_origin(&owner), Some(SelectedOrigin::Base));
    assert!(
        owner
            .selection
            .base_ready
            .as_deref()
            .unwrap()
            .matches(&base.identity)
    );
    owner.selection.generation
}

#[test]
fn base_prepare_cancel_commit_and_invalidate_never_publish_stale_data() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    let first = vault_viewing_install_begin();
    assert_eq!(first.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
    {
        let owner = owner().lock().unwrap();
        assert!(owner.selection.base_ready.is_none());
        assert!(owner.selection.active_hidden.is_none());
    }
    assert_eq!(
        unsafe {
            vault_custody_viewing_install_prepare(
                first.install.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
    {
        let owner = owner().lock().unwrap();
        assert!(owner.selection.base_ready.is_none());
        assert!(owner.selection.active_hidden.is_none());
    }
    assert_eq!(
        vault_viewing_install_cancel(first.install.clone()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_viewing_install_commit(first.install),
        VaultNativeStatus::ViewingStale
    );
    crate::install_viewing_for_test(payload.as_slice());
    let ready = snapshot().unwrap();
    assert_ne!(ready.generation, 0);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_eq!(
        vault_viewing_status(),
        VaultNativeStatus::ViewingUnavailable
    );
    assert!(!with_publication_fence(ready.generation, |_owner, current| current).unwrap());
}

#[test]
fn late_base_prepare_cannot_clear_or_stage_a_replacement_install() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    let first = vault_viewing_install_begin();
    assert_eq!(first.status, VaultNativeStatus::Ok);
    let stale_identity = Arc::new(
        vault_api::selected_material(payload.as_slice())
            .unwrap()
            .into_process_viewing_identity()
            .unwrap(),
    );
    assert_eq!(
        vault_viewing_install_cancel(first.install.clone()),
        VaultNativeStatus::Ok
    );
    let replacement = vault_viewing_install_begin();
    assert_eq!(replacement.status, VaultNativeStatus::Ok);

    assert_eq!(
        stage_base_identity(first.install, stale_identity, Instant::now()),
        VaultNativeStatus::ViewingStale
    );
    {
        let owner = owner().lock().unwrap();
        let pending = owner.selection.pending.as_ref().unwrap();
        assert_eq!(*pending.token, replacement.install.bytes);
        assert!(pending.staged.is_none());
    }
    assert_eq!(
        unsafe {
            vault_custody_viewing_install_prepare(
                replacement.install.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_viewing_install_commit(replacement.install),
        VaultNativeStatus::Ok
    );
}

#[test]
fn account_disclosure_does_not_borrow_hidden_spending_authorization() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    install_public_selected_slot(&payload);
    open_hidden(&payload, b"hidden", b"hidden");
    let owners = || {
        let viewing = owner().lock().unwrap();
        Arc::strong_count(
            &viewing
                .selection
                .active_hidden
                .as_ref()
                .unwrap()
                .authorization,
        )
    };
    assert_eq!(owners(), 1);
    let intent = [0x79; 32];
    let begun = unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(owners(), 1);
    crate::export_api::authorize_account_for_test(&begun.lease);
    let result = crate::vault_custody_export_finish(begun.lease);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    unsafe { crate::vault_mobile_free(result.response) };
    assert_eq!(owners(), 1);
}

#[test]
fn bare_hidden_identity_cannot_disclose_without_a_selected_slot() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload, b"hidden", b"hidden");
    let owners = || {
        let viewing = owner().lock().unwrap();
        Arc::strong_count(
            &viewing
                .selection
                .active_hidden
                .as_ref()
                .unwrap()
                .authorization,
        )
    };
    assert_eq!(owners(), 1);
    let intent = [0x79; 32];
    // SAFETY: The public intent remains readable for this call.
    let begun = unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    crate::export_api::authorize_account_for_test(&begun.lease);
    let result = crate::vault_custody_export_finish(begun.lease);
    assert_eq!(result.status, VaultNativeStatus::ViewingUnavailable);
    assert_eq!(result.response.len, 0);
    // SAFETY: The ABI owns this result buffer and it is released exactly once.
    unsafe { crate::vault_mobile_free(result.response) };
    assert_eq!(owners(), 1);
}

#[test]
fn hidden_failure_results_zero_every_field() {
    let _guard = crate::global_c_abi_test_guard();
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::ViewingUnavailable);
    assert_eq!(begun.context.bytes, [0; HANDLE_BYTES]);
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::ViewingStale);
    assert_eq!(close.close.bytes, [0; HANDLE_BYTES]);
    let status = vault_passphrase_context_status();
    assert_eq!(status.status, VaultNativeStatus::ViewingUnavailable);
    assert_eq!(status.kind, 0);
    assert_eq!(status.generation, 0);
}

#[test]
fn accepted_hidden_close_joins_only_its_completed_wallet_lock() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload, b"public lock fixture", b"public lock fixture");
    let hidden = snapshot().unwrap();
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(wallet_selection::lock(), VaultNativeStatus::Pending);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close.clone()),
        VaultNativeStatus::Pending
    );
    drop(hidden);
    assert_eq!(wallet_selection::lock(), VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close.clone()),
        VaultNativeStatus::Ok
    );
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload, b"public lock fixture", b"public lock fixture");
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(vault_passphrase_context_status().kind, 2);
}

#[test]
fn wallet_lock_confirms_a_later_close_only_for_its_retired_hidden_generation() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    for hold_claim in [false, true] {
        crate::install_viewing_for_test(&payload);
        open_hidden(&payload, b"public lock fixture", b"public lock fixture");
        let held = hold_claim.then(|| snapshot().unwrap());
        assert_eq!(
            wallet_selection::lock(),
            if hold_claim {
                VaultNativeStatus::Pending
            } else {
                VaultNativeStatus::Ok
            }
        );
        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        if hold_claim {
            assert_eq!(
                vault_passphrase_context_close_commit(closing.close.clone()),
                VaultNativeStatus::Pending
            );
            drop(held);
            assert_eq!(wallet_selection::lock(), VaultNativeStatus::Ok);
        }
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close.clone()),
            VaultNativeStatus::Ok
        );
        crate::install_viewing_for_test(&payload);
        open_hidden(&payload, b"public lock fixture", b"public lock fixture");
        assert!(
            healthy_lock()
                .unwrap()
                .selection
                .locked_hidden_close
                .is_none()
        );
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::ViewingStale
        );
        assert_eq!(vault_passphrase_context_status().kind, 2);
        assert_eq!(wallet_selection::lock(), VaultNativeStatus::Ok);
    }
}

#[test]
fn generic_invalidation_does_not_confirm_an_accepted_hidden_close() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    open_hidden(&payload, b"public lock fixture", b"public lock fixture");
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn context_status_tracks_the_selected_identity_generation_without_exposing_a_capability() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let base = vault_passphrase_context_status();
    assert_eq!((base.status, base.kind), (VaultNativeStatus::Ok, 1));
    assert_ne!(base.generation, 0);
    open_hidden(
        &payload,
        b"public context fixture",
        b"public context fixture",
    );
    let hidden = vault_passphrase_context_status();
    assert_eq!((hidden.status, hidden.kind), (VaultNativeStatus::Ok, 2));
    assert_ne!(hidden.generation, base.generation);
    assert_eq!(hidden.generation, snapshot().unwrap().generation);
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(vault_passphrase_context_status().generation, 0);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    let restored = vault_passphrase_context_status();
    assert_eq!((restored.status, restored.kind), (VaultNativeStatus::Ok, 1));
    assert_ne!(restored.generation, base.generation);
    assert_ne!(restored.generation, hidden.generation);
    open_hidden(
        &payload,
        b"public context fixture",
        b"public context fixture",
    );
    let reopened = vault_passphrase_context_status();
    assert_eq!(reopened.kind, 2);
    assert_ne!(reopened.generation, hidden.generation);
}

#[test]
fn hidden_normalizes_retries_and_publishes_only_after_commit() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let base = snapshot().unwrap();
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let original_context = begun.context.bytes;
    assert_eq!(assert_pending_base_selection(&base), base.generation);
    assert_eq!(
        submit(begun.context.clone(), b"Cafe\xcc\x81", b"typo"),
        VaultNativeStatus::PassphraseMismatch
    );
    assert_eq!(
        *owner()
            .lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .token,
        original_context
    );
    assert_eq!(
        submit(begun.context.clone(), "Café".as_bytes(), b"Cafe\xcc\x81"),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        *owner()
            .lock()
            .unwrap()
            .selection
            .pending_hidden
            .as_ref()
            .unwrap()
            .token,
        original_context
    );
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(assert_pending_base_selection(&base), base.generation);
    assert_eq!(
        vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
    let hidden = snapshot().unwrap();
    assert_ne!(hidden.generation, base.generation);
    assert!(!hidden.identity.matches(&base.identity));
    let state = vault_passphrase_context_status();
    assert_eq!((state.status, state.kind), (VaultNativeStatus::Ok, 2));
}

#[test]
fn hidden_input_failures_are_atomic_and_tokens_are_exact() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(
        submit(begun.context.clone(), &[0xff], &[0xff]),
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        submit(begun.context.clone(), &vec![b'a'; 257], &vec![b'a'; 257]),
        VaultNativeStatus::ResourceLimit
    );
    let raw_exact = vec![b'a'; 256];
    assert_eq!(
        submit(begun.context.clone(), &raw_exact, &raw_exact),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_cancel(begun.context),
        VaultNativeStatus::Ok
    );

    let begun = vault_passphrase_context_begin();
    let over = format!("{}ab", "\u{fdfa}".repeat(31));
    assert_eq!(
        submit(begun.context.clone(), over.as_bytes(), over.as_bytes()),
        VaultNativeStatus::ResourceLimit
    );
    let exact = format!("{}a", "\u{fdfa}".repeat(31));
    assert_eq!(
        submit(begun.context.clone(), exact.as_bytes(), exact.as_bytes()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_cancel(VaultNativeToken { bytes: [7; 32] }),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_passphrase_context_cancel(begun.context.clone()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn hidden_prepare_rejects_a_different_valid_base_record() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let base = snapshot().unwrap();
    let begun = vault_passphrase_context_begin();
    assert_eq!(
        submit(begun.context.clone(), b"hidden", b"hidden"),
        VaultNativeStatus::Ok
    );
    let other = random_payload();
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                other.as_ptr(),
                other.len(),
            )
        },
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(assert_pending_base_selection(&base), base.generation);
    assert_eq!(
        vault_passphrase_context_commit(begun.context.clone()),
        VaultNativeStatus::Pending
    );
    assert_eq!(
        vault_passphrase_context_cancel(begun.context),
        VaultNativeStatus::Ok
    );
}

#[test]
fn hidden_ready_waits_for_every_prepare_claim_to_retire() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let base = snapshot().unwrap();
    assert_ne!(base.generation, 0);
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(
        submit(begun.context.clone(), b"hidden", b"hidden"),
        VaultNativeStatus::Ok
    );
    // Model a second accepted prepare holding its claim outside the lock.
    // This is deterministic state/Arc coverage, not a thread-barrier test.
    let second_prepare_claim = {
        let owner = owner().lock().unwrap();
        Arc::clone(
            owner
                .selection
                .pending_hidden
                .as_ref()
                .unwrap()
                .authorization
                .as_ref()
                .unwrap(),
        )
    };
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(begun.context.clone()),
        VaultNativeStatus::Pending
    );
    assert_eq!(assert_pending_base_selection(&base), base.generation);
    {
        let owner = owner().lock().unwrap();
        let pending = owner.selection.pending_hidden.as_ref().unwrap();
        assert_eq!(*pending.token, begun.context.bytes);
        assert!(pending.staged.is_some());
    }
    drop(second_prepare_claim);
    assert_eq!(
        vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
    let ready = snapshot().unwrap();
    assert_ne!(ready.generation, base.generation);
    assert!(!ready.identity.matches(&base.identity));
    assert_eq!(vault_passphrase_context_status().kind, 2);
    drop(ready);
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
}

#[test]
fn ordinary_hidden_snapshot_must_drain_before_close_or_invalidation() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let base = snapshot().unwrap();
    open_hidden(payload.as_slice(), b"hidden", b"hidden");
    let held_snapshot = snapshot().unwrap();
    assert_ne!(held_snapshot.generation, 0);
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_pending_base_selection(&base);
    assert!(!with_publication_fence(held_snapshot.generation, |_owner, current| current).unwrap());
    assert_eq!(
        vault_passphrase_context_close_commit(close.close.clone()),
        VaultNativeStatus::Pending
    );
    drop(held_snapshot);
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );

    open_hidden(payload.as_slice(), b"hidden", b"hidden");
    let held_snapshot = snapshot().unwrap();
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
    assert_eq!(
        vault_viewing_status(),
        VaultNativeStatus::ViewingUnavailable
    );
    assert!(!with_publication_fence(held_snapshot.generation, |_owner, current| current).unwrap());
    drop(held_snapshot);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
}

#[test]
fn pending_cancel_preserves_base_request_but_global_close_cancels_it() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let pending = vault_passphrase_context_begin();
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    let address = crate::address_api::address_scan_begin();
    assert_eq!(address.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_cancel(pending.context),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_native_cancel_handle(address.lease),
        VaultNativeStatus::Ok
    );

    let pending = vault_passphrase_context_begin();
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    let address = crate::address_api::address_scan_begin();
    assert_eq!(address.status, VaultNativeStatus::Ok);
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(address.lease),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
}

#[test]
fn base_request_may_start_while_opening_but_hidden_commit_keeps_its_token() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let begun = vault_passphrase_context_begin();
    assert_eq!(
        submit(begun.context.clone(), b"hidden", b"hidden"),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    let address = crate::address_api::address_scan_begin();
    assert_eq!(address.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_commit(begun.context.clone()),
        VaultNativeStatus::Pending
    );
    assert_eq!(
        crate::vault_native_cancel_handle(address.lease),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
}

#[test]
fn pending_prepare_claim_must_drain_before_explicit_cancel_or_invalidation_complete() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());

    let begun = vault_passphrase_context_begin();
    assert_eq!(
        submit(begun.context.clone(), b"hidden", b"hidden"),
        VaultNativeStatus::Ok
    );
    let prepare_claim = {
        let owner = owner().lock().unwrap();
        Arc::clone(
            owner
                .selection
                .pending_hidden
                .as_ref()
                .unwrap()
                .authorization
                .as_ref()
                .unwrap(),
        )
    };
    assert_eq!(
        vault_passphrase_context_cancel(begun.context.clone()),
        VaultNativeStatus::Pending
    );
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::ViewingStale
    );
    drop(prepare_claim);
    assert_eq!(
        vault_passphrase_context_cancel(begun.context),
        VaultNativeStatus::Ok
    );

    let closing = vault_passphrase_context_begin();
    assert_eq!(
        submit(closing.context.clone(), b"hidden", b"hidden"),
        VaultNativeStatus::Ok
    );
    let prepare_claim = {
        let owner = owner().lock().unwrap();
        let pending = owner.selection.pending_hidden.as_ref().unwrap();
        Arc::clone(pending.authorization.as_ref().unwrap())
    };
    assert_eq!(
        vault_passphrase_context_cancel(closing.context.clone()),
        VaultNativeStatus::Pending
    );
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_cancel(closing.context),
        VaultNativeStatus::ViewingStale,
        "the close owns this context now and still owes its drain"
    );
    assert_eq!(
        vault_passphrase_context_close_commit(close.close.clone()),
        VaultNativeStatus::Pending
    );
    drop(prepare_claim);
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_passphrase_context_status().kind, 1);

    let invalidated = vault_passphrase_context_begin();
    assert_eq!(
        submit(invalidated.context, b"hidden", b"hidden"),
        VaultNativeStatus::Ok
    );
    let prepare_claim = {
        let owner = owner().lock().unwrap();
        Arc::clone(
            owner
                .selection
                .pending_hidden
                .as_ref()
                .unwrap()
                .authorization
                .as_ref()
                .unwrap(),
        )
    };
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
    drop(prepare_claim);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
}

#[test]
fn close_restores_base_before_claim_drain_and_fences_stale_publication() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let base = snapshot().unwrap();
    let context = open_hidden(payload.as_slice(), b"hidden", b"hidden");
    let hidden = snapshot().unwrap();
    let claim = authorization_claim(hidden.generation).unwrap();
    assert!(claim.passphrase().is_some());
    assert!(claim.matches_identity(&hidden.identity));
    let address = crate::address_api::address_scan_begin();
    assert_eq!(address.status, VaultNativeStatus::Ok);
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(closing.close.bytes, context.bytes);
    assert_eq!(
        crate::vault_native_cancel_handle(address.lease),
        VaultNativeStatus::InvalidHandle
    );
    assert_ne!(assert_pending_base_selection(&base), hidden.generation);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close.clone()),
        VaultNativeStatus::Pending
    );
    assert!(!with_publication_fence(hidden.generation, |_owner, current| current).unwrap());
    drop(claim);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close.clone()),
        VaultNativeStatus::Pending
    );
    drop(hidden);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close.clone()),
        VaultNativeStatus::Ok
    );
    let state = vault_passphrase_context_status();
    assert_eq!((state.status, state.kind), (VaultNativeStatus::Ok, 1));

    let replacement = vault_passphrase_context_begin();
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(
        vault_passphrase_context_cancel(context.clone()),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_passphrase_context_commit(context),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        vault_passphrase_context_cancel(replacement.context),
        VaultNativeStatus::Ok
    );
}

#[test]
fn full_invalidation_waits_for_claim_drain() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    open_hidden(payload.as_slice(), b"hidden", b"hidden");
    let claim = authorization_claim(snapshot().unwrap().generation).unwrap();
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
    assert_eq!(
        vault_viewing_status(),
        VaultNativeStatus::ViewingUnavailable
    );
    drop(claim);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
}

#[test]
fn settings_work_live_requires_the_exact_live_credential_kind() {
    let _guard = crate::global_c_abi_test_guard();
    let credential = vault_work_begin(private_work::VAULT_WORK_CREDENTIAL);
    let setup = vault_work_begin(private_work::VAULT_WORK_SETUP);
    assert_ne!(credential, 0);
    assert_ne!(setup, 0);
    let owner = healthy_lock().unwrap();
    assert!(wallet_settings_work_live(&owner, credential));
    assert!(
        !wallet_settings_work_live(&owner, setup),
        "a non-credential ticket cannot drive settings or presentation work"
    );
    drop(owner);
    assert_eq!(vault_work_end(credential), crate::VaultNativeStatus::Ok);
    assert_eq!(vault_work_end(setup), crate::VaultNativeStatus::Ok);
}

#[test]
fn native_test_clock_restarts_only_after_work_drains() {
    let _guard = crate::global_c_abi_test_guard();
    let ticket = vault_work_begin(private_work::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    healthy_lock().unwrap().observe_clock(420_000);
    assert_eq!(vault_test_reset_session_state(), VaultNativeStatus::Pending);
    assert!(healthy_lock().unwrap().observe_clock(100) >= 420_000);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_test_reset_session_state(), VaultNativeStatus::Ok);
    let mut viewing = healthy_lock().unwrap();
    assert_eq!(viewing.scans.round.reported_ms(), 0);
    assert_eq!(viewing.observe_clock(100), 100);
}
