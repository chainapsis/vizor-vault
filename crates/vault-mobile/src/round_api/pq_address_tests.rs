//! Viewing-only key-0 address disclosure; no protected record or read grant.

use super::fixture_tests::{InstalledSelection, install_base_selection};
use super::pq_tests::{assert_retired, open_hidden_vault, take};
use super::tests::install_one_time_testnet_selection as install_testnet;
use super::*;
use qrcode::{Color, EcLevel, QrCode};
use serde_json::Value;

fn public_receive_address() -> String {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../fixtures/mobile/pq-public-vault-testnet.json"
    ))
    .unwrap();
    fixture["receiveAddress"].as_str().unwrap().to_owned()
}

fn address() -> Result<Value, VaultNativeStatus> {
    let result = crate::export_api::export_for_test(3);
    if result.status != VaultNativeStatus::Ok {
        assert!(result.response.data.is_null() && result.response.len == 0);
        return Err(result.status);
    }
    Ok(serde_json::from_slice(&take(result.response)).unwrap())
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
fn key_zero_is_shown_repeatedly_without_any_read_grant() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    // Explicitly clear every protected-read grant before both disclosures.
    crate::pq_transparent_api::withdraw_reveal_grant();
    let shown = address().unwrap();
    assert_eq!(shown["ok"], true);
    assert_eq!(shown["kind"], "pqReceiveAddress");
    assert_eq!(shown["network"], "testnet");
    let text = shown["address"].as_str().unwrap();
    assert_eq!(text, public_receive_address());
    let qr = QrCode::with_error_correction_level(text, EcLevel::M).unwrap();
    assert_eq!(shown["frame"]["size"], qr.width());
    let modules: String = qr
        .into_colors()
        .into_iter()
        .map(|color| if color == Color::Dark { '1' } else { '0' })
        .collect();
    assert_eq!(shown["frame"]["modules"], modules);
    crate::pq_transparent_api::withdraw_reveal_grant();
    assert_eq!(address().unwrap(), shown);
    assert_retired();
}

#[test]
fn mainnet_viewing_remains_usable_but_has_no_pq_address() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    assert_eq!(address(), Err(VaultNativeStatus::Unavailable));
    let ordinary = crate::export_api::export_for_test(2);
    assert_eq!(ordinary.status, VaultNativeStatus::Ok);
    assert_eq!(
        serde_json::from_slice::<Value>(&take(ordinary.response)).unwrap()["network"],
        "mainnet"
    );
    assert_retired();
}

#[test]
fn hidden_address_is_distinct_and_closing_restores_the_base_pair() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let base = address().unwrap();
    open_hidden_vault(&selection);
    let hidden = address().unwrap();
    assert_ne!(hidden["address"], base["address"]);
    assert_eq!(address().unwrap(), hidden);
    let close = crate::vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert!(
        address().is_err(),
        "closing cannot fall through to the base"
    );
    assert_eq!(
        crate::vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert_eq!(address().unwrap(), base);
    assert_retired();
}

#[test]
fn lock_revokes_a_prepared_address_and_its_pending_disclosure() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let intent = [0x55; 32];
    // SAFETY: The synthetic intent is stable for this synchronous call.
    let begun = unsafe { crate::vault_custody_export_begin(3, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    let late = crate::vault_custody_export_finish(begun.lease);
    assert_ne!(late.status, VaultNativeStatus::Ok);
    assert!(late.response.data.is_null());
    assert!(address().is_err());
}

#[test]
fn network_cache_keeps_its_own_address_and_mainnet_never_borrows_it() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let testnet = address().unwrap();
    switch(&selection, NetworkId::Mainnet);
    assert_eq!(address(), Err(VaultNativeStatus::Unavailable));
    assert_eq!(
        switch(&selection, NetworkId::Testnet),
        0,
        "cached return needs no protected read"
    );
    assert_eq!(address().unwrap(), testnet);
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
    let intent = [0x56; 32];
    // SAFETY: The bounded synthetic intent is stable for the synchronous begin.
    let begun = unsafe { crate::vault_custody_export_begin(3, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let switch = crate::viewing_api::wallet_selection::begin_switch().unwrap();
    assert!(
        address().is_err(),
        "the switch fence revokes the source immediately"
    );
    let late = crate::vault_custody_export_finish(begun.lease);
    assert_ne!(late.status, VaultNativeStatus::Ok);
    assert!(late.response.data.is_null());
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
        assert_eq!(address().unwrap(), original);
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
