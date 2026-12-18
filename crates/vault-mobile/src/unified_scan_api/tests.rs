use super::*;
use crate::viewing_api::address_flow;
use vault_core::address_check::MAX_SCANNED_ADDRESS_BYTES;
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

/// Adopts through the product entry, then leaves only the bare session.
fn adopt_address(neutral: VaultNativeToken, address: &[u8]) -> VaultNativeLeaseResult {
    let ticket = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(ticket, 0);
    // SAFETY: The borrowed address remains readable throughout adoption.
    let status = unsafe {
        crate::vault_unified_scan_adopt_address(neutral, ticket, address.as_ptr(), address.len())
    };
    let lease = address_flow::detach_for_test();
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(lease.is_some(), status == VaultNativeStatus::Ok);
    lease.map_or_else(
        || VaultNativeLeaseResult::failure(status),
        VaultNativeLeaseResult::success,
    )
}

#[test]
fn prepared_quantum_safe_receive_qr_requires_the_current_selection() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = install_viewing();
    let identity = viewing_api::snapshot().unwrap().identity;
    let address = identity.prepared_pq_receive_address().unwrap();
    let adopt = |address: &str| {
        let neutral = vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        let adopted = adopt_address(neutral.lease, address.as_bytes());
        assert_eq!(adopted.status, VaultNativeStatus::Ok);
        adopted.lease
    };
    let verify =
        |lease: VaultNativeToken, address: &str| address_api::verify(&lease, address.as_bytes());
    let handle = adopt(address);
    let result = verify(handle.clone(), address);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.verdict, 1);
    assert_eq!(result.receiver_mask, vault_core::address_check::PQ_RECEIVE);
    assert_eq!(result.search_limit, 0);
    assert_eq!(
        crate::vault_native_cancel_handle(handle),
        VaultNativeStatus::Ok
    );

    // A valid same-network QR of a different identity retains its old verdict.
    let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
        b"synthetic hidden".to_vec(),
    ))
    .unwrap();
    let other = vault_api::selected_material(payload.as_slice())
        .unwrap()
        .into_process_viewing_identity_with_passphrase(&passphrase)
        .unwrap();
    let foreign = other.prepared_pq_receive_address().unwrap();
    let handle = adopt(foreign);
    let result = verify(handle.clone(), foreign);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(
        result.verdict,
        vault_core::address_check::AddressVerdict::Unsupported as u32
    );
    assert_eq!(result.unsupported_mask, vault_core::address_check::OTHER);
    assert_eq!(
        crate::vault_native_cancel_handle(handle),
        VaultNativeStatus::Ok
    );

    // Only the exact prepared bytes are ours: a changed form of the same
    // address is refused before it can reach a verdict.
    let altered = [
        address.to_ascii_uppercase(),
        format!("{address} "),
        format!(" {address}"),
        format!("zcash:{address}"),
        address[..address.len() - 1].to_owned(),
        format!(
            "{}{}",
            &address[..address.len() - 1],
            if address.ends_with('q') { 'p' } else { 'q' }
        ),
    ];
    for candidate in &altered {
        let neutral = vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        let adopted = adopt_address(neutral.lease.clone(), candidate.as_bytes());
        assert_ne!(adopted.status, VaultNativeStatus::Ok, "{candidate:?}");
        let _ = crate::vault_native_cancel_handle(neutral.lease);
    }

    let stale = adopt(address);
    viewing_api::owner().lock().unwrap().generation += 1;
    assert_eq!(
        verify(stale, address).status,
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn neutral_address_transfer_is_fresh_exact_and_keeps_invalid_input_scanning() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let neutral = vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    assert_ne!(neutral.lease.bytes, [0; HANDLE_BYTES]);
    assert_eq!(
        crate::address_api::address_scan_begin().status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        crate::vault_custody_round_scan_begin().status,
        VaultNativeStatus::Pending
    );

    let uri = format!("zcash:{}", own_address());
    let rejected = adopt_address(neutral.lease.clone(), uri.as_bytes());
    assert_eq!(rejected.status, VaultNativeStatus::InvalidInput);
    let over_limit = vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1];
    let rejected = adopt_address(neutral.lease.clone(), &over_limit);
    assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::Ok
    );

    let neutral = vault_unified_scan_begin();
    let address = own_address();
    let adopted = adopt_address(neutral.lease.clone(), address.as_bytes());
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_ne!(adopted.lease.bytes, [0; HANDLE_BYTES]);
    assert_ne!(adopted.lease.bytes, neutral.lease.bytes);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::InvalidHandle
    );
    let verified = address_api::verify(&adopted.lease, address.as_bytes());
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
    let adopted = adopt_address(neutral.lease.clone(), address.as_bytes());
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

    let result = adopt_address(expired.lease, address.as_bytes());
    assert_eq!(result.status, VaultNativeStatus::InvalidHandle);
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));

    let stale = vault_unified_scan_begin();
    viewing_api::owner().lock().unwrap().generation += 1;
    let result = adopt_address(stale.lease, address.as_bytes());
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
