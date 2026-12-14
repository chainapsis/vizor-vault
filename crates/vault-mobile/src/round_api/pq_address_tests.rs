//! Viewing-only key-0 address disclosure; no protected record or read grant.

use super::fixture_tests::{InstalledSelection, install_base_selection, public_bip39_vault};
use super::pq_tests::{HIDDEN, assert_retired, open_hidden_vault, take};
use super::tests::install_one_time_testnet_selection as install_testnet;
use super::*;
use crate::viewing_api::wallet_selection::reopen_attempts_on_this_thread;
use qrcode::{Color, EcLevel, QrCode};
use serde_json::Value;
use vault_store::native_vault::seed_derivations_on_this_thread;
use vault_store::passphrase::NativePassphrase;

fn public_receive_address() -> String {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../fixtures/mobile/pq-public-vault-testnet.json"
    ))
    .unwrap();
    fixture["receiveAddress"].as_str().unwrap().to_owned()
}

fn expected_address(network: NetworkId, hidden: bool) -> Zeroizing<String> {
    // Derive from the public vector independently of the installed owner.
    let material = public_bip39_vault(network);
    let passphrase = hidden
        .then(|| NativePassphrase::from_utf8(Zeroizing::new(HIDDEN.as_bytes().to_vec())).unwrap());
    let raw = match passphrase.as_ref() {
        Some(value) => material.process_viewing_identity_with_passphrase(value),
        None => material.process_viewing_identity(),
    }
    .unwrap();
    Zeroizing::new(
        material
            .pq_receive_address(passphrase.as_ref(), &raw)
            .unwrap(),
    )
}

fn begin(intent: &[u8]) -> VaultNativeLeaseResult {
    // SAFETY: The borrowed intent remains readable and unchanged throughout this call.
    unsafe { crate::vault_custody_export_begin(3, intent.as_ptr(), intent.len()) }
}

fn finish(lease: VaultNativeToken) -> Result<Value, VaultNativeStatus> {
    let result = crate::vault_custody_export_finish(lease);
    if result.status != VaultNativeStatus::Ok {
        assert!(result.response.data.is_null() && result.response.len == 0);
        return Err(result.status);
    }
    assert!(!result.response.data.is_null() && result.response.len != 0);
    let bytes = Zeroizing::new(take(result.response));
    Ok(serde_json::from_slice(&bytes).unwrap())
}

fn address() -> Result<Value, VaultNativeStatus> {
    let begun = begin(&[3; 32]);
    if begun.status != VaultNativeStatus::Ok {
        assert!(begun.lease.bytes.iter().all(|byte| *byte == 0));
        return Err(begun.status);
    }
    assert!(begun.lease.bytes.iter().any(|byte| *byte != 0));
    let shown = finish(begun.lease.clone())?;
    assert_eq!(
        finish(begun.lease).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    Ok(shown)
}

fn activity() -> (usize, usize) {
    (
        reopen_attempts_on_this_thread(),
        seed_derivations_on_this_thread(),
    )
}

fn repeated_address(network: NetworkId, hidden: bool) -> Value {
    let expected = expected_address(network, hidden);
    assert_eq!(crate::selected_network(), network);
    let before = activity();
    crate::pq_transparent_api::withdraw_reveal_grant();
    let shown = address().unwrap();
    crate::pq_transparent_api::withdraw_reveal_grant();
    assert!(address().unwrap() == shown);
    assert_eq!(activity(), before);

    let label = match network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    };
    assert!(shown["ok"] == true && shown["kind"] == "pqReceiveAddress");
    assert!(shown["network"] == label);
    let text = shown["address"].as_str().unwrap();
    assert!(text == expected.as_str());
    if network == NetworkId::Testnet && !hidden {
        assert!(text == public_receive_address());
    }
    let qr = QrCode::with_error_correction_level(text, EcLevel::M).unwrap();
    assert!(shown["frame"]["size"] == qr.width());
    let modules: String = qr
        .into_colors()
        .into_iter()
        .map(|color| if color == Color::Dark { '1' } else { '0' })
        .collect();
    assert!(shown["frame"]["modules"] == modules);
    shown
}

fn switch(selection: &InstalledSelection, target: NetworkId) -> u32 {
    let begun = crate::viewing_api::network::begin_with_verified_fixture(target as u32, &[1; 32]);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    if begun.requires_read == 1 {
        // SAFETY: The public fixture record is stable for this synchronous call.
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(
                    begun.token.clone(),
                    selection.payload.as_ptr(),
                    selection.payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        crate::vault_network_switch_commit(begun.token),
        VaultNativeStatus::Ok
    );
    begun.requires_read
}

#[test]
fn direct_export_requires_viewing_and_an_exact_one_use_lease() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(address().err(), Some(VaultNativeStatus::ViewingUnavailable));
    let _selection = install_base_selection();
    for invalid in [&[0; 32][..], &[1; 31], &[1; 33]] {
        let refused = begin(invalid);
        assert_eq!(refused.status, VaultNativeStatus::InvalidInput);
        assert!(refused.lease.bytes.iter().all(|byte| *byte == 0));
    }
    let old = begin(&[1; 32]);
    assert_eq!(old.status, VaultNativeStatus::Ok);
    assert_eq!(address().err(), Some(VaultNativeStatus::Pending));
    assert_eq!(
        crate::vault_custody_export_cancel(old.lease.clone()),
        VaultNativeStatus::Ok
    );
    let current = begin(&[2; 32]);
    assert_eq!(current.status, VaultNativeStatus::Ok);
    assert_eq!(
        finish(old.lease).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert!(finish(current.lease).unwrap() == address().unwrap());
    assert_retired();
}

#[test]
fn mainnet_ordinary_receive_remains_available_alongside_key_zero() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let pq = address().unwrap();
    let ordinary = crate::export_api::export_for_test(2);
    assert_eq!(ordinary.status, VaultNativeStatus::Ok);
    let shown: Value = serde_json::from_slice(&take(ordinary.response)).unwrap();
    assert!(shown["network"] == "mainnet" && shown["kind"] == "receiveAddress");
    assert!(shown["address"] != pq["address"]);
    assert_retired();
}

#[test]
fn both_networks_reveal_key_zero_without_reopening_and_restore_base_on_close() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = match network {
            NetworkId::Mainnet => install_base_selection(),
            NetworkId::Testnet => install_testnet(),
        };
        crate::viewing_api::wallet_selection::select_public_wallet_for_test();
        let base = repeated_address(network, false);
        open_hidden_vault(&selection);
        let owner = Arc::downgrade(&crate::viewing_api::snapshot().unwrap().identity);
        let hidden = repeated_address(network, true);
        assert!(hidden["address"] != base["address"]);
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(address().err(), Some(VaultNativeStatus::Pending));
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert_eq!(owner.strong_count(), 0);
        let before = activity();
        assert!(address().unwrap() == base);
        assert_eq!(activity(), before);
        assert_retired();
    }
}

#[test]
fn lock_revokes_a_prepared_address_and_its_pending_disclosure() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let old = Arc::downgrade(&crate::viewing_api::snapshot().unwrap().identity);
    let begun = begin(&[0x55; 32]);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_eq!(old.strong_count(), 0);
    assert_eq!(
        finish(begun.lease).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert!(address().is_err());
}

#[test]
fn network_cache_restores_each_original_owner_without_a_fresh_read() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let main_owner = Arc::downgrade(&crate::viewing_api::snapshot().unwrap().identity);
    let mainnet = address().unwrap();
    assert_eq!(switch(&selection, NetworkId::Testnet), 1);
    let test_owner = Arc::downgrade(&crate::viewing_api::snapshot().unwrap().identity);
    let testnet = address().unwrap();
    assert!(mainnet["network"] == "mainnet" && testnet["network"] == "testnet");
    assert!(mainnet["address"] != testnet["address"]);
    let before = activity();
    for (target, owner, shown) in [
        (NetworkId::Mainnet, &main_owner, mainnet),
        (NetworkId::Testnet, &test_owner, testnet),
    ] {
        let generation = crate::viewing_api::snapshot().unwrap().generation;
        assert_eq!(switch(&selection, target), 0);
        assert_eq!(crate::selected_network(), target);
        let selected = crate::viewing_api::snapshot().unwrap();
        assert_ne!(selected.generation, generation);
        assert!(owner.ptr_eq(&Arc::downgrade(&selected.identity)));
        assert!(address().unwrap() == shown);
    }
    assert_eq!(activity(), before);
    assert_retired();
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_eq!(main_owner.strong_count(), 0);
    assert_eq!(test_owner.strong_count(), 0);
}

#[test]
fn same_address_in_a_new_generation_cannot_satisfy_an_old_lease() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let original = address().unwrap();
    let old = Arc::downgrade(&crate::viewing_api::snapshot().unwrap().identity);
    let begun = begin(&[0x57; 32]);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let replacement = crate::vault_viewing_install_begin();
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    // SAFETY: The test owns the immutable record for this synchronous call.
    let prepared = unsafe {
        crate::vault_custody_viewing_install_prepare(
            replacement.install.clone(),
            selection.payload.as_ptr(),
            selection.payload.len(),
        )
    };
    assert_eq!(prepared, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_viewing_install_commit(replacement.install),
        VaultNativeStatus::Ok
    );
    let current = crate::viewing_api::snapshot().unwrap();
    assert_ne!(current.generation, selection.generation);
    assert!(!old.ptr_eq(&Arc::downgrade(&current.identity)));
    assert_eq!(
        finish(begun.lease).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(old.strong_count(), 0);
    assert!(address().unwrap() == original);
    assert_retired();
}

#[test]
fn cancelled_wallet_switch_drops_the_old_pair_and_refuses_its_late_export() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let snapshot = crate::viewing_api::snapshot().unwrap();
    assert!(snapshot.identity.prepared_pq_receive_address().is_some());
    let old = Arc::downgrade(&snapshot.identity);
    drop(snapshot);
    let begun = begin(&[0x56; 32]);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let switch = crate::viewing_api::wallet_selection::begin_switch().unwrap();
    assert!(
        address().is_err(),
        "the switch fence revokes the source immediately"
    );
    assert_eq!(
        finish(begun.lease).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(
        crate::viewing_api::wallet_selection::cancel_switch(&switch),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        old.strong_count(),
        0,
        "the address drops with every retained identity owner"
    );
    assert!(
        address().is_err(),
        "cancel cannot restore the retired selection"
    );
}

#[test]
fn cancelled_or_failed_install_never_replaces_the_live_prepared_pair() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let original = address().unwrap();
    for valid in [false, true] {
        let begun = crate::vault_viewing_install_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert!(
            address().is_err(),
            "pending viewing data cannot be disclosed"
        );
        let mut payload = selection.payload.to_vec();
        if !valid {
            payload[0] ^= 1;
        }
        // SAFETY: This owned fixture record is readable and stable for the call.
        let status = unsafe {
            crate::vault_custody_viewing_install_prepare(
                begun.install.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        };
        assert_eq!(status == VaultNativeStatus::Ok, valid);
        payload.fill(0);
        assert_eq!(
            crate::vault_viewing_install_cancel(begun.install.clone()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_viewing_install_commit(begun.install),
            VaultNativeStatus::ViewingStale
        );
        assert!(address().unwrap() == original);
    }
    assert_retired();
}

#[test]
fn terminal_fault_revokes_and_drops_both_prepared_address_owners() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let base = {
        let snapshot = crate::viewing_api::snapshot().unwrap();
        assert!(snapshot.identity.prepared_pq_receive_address().is_some());
        Arc::downgrade(&snapshot.identity)
    };
    open_hidden_vault(&selection);
    let hidden = {
        let snapshot = crate::viewing_api::snapshot().unwrap();
        assert!(snapshot.identity.prepared_pq_receive_address().is_some());
        Arc::downgrade(&snapshot.identity)
    };
    crate::vault_api::poison_with_draft_for_test();
    assert!(
        address().is_err(),
        "a fault cannot publish a cached address"
    );
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Internal
    );
    assert_eq!(base.strong_count(), 0);
    assert_eq!(hidden.strong_count(), 0);
    assert!(
        address().is_err(),
        "destructive retirement never recovers the cache"
    );
}
