#![cfg(feature = "native-vault")]
use proptest::prelude::*;
use vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, DOCUMENT_BYTES, FAILURE_DECAY_MS, MultiWalletError,
    ROOT_RECORD_BYTES, RootRecord, VaultDocument,
};

fn root() -> RootRecord {
    // Public, unfunded test root. No recovery words or actual device storage.
    let mut bytes = [4; ROOT_RECORD_BYTES];
    bytes[..8].copy_from_slice(b"VVMROOT1");
    bytes[8..10].copy_from_slice(&1u16.to_be_bytes());
    bytes[10..16].fill(0);
    RootRecord::from_protected_record(&bytes).unwrap()
}
fn clock(ms: u64) -> Clock {
    Clock {
        boot: [1; 16],
        milliseconds: ms,
    }
}

fn occupied_fixture() -> &'static (RootRecord, Vec<u8>) {
    static STORE: std::sync::LazyLock<(RootRecord, Vec<u8>)> = std::sync::LazyLock::new(|| {
        use vault_store::multi_wallet::{Passcode, WalletPlaintext};
        let root = root();
        let mut document = VaultDocument::empty(&root).unwrap();
        let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
        for (i, digits) in [b"012345", b"543210"].iter().enumerate() {
            let mut indices = [0; 24];
            indices[23] = 102; // Existing public entropy-zero BIP39 vector, never displayed.
            let material = vault_store::native_vault::VaultDraft::restore(&indices)
                .unwrap()
                .complete_restore()
                .unwrap();
            let plaintext =
                WalletPlaintext::from_material(material, "public robustness fixture", i as u8)
                    .unwrap();
            let reserved = budget
                .begin(AttemptKind::Duplicate, clock(i as u64), &root)
                .unwrap();
            let readback = reserved.checkpoint().to_vec();
            let mut attempt = budget.acknowledge_reserved(reserved, &readback).unwrap();
            document
                .add(
                    &Passcode::from_digits(*digits).unwrap(),
                    plaintext,
                    &mut attempt,
                )
                .unwrap();
            budget.complete(attempt, clock(i as u64)).unwrap();
        }
        let bytes = document.seal(&root).unwrap();
        (root, bytes)
    });
    &STORE
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 2048, ..ProptestConfig::default() })]
    #[test]
    fn authenticated_document_truncation_and_bit_flips_never_open_as_another_document(
        offset in any::<usize>(), bit in 0u8..8, truncate in any::<bool>(),
    ) {
        let (root, original) = occupied_fixture();
        let decoded = VaultDocument::open(root, original).unwrap();
        prop_assert_eq!(original.len(), DOCUMENT_BYTES);
        prop_assert_eq!(decoded.store_id(), root.store_id());
        prop_assert_eq!(decoded.occupied(), 2);
        let mut damaged = original.clone();
        let index = offset % damaged.len();
        if truncate { damaged.truncate(index); } else { damaged[index] ^= 1 << bit; }
        prop_assert!(VaultDocument::open(root, &damaged).is_err());
    }

    #[test]
    fn root_record_changes_cannot_open_the_original_authenticated_store(
        offset in 0usize..ROOT_RECORD_BYTES, bit in 0u8..8, truncate in any::<bool>(),
    ) {
        let original_root = root();
        let document = VaultDocument::empty(&original_root).unwrap().seal(&original_root).unwrap();
        let mut damaged = original_root.protected_record().unwrap().to_vec();
        if truncate { damaged.truncate(offset); } else { damaged[offset] ^= 1 << bit; }
        // Root secret/id bytes themselves rely on the native protected-record boundary.
        // A structurally valid changed root must still fail document authentication.
        if let Ok(other_root) = RootRecord::from_protected_record(&damaged) {
            prop_assert!(VaultDocument::open(&other_root, &document).is_err());
        }
    }

    #[test]
    fn unusable_attempt_checkpoints_on_occupied_storage_never_restore_a_fresh_budget(
        offset in any::<usize>(), bit in 0u8..8, truncate in any::<bool>(), ms in 0u64..1_000_000,
    ) {
        let root = root();
        let budget = AttemptBudget::fresh(root.store_id(), clock(ms));
        let mut checkpoint = budget.seal(&root).unwrap();
        let index = offset % checkpoint.len();
        if truncate { checkpoint.truncate(index); } else { checkpoint[index] ^= 1 << bit; }
        let mut restored = AttemptBudget::restore(&root, Some(&checkpoint), true, clock(ms)).unwrap();
        prop_assert_eq!(restored.failures(), 9);
        prop_assert_eq!(restored.remaining_delay_ms(), FAILURE_DECAY_MS);
        prop_assert!(matches!(restored.begin(AttemptKind::Unlock, clock(ms), &root), Err(MultiWalletError::Delayed(FAILURE_DECAY_MS))));
    }
}

#[test]
fn document_length_boundaries_reject_cleanly() {
    let root = root();
    for length in [0, 1, DOCUMENT_BYTES - 1, DOCUMENT_BYTES + 1, 65536] {
        assert!(VaultDocument::open(&root, &vec![0; length]).is_err());
    }
}

#[test]
fn every_document_byte_is_authenticated_including_slot_ids_and_kdf_lengths() {
    let (root, original) = occupied_fixture();
    for index in 0..original.len() {
        for bit in 0..8 {
            let mut damaged = original.clone();
            damaged[index] ^= 1 << bit;
            assert!(
                VaultDocument::open(root, &damaged).is_err(),
                "public document offset {index}, bit {bit}"
            );
        }
    }
    for length in 0..original.len() {
        assert!(
            VaultDocument::open(root, &original[..length]).is_err(),
            "public document length {length}"
        );
    }
}
