use super::*;
use vault_store::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};

fn install_viewing() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();

    let payload = draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap();
    crate::install_viewing_for_test(payload.as_slice());
    payload
}

fn own_address() -> String {
    crate::public_orchard_address(
        selected_network(),
        &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap()
}

#[test]
fn neutral_address_transfer_is_fresh_exact_and_keeps_invalid_input_scanning() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let neutral = vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    assert_ne!(neutral.lease.bytes, [0; HANDLE_BYTES]);
    assert_eq!(
        crate::vault_address_scan_begin().status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        crate::vault_custody_round_scan_begin().status,
        VaultNativeStatus::Pending
    );

    let uri = format!("zcash:{}", own_address());
    // SAFETY: The owned string remains readable for this call.
    let rejected =
        unsafe { vault_unified_scan_adopt_address(neutral.lease.clone(), uri.as_ptr(), uri.len()) };
    assert_eq!(rejected.status, VaultNativeStatus::InvalidInput);
    let over_limit = vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1];
    // SAFETY: The test-owned bytes remain readable for this call.
    let rejected = unsafe {
        vault_unified_scan_adopt_address(
            neutral.lease.clone(),
            over_limit.as_ptr(),
            over_limit.len(),
        )
    };
    assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::Ok
    );

    let neutral = vault_unified_scan_begin();
    let address = own_address();
    // SAFETY: The owned string remains readable for this call.
    let adopted = unsafe {
        vault_unified_scan_adopt_address(neutral.lease.clone(), address.as_ptr(), address.len())
    };
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_ne!(adopted.lease.bytes, [0; HANDLE_BYTES]);
    assert_ne!(adopted.lease.bytes, neutral.lease.bytes);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::InvalidHandle
    );
    // SAFETY: The owned string remains readable for this call.
    let verified = unsafe {
        crate::vault_custody_verify_address(adopted.lease.clone(), address.as_ptr(), address.len())
    };
    assert_eq!(verified.status, VaultNativeStatus::Ok);
    assert_eq!(verified.verdict, 1);
    assert_eq!(
        crate::vault_native_cancel_handle(adopted.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn transfer_preserves_selection_and_retires_cancelled_or_stale_neutral() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let neutral = vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    let captured = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::UnifiedScan(value) = &owner.state else {
            panic!("neutral owner must be active")
        };
        Arc::clone(&value.selection.identity)
    };
    let address = own_address();
    // SAFETY: The owned string remains readable for this call.
    let adopted = unsafe {
        vault_unified_scan_adopt_address(neutral.lease.clone(), address.as_ptr(), address.len())
    };
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_ne!(neutral.lease.bytes, adopted.lease.bytes);
    let viewing = viewing_api::owner().lock().unwrap();
    let selected = viewing_api::selected_identity(&viewing).unwrap();
    assert!(Arc::ptr_eq(&selected, &captured));
    drop(viewing);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::InvalidHandle
    );

    assert!(Arc::ptr_eq(&selected, &captured));

    assert_eq!(
        crate::vault_native_cancel_handle(adopted.lease),
        VaultNativeStatus::Ok
    );

    let expired = vault_unified_scan_begin();
    assert_eq!(
        crate::vault_native_cancel_handle(expired.lease.clone()),
        VaultNativeStatus::Ok
    );

    // SAFETY: The owned string remains readable for this call.
    let result =
        unsafe { vault_unified_scan_adopt_address(expired.lease, address.as_ptr(), address.len()) };
    assert_eq!(result.status, VaultNativeStatus::InvalidHandle);
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));

    let stale = vault_unified_scan_begin();
    viewing_api::owner().lock().unwrap().generation += 1;
    // SAFETY: The owned string remains readable for this call.
    let result =
        unsafe { vault_unified_scan_adopt_address(stale.lease, address.as_ptr(), address.len()) };
    assert_eq!(result.status, VaultNativeStatus::ViewingStale);
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let replacement = vault_unified_scan_begin();
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(replacement.lease),
        VaultNativeStatus::Ok
    );
}
