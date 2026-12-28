use super::*;
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

fn payload(network: NetworkId) -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0; WORD_COUNT]);
    words[23] = 102;
    VaultDraft::restore_for_network(words.as_slice(), network)
        .unwrap()
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap()
}

fn bind(generation: &[u8; 32]) {
    // SAFETY: The test array remains readable for the exact call.
    assert_eq!(
        unsafe { vault_network_bind_current(generation.as_ptr(), generation.len()) },
        VaultNativeStatus::Ok
    );
}

fn install_mainnet() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let bytes = payload(NetworkId::Mainnet);
    bind(&[1; 32]);
    crate::install_viewing_for_test(bytes.as_slice());
    bytes
}

fn begin(target: NetworkId, generation: &[u8; 32]) -> VaultNetworkSwitchResult {
    begin_with_verified_fixture(target as u32, generation)
}

fn prepare(token: VaultNativeToken, payload: &[u8]) -> VaultNativeStatus {
    // SAFETY: The owned public fixture remains readable for the call.
    unsafe { vault_network_switch_prepare(token, payload.as_ptr(), payload.len()) }
}

#[test]
fn network_empty_wallet_cannot_activate_or_prewarm_testnet() {
    let _guard = crate::global_c_abi_test_guard();
    let before = vault_network_state();
    assert_eq!(
        begin(NetworkId::Testnet, &[1; 32]).status,
        VaultNativeStatus::ViewingUnavailable
    );
    assert_eq!(vault_network_state().network, before.network);
    assert_eq!(vault_network_state().epoch, before.epoch);
}

#[test]
fn network_target_is_unpublished_until_protected_prepare_and_commit() {
    let _guard = crate::global_c_abi_test_guard();
    let _mainnet = install_mainnet();
    let old = snapshot().unwrap();
    let begin = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(begin.status, VaultNativeStatus::Ok);
    assert_eq!(begin.requires_read, 1);
    assert_eq!(
        vault_network_switch_commit(begin.token.clone()),
        VaultNativeStatus::Pending
    );
    assert_eq!(vault_network_state().network, 1);
    assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
    let testnet = payload(NetworkId::Mainnet);
    assert_eq!(
        prepare(begin.token.clone(), testnet.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, 1);
    assert_eq!(
        vault_network_switch_commit(begin.token),
        VaultNativeStatus::Ok
    );
    let selected = snapshot().unwrap();
    assert_eq!(
        selected
            .identity
            .signing_account()
            .account_context()
            .network(),
        NetworkId::Testnet
    );
    assert_ne!(selected.generation, old.generation);
}

#[test]
fn testnet_staging_preserves_the_authorization_start_with_and_without_cache() {
    let _guard = crate::global_c_abi_test_guard();
    let mainnet = install_mainnet();
    let stage = |age| {
        let opened_at = Instant::now() - age;
        let result = begin_with_verified_fixture_at(NetworkId::Testnet as u32, &[1; 32], opened_at);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        let owner = healthy_lock().unwrap();
        assert_eq!(
            owner.flows.network.pending.as_ref().unwrap().opened_at,
            opened_at
        );
        result
    };
    let fresh = stage(crate::SESSION_TIMEOUT / 2);
    assert_eq!(fresh.requires_read, 1);
    assert_eq!(
        prepare(fresh.token.clone(), mainnet.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(fresh.token),
        VaultNativeStatus::Ok
    );
    let back = begin(NetworkId::Mainnet, &[1; 32]);
    assert_eq!(back.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_network_switch_commit(back.token),
        VaultNativeStatus::Ok
    );
    let cached = stage(crate::SESSION_TIMEOUT / 2);
    assert_eq!(cached.requires_read, 0);
    assert_eq!(
        vault_network_switch_cancel(cached.token),
        VaultNativeStatus::Ok
    );
    let expired = begin_with_verified_fixture_at(
        NetworkId::Testnet as u32,
        &[1; 32],
        Instant::now() - crate::SESSION_TIMEOUT,
    );
    assert_eq!(expired.status, VaultNativeStatus::InvalidLease);
    assert!(healthy_lock().unwrap().flows.network.pending.is_none());
    assert_eq!(selected_network(), NetworkId::Mainnet);
}

#[test]
fn network_return_uses_the_same_wallet_cache_without_another_read() {
    let _guard = crate::global_c_abi_test_guard();
    let _mainnet = install_mainnet();
    let original = snapshot().unwrap();
    let testnet = payload(NetworkId::Mainnet);
    let first = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(
        prepare(first.token.clone(), testnet.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(first.token),
        VaultNativeStatus::Ok
    );
    let back = begin(NetworkId::Mainnet, &[1; 32]);
    assert_eq!(back.status, VaultNativeStatus::Ok);
    assert_eq!(back.requires_read, 0);
    assert_eq!(
        vault_network_switch_commit(back.token),
        VaultNativeStatus::Ok
    );
    assert!(Arc::ptr_eq(
        &snapshot().unwrap().identity,
        &original.identity
    ));
    let cached = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(cached.requires_read, 0);
    assert_eq!(
        vault_network_switch_cancel(cached.token),
        VaultNativeStatus::Ok
    );
    let replaced = begin(NetworkId::Testnet, &[3; 32]);
    assert_eq!(replaced.status, VaultNativeStatus::BindingMismatch);
}

#[test]
fn network_cancel_after_target_prepare_preserves_original_selection_and_epoch() {
    let _guard = crate::global_c_abi_test_guard();
    let _mainnet = install_mainnet();
    let original = snapshot().unwrap();
    let epoch = vault_network_state().epoch;
    let target = begin(NetworkId::Testnet, &[1; 32]);
    let bytes = payload(NetworkId::Mainnet);
    assert_eq!(
        prepare(target.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_cancel(target.token.clone()),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, 1);
    assert_eq!(vault_network_state().epoch, epoch);
    let restored = snapshot().unwrap();
    assert_eq!(restored.generation, original.generation);
    assert!(Arc::ptr_eq(&restored.identity, &original.identity));
    assert_eq!(
        vault_network_switch_commit(target.token),
        VaultNativeStatus::InvalidLease
    );
}

#[test]
fn network_target_failure_never_invalidates_the_selected_context() {
    let _guard = crate::global_c_abi_test_guard();
    let mainnet = install_mainnet();
    let mut corrupt = Zeroizing::new(*mainnet);
    corrupt[48] ^= 1;
    let original = snapshot().unwrap();
    let epoch = vault_network_state().epoch;
    let target = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(
        prepare(target.token.clone(), corrupt.as_slice()),
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_network_switch_cancel(target.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().epoch, epoch);
    assert!(Arc::ptr_eq(
        &snapshot().unwrap().identity,
        &original.identity
    ));
}

#[test]
fn pending_network_binding_rejects_a_replaced_wallet_session() {
    let _guard = crate::global_c_abi_test_guard();
    let _mainnet = install_mainnet();
    let target = begin(NetworkId::Testnet, &[1; 32]);
    {
        let mut owner = owner().lock().unwrap();
        owner.selection.wallet_epoch += 1;
    }
    let owner = healthy_lock().unwrap();
    assert_eq!(
        check_pending(&owner, &target.token).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert!(!permits_selected_binding(&owner, &target.token));
    drop(owner);
    assert_eq!(
        vault_network_switch_cancel(target.token),
        VaultNativeStatus::Ok
    );
}

#[test]
fn expired_cleanup_cannot_cancel_a_successor_switch() {
    let _guard = crate::global_c_abi_test_guard();
    let _mainnet = install_mainnet();
    let old = begin(NetworkId::Testnet, &[1; 32]);
    owner()
        .lock()
        .unwrap()
        .flows
        .network
        .pending
        .as_mut()
        .unwrap()
        .opened_at = Instant::now() - crate::SESSION_TIMEOUT;
    let next = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(next.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_network_switch_cancel(old.token),
        VaultNativeStatus::Ok
    );
    assert!(check_pending(&healthy_lock().unwrap(), &next.token).is_ok());
    assert_eq!(
        vault_network_switch_cancel(next.token),
        VaultNativeStatus::Ok
    );
}

#[test]
fn network_expired_staging_does_not_change_the_prior_context() {
    let _guard = crate::global_c_abi_test_guard();
    let _mainnet = install_mainnet();
    let epoch = vault_network_state().epoch;
    let target = begin(NetworkId::Testnet, &[1; 32]);
    owner()
        .lock()
        .unwrap()
        .flows
        .network
        .pending
        .as_mut()
        .unwrap()
        .opened_at = Instant::now() - crate::SESSION_TIMEOUT;
    assert_eq!(
        vault_network_switch_commit(target.token.clone()),
        VaultNativeStatus::InvalidLease
    );
    assert_eq!(
        vault_network_switch_cancel(target.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().epoch, epoch);
    assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
    assert!(owner().lock().unwrap().flows.network.pending.is_none());
    let fresh = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(fresh.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_network_switch_cancel(fresh.token),
        VaultNativeStatus::Ok
    );
}

fn open_hidden(bytes: &[u8]) {
    let hidden = vault_passphrase_context_begin();
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let phrase = b"public test passphrase";
    assert_eq!(
        unsafe {
            vault_passphrase_context_submit(
                hidden.context.clone(),
                phrase.as_ptr(),
                phrase.len(),
                phrase.as_ptr(),
                phrase.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                hidden.context.clone(),
                bytes.as_ptr(),
                bytes.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(hidden.context),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_passphrase_context_status().kind, 2);
}

fn close_hidden() {
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_passphrase_context_status().kind, 1);
}

#[test]
fn hidden_vault_and_network_switch_never_overlap() {
    let _guard = crate::global_c_abi_test_guard();
    let bytes = install_mainnet();
    let base = snapshot().unwrap().identity;
    open_hidden(bytes.as_slice());
    let before = vault_network_state();
    let generation = [1; 32];
    assert_eq!(
        unsafe { vault_network_authorization_begin(generation.as_ptr(), generation.len()) }.status,
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(
        begin(NetworkId::Testnet, &generation).status,
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(vault_network_state().network, before.network);
    assert_eq!(vault_network_state().epoch, before.epoch);
    assert_eq!(vault_passphrase_context_status().kind, 2);
    close_hidden();

    let pending = begin(NetworkId::Testnet, &generation);
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_begin().status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        prepare(pending.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(pending.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(selected_network(), NetworkId::Testnet);

    open_hidden(bytes.as_slice());
    assert_eq!(
        begin(NetworkId::Mainnet, &generation).status,
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(selected_network(), NetworkId::Testnet);
    close_hidden();
    let back = begin(NetworkId::Mainnet, &generation);
    assert_eq!(back.requires_read, 0);
    assert_eq!(
        vault_network_switch_commit(back.token),
        VaultNativeStatus::Ok
    );
    assert!(Arc::ptr_eq(&snapshot().unwrap().identity, &base));
}

#[test]
fn hidden_open_derives_only_the_current_network() {
    let _guard = crate::global_c_abi_test_guard();
    let bytes = install_mainnet();
    let target = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(
        prepare(target.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(target.token),
        VaultNativeStatus::Ok
    );
    let back = begin(NetworkId::Mainnet, &[1; 32]);
    assert_eq!(back.requires_read, 0);
    assert_eq!(
        vault_network_switch_commit(back.token),
        VaultNativeStatus::Ok
    );
    assert!(
        owner()
            .lock()
            .unwrap()
            .flows
            .network
            .caches
            .iter()
            .all(Option::is_some)
    );

    let before = vizor_vault_store::native_vault::seed_derivations_on_this_thread();
    open_hidden(bytes.as_slice());
    // Custody record verification, the base binding check and the hidden
    // identity, all for the selected network only.
    assert_eq!(
        vizor_vault_store::native_vault::seed_derivations_on_this_thread() - before,
        3
    );
    let network = owner()
        .lock()
        .unwrap()
        .selection
        .active_hidden
        .as_ref()
        .unwrap()
        .identity
        .signing_account()
        .account_context()
        .network();
    assert_eq!(network, NetworkId::Mainnet);
    close_hidden();
}

#[test]
fn switch_prepare_and_commit_refuse_an_injected_hidden_vault() {
    let _guard = crate::global_c_abi_test_guard();
    let bytes = install_mainnet();
    let epoch = vault_network_state().epoch;
    let inject = || {
        let mut owner = owner().lock().unwrap();
        let identity = Arc::clone(owner.selection.base_ready.as_ref().unwrap());
        let passphrase = NativePassphrase::from_utf8(Zeroizing::new(b"x".to_vec())).unwrap();
        owner.selection.active_hidden = Some(ActiveHiddenContext {
            token: Zeroizing::new([7; HANDLE_BYTES]),
            identity,
            authorization: Arc::new(HiddenAuthorization { passphrase }),
            activity: None,
        });
    };
    let staged = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(
        prepare(staged.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    inject();
    assert_eq!(
        vault_network_switch_commit(staged.token.clone()),
        VaultNativeStatus::BindingMismatch
    );
    owner().lock().unwrap().selection.active_hidden = None;
    assert_eq!(
        vault_network_switch_cancel(staged.token),
        VaultNativeStatus::Ok
    );
    let unstaged = begin(NetworkId::Testnet, &[1; 32]);
    inject();
    assert_eq!(
        prepare(unstaged.token.clone(), bytes.as_slice()),
        VaultNativeStatus::BindingMismatch
    );
    owner().lock().unwrap().selection.active_hidden = None;
    assert_eq!(
        vault_network_switch_cancel(unstaged.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, 1);
    assert_eq!(vault_network_state().epoch, epoch);
}

#[test]
fn network_activation_waits_for_the_complete_abi_read_lease() {
    let _guard = crate::global_c_abi_test_guard();
    let bytes = install_mainnet();
    let pending = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    assert_eq!(
        prepare(pending.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    let lease = entry();
    assert_eq!(
        vault_network_switch_commit(pending.token.clone()),
        VaultNativeStatus::Pending
    );
    let (started, ready) = std::sync::mpsc::channel();
    let (done, completed) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        started.send(()).unwrap();
        let result = vault_network_switch_commit(pending.token);
        done.send(result).unwrap();
    });
    ready.recv().unwrap();
    let premature = completed.recv_timeout(Duration::from_millis(20));
    let before = selected_network();
    drop(lease);
    let result = completed.recv_timeout(Duration::from_secs(5));
    worker.join().unwrap();
    assert!(matches!(
        premature,
        Err(std::sync::mpsc::RecvTimeoutError::Timeout)
    ));
    assert_eq!(before, NetworkId::Mainnet);
    assert_eq!(result.unwrap(), VaultNativeStatus::Ok);
    assert_eq!(vault_network_state().network, 2);
}

#[test]
fn confirmed_removal_resets_only_a_drained_empty_wallet_and_next_setup_does_not_prewarm_testnet() {
    let _guard = crate::global_c_abi_test_guard();
    let bytes = install_mainnet();
    let target = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(target.requires_read, 1);
    assert_eq!(
        prepare(target.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(target.token.clone()),
        VaultNativeStatus::Ok
    );
    let epoch = vault_network_state().epoch;
    assert_eq!(vault_network_wallet_removed(), VaultNativeStatus::Pending);
    assert_eq!(vault_network_state().network, 2);
    assert_eq!(vault_network_state().epoch, epoch);
    let cancelled = begin(NetworkId::Mainnet, &[1; 32]);
    assert_eq!(
        vault_network_switch_cancel(cancelled.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, 2);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(
        owner()
            .lock()
            .unwrap()
            .flows
            .network
            .caches
            .iter()
            .all(Option::is_none)
    );
    assert_eq!(vault_network_wallet_removed(), VaultNativeStatus::Ok);
    assert_eq!(vault_network_state().network, 1);
    assert!(vault_network_state().epoch > epoch);
    assert_eq!(
        vault_viewing_status(),
        VaultNativeStatus::ViewingUnavailable
    );
    assert_eq!(
        vault_network_switch_commit(target.token),
        VaultNativeStatus::InvalidLease
    );
    crate::install_viewing_for_test(bytes.as_slice());
    let first = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(first.requires_read, 1);
    assert_eq!(
        prepare(first.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(first.token),
        VaultNativeStatus::Ok
    );
    let back = begin(NetworkId::Mainnet, &[1; 32]);
    assert_eq!(back.requires_read, 0);
    assert_eq!(
        vault_network_switch_commit(back.token),
        VaultNativeStatus::Ok
    );
    let cached = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(cached.requires_read, 0);
    assert_eq!(
        vault_network_switch_cancel(cached.token),
        VaultNativeStatus::Ok
    );
}

#[test]
fn hidden_open_with_both_networks_cached_close_drops_its_only_view() {
    let _guard = crate::global_c_abi_test_guard();
    let bytes = install_mainnet();
    let target = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(
        prepare(target.token.clone(), bytes.as_slice()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_network_switch_commit(target.token),
        VaultNativeStatus::Ok
    );
    let back = begin(NetworkId::Mainnet, &[1; 32]);
    assert_eq!(
        vault_network_switch_commit(back.token),
        VaultNativeStatus::Ok
    );
    let hidden = vault_passphrase_context_begin();
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let passphrase = b"public hidden fixture";
    assert_eq!(
        unsafe {
            vault_passphrase_context_submit(
                hidden.context.clone(),
                passphrase.as_ptr(),
                passphrase.len(),
                passphrase.as_ptr(),
                passphrase.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        unsafe {
            vault_custody_passphrase_context_prepare(
                hidden.context.clone(),
                bytes.as_ptr(),
                bytes.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(hidden.context),
        VaultNativeStatus::Ok
    );
    let (authorization, identity) = {
        let guard = owner().lock().unwrap();
        let hidden = guard.selection.active_hidden.as_ref().unwrap();
        (
            Arc::downgrade(&hidden.authorization),
            Arc::downgrade(&hidden.identity),
        )
    };
    assert_eq!(
        begin(NetworkId::Testnet, &[1; 32]).status,
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(selected_network(), NetworkId::Mainnet);
    assert_eq!(vault_passphrase_context_status().kind, 2);
    let close = vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert!(authorization.upgrade().is_none());
    assert!(identity.upgrade().is_none());
    assert_eq!(vault_passphrase_context_status().kind, 1);
    let target = begin(NetworkId::Testnet, &[1; 32]);
    assert_eq!(target.requires_read, 0);
    assert_eq!(
        vault_network_switch_commit(target.token),
        VaultNativeStatus::Ok
    );
}

#[test]
fn network_bad_targets_and_generation_shapes_never_reserve_a_switch() {
    let _guard = crate::global_c_abi_test_guard();
    for target in [0, 1, 3, u32::MAX] {
        // SAFETY: This empty custody_generation supplies no buffer.
        let result =
            unsafe { vault_network_switch_begin(target, ptr::null(), 0, std::ptr::null(), 0) };
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
        assert_eq!(result.token.bytes, [0; HANDLE_BYTES]);
    }
    // SAFETY: A missing nonempty custody_generation is deliberately rejected.
    assert_eq!(
        unsafe { vault_network_switch_begin(2, ptr::null(), 0, std::ptr::null(), 0) }.status,
        VaultNativeStatus::InvalidInput
    );
    assert!(!mutation_pending(&owner().lock().unwrap()));
}
