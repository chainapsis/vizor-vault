use super::*;
use crate::viewing_api::address_flow;
use crate::viewing_api::unified_flow::{self, TEST_FRONT};
use vizor_vault_store::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};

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
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap()
}

fn neutral_token() -> Option<VaultNativeToken> {
    let owner = OWNER.get()?.lock().ok()?;
    let SessionState::UnifiedScan(current) = &owner.state else {
        return None;
    };
    Some(VaultNativeToken {
        bytes: *current.token,
    })
}

/// Starts a unified flow through the product entry and adopts the address
/// candidate Rust classified. The ticket is ended so the test can start again.
fn adopt_address(address: &str) -> Result<VaultNativeToken, VaultNativeStatus> {
    let ticket = unified_flow::test_begin_unified(Some(address.as_bytes()));
    let status = crate::vault_unified_scan_adopt_address(ticket);
    if status != VaultNativeStatus::Ok {
        unified_flow::test_cancel_and_end(ticket);
        return Err(status);
    }
    let lease = address_flow::detach_for_test().ok_or(VaultNativeStatus::InvalidHandle)?;
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    Ok(lease)
}

#[test]
fn prepared_quantum_safe_receive_qr_requires_the_current_selection() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = install_viewing();
    let identity = viewing_api::snapshot().unwrap().identity;
    let address = identity.prepared_pq_receive_address().unwrap();
    let handle = adopt_address(address).expect("prepared address adopts");
    let result = address_api::verify(&handle, address.as_bytes());
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.verdict, 1);
    assert_eq!(
        result.receiver_mask,
        vizor_vault_core::address_check::PQ_RECEIVE
    );
    assert_eq!(result.search_limit, 0);
    assert_eq!(
        crate::vault_native_cancel_handle(handle),
        VaultNativeStatus::Ok
    );

    // A valid same-network QR of a different identity retains its old verdict.
    let passphrase = vizor_vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
        b"synthetic hidden".to_vec(),
    ))
    .unwrap();
    let other = vault_api::selected_material(payload.as_slice())
        .unwrap()
        .into_process_viewing_identity_with_passphrase(&passphrase)
        .unwrap();
    let foreign = other.prepared_pq_receive_address().unwrap();
    let handle = adopt_address(foreign).expect("foreign address adopts");
    let result = address_api::verify(&handle, foreign.as_bytes());
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(
        result.verdict,
        vizor_vault_core::address_check::AddressVerdict::Unsupported as u32
    );
    assert_eq!(
        result.unsupported_mask,
        vizor_vault_core::address_check::OTHER
    );
    assert_eq!(
        crate::vault_native_cancel_handle(handle),
        VaultNativeStatus::Ok
    );

    // Only the exact prepared bytes are ours: a changed form of the same
    // address never becomes an address candidate.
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
        assert!(
            adopt_address(candidate).is_err(),
            "altered address must not adopt: {candidate:?}"
        );
    }

    let stale = adopt_address(address).expect("fresh address adopts");
    viewing_api::owner().lock().unwrap().selection.generation += 1;
    assert_eq!(
        address_api::verify(&stale, address.as_bytes()).status,
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn neutral_address_transfer_is_fresh_exact_and_keeps_invalid_input_scanning() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let ticket = unified_flow::test_begin_unified(None);
    let neutral = neutral_token().expect("neutral owner must be active");
    assert_ne!(neutral.bytes, [0; HANDLE_BYTES]);
    assert_eq!(
        crate::address_api::address_scan_begin().status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        crate::vault_custody_round_scan_begin().status,
        VaultNativeStatus::Pending
    );

    let uri = format!("zcash:{}", own_address());
    // SAFETY: The owned string remains readable for this call.
    let ignored = unsafe { crate::vault_flow_fragment(ticket, uri.as_ptr(), uri.len()) };
    assert_eq!(ignored.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_unified_flow_snapshot(ticket).phase,
        viewing_api::unified_flow::UNIFIED_PHASE_SCANNING
    );
    assert_eq!(
        neutral_token().map(|token| token.bytes),
        Some(neutral.bytes)
    );

    let address = own_address();
    // The same neutral scan still accepts an address after ignored input.
    // SAFETY: The owned address remains readable for this call.
    let accepted = unsafe { crate::vault_flow_fragment(ticket, address.as_ptr(), address.len()) };
    assert_eq!(
        accepted.effects & crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE,
        crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE
    );
    let closed = crate::vault_lifecycle_event(
        viewing_api::unified_flow::LIFECYCLE_UNIFIED_CAMERA_CLOSED,
        2,
        TEST_FRONT,
        ticket,
    );
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    let adopted = crate::vault_unified_scan_adopt_address(ticket);
    assert_eq!(adopted, VaultNativeStatus::Ok);
    let handle = address_flow::detach_for_test().expect("address handle");
    assert_ne!(handle.bytes, neutral.bytes);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral),
        VaultNativeStatus::InvalidHandle
    );
    let verified = address_api::verify(&handle, address.as_bytes());
    assert_eq!(verified.status, VaultNativeStatus::Ok);
    assert_eq!(verified.verdict, 1);
    assert_eq!(
        crate::vault_native_cancel_handle(handle),
        VaultNativeStatus::Ok
    );
}

#[test]
fn transfer_preserves_selection_and_retires_cancelled_or_stale_neutral() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let ticket = unified_flow::test_begin_unified(None);
    let captured = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::UnifiedScan(value) = &owner.state else {
            panic!("neutral owner must be active")
        };
        Arc::clone(&value.selection.identity)
    };
    let neutral = neutral_token().expect("neutral owner must be active");
    let address = own_address();
    // SAFETY: The owned address remains readable for this call.
    let scanned = unsafe { crate::vault_flow_fragment(ticket, address.as_ptr(), address.len()) };
    assert_eq!(
        scanned.effects & crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE,
        crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE
    );
    let closed = crate::vault_lifecycle_event(
        viewing_api::unified_flow::LIFECYCLE_UNIFIED_CAMERA_CLOSED,
        2,
        TEST_FRONT,
        ticket,
    );
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    let adopted = crate::vault_unified_scan_adopt_address(ticket);
    assert_eq!(adopted, VaultNativeStatus::Ok);
    let adopted_lease = address_flow::detach_for_test().expect("address handle");
    assert_ne!(neutral.bytes, adopted_lease.bytes);
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let selected = viewing_api::selected_identity(&viewing).unwrap();
        assert!(Arc::ptr_eq(&selected, &captured));
    }
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        crate::vault_native_cancel_handle(adopted_lease),
        VaultNativeStatus::Ok
    );

    // A cancelled candidate releases the neutral session and cannot transfer.
    let cancelled = unified_flow::test_begin_unified(Some(address.as_bytes()));
    let cancel = crate::vault_lifecycle_event(
        viewing_api::unified_flow::LIFECYCLE_UNIFIED_CANCEL,
        3,
        TEST_FRONT | crate::VAULT_FACT_DELIBERATE,
        cancelled,
    );
    assert_eq!(cancel.status, VaultNativeStatus::Ok);
    let result = crate::vault_unified_scan_adopt_address(cancelled);
    assert_eq!(result, VaultNativeStatus::InvalidHandle);
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    unified_flow::test_cancel_and_end(cancelled);

    // Stale viewing selection refuses transfer and releases the neutral owner.
    let stale = unified_flow::test_begin_unified(Some(address.as_bytes()));
    viewing_api::owner().lock().unwrap().selection.generation += 1;
    let result = crate::vault_unified_scan_adopt_address(stale);
    assert_eq!(result, VaultNativeStatus::ViewingStale);
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    unified_flow::test_cancel_and_end(stale);
    unified_flow::test_fresh_flow_available();
}
