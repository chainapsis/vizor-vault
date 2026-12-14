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
