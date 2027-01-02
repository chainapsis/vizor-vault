use super::*;

#[test]
fn address_classifier_and_verifier_have_the_atomic_fixed_layouts() {
    assert_eq!(std::mem::size_of::<VaultAddressClassificationResult>(), 20);
    assert_eq!(std::mem::align_of::<VaultAddressClassificationResult>(), 4);
    assert_eq!(std::mem::size_of::<VaultAddressVerificationResult>(), 2680);
    assert_eq!(std::mem::align_of::<VaultAddressVerificationResult>(), 4);
    assert_eq!(
        std::mem::offset_of!(VaultAddressVerificationResult, original_address),
        52
    );
}

#[test]
fn operational_failure_zeroes_every_non_status_byte() {
    let result = VaultAddressVerificationResult::failure(VaultNativeStatus::ViewingStale);
    let bytes = unsafe {
        std::slice::from_raw_parts(
            (&result as *const VaultAddressVerificationResult).cast::<u8>(),
            std::mem::size_of::<VaultAddressVerificationResult>(),
        )
    };
    assert_eq!(
        &bytes[..4],
        &(VaultNativeStatus::ViewingStale as u32).to_ne_bytes()
    );
    assert!(bytes[4..].iter().all(|byte| *byte == 0));
}

#[test]
fn classifier_preserves_valid_wrong_network_metadata_and_size_guidance() {
    let mainnet = crate::public_orchard_address(
        NetworkId::Mainnet,
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap();
    let classified = unsafe { vault_address_classify_candidate(mainnet.as_ptr(), mainnet.len()) };
    assert_eq!(classified.status, VaultNativeStatus::Ok);
    assert_eq!(classified.category, 1);
    assert_eq!(classified.detected_network, 1);
    assert_eq!(classified.address_kind, 1);
    assert_eq!(classified.receiver_mask, 1);

    let oversized = vec![b'a'; vizor_vault_core::address_check::MAX_ADDRESS_RECOGNITION_BYTES + 1];
    let rejected = unsafe { vault_address_classify_candidate(oversized.as_ptr(), oversized.len()) };
    assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
    assert_eq!(rejected.category, 0);
    assert_eq!(rejected.detected_network, 0);
    assert_eq!(rejected.address_kind, 0);
    assert_eq!(rejected.receiver_mask, 0);
}
