//! Public store API tested with the mobile test host's existing synthetic inputs.

use super::*;
use vault_store::{
    native_operation::{PreparedPqOperation, SigningRoundApprovalError},
    native_vault::seed_derivations_on_this_thread,
};

fn prepare(unsigned: &Unsigned, id: u8) -> PreparedPqOperation {
    public_bip39_vault(NetworkId::Testnet)
        .process_viewing_identity()
        .unwrap()
        .prepare_pq_transparent(request(id, unsigned))
        .unwrap()
}

#[test]
fn pq_store_approval_rejects_an_unobserved_hash() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    for unsigned in each_kind() {
        let prepared = prepare(&unsigned, 0x73);
        let observed = ReviewHash::new([0; 32]); // RED: observed hash
        assert_eq!(
            prepared.approve(observed).err(),
            Some(SigningRoundApprovalError::BindingMismatch)
        );
    }
}

#[test]
fn pq_store_approval_rejects_foreign_and_rolled_back_leases_before_seed() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let identity = public_bip39_vault(NetworkId::Testnet)
        .process_viewing_identity()
        .unwrap();
    for (index, unsigned) in each_kind().into_iter().enumerate() {
        for kind in 0..4 {
            let prepared = prepare(&unsigned, 0x73);
            let review = prepared.review().hash();
            let digest = prepared.request().request_digest();
            let operation = prepared.approve(review).unwrap();
            let first = Zeroizing::new(*operation.lease_bytes());
            let (operation, foreign) = match kind {
                0 => (operation, Zeroizing::new([0; 32])),
                1 => (operation, Zeroizing::new([7; 32])),
                2 => {
                    let second = prepare(&unsigned, 0x74);
                    let review = second.review().hash();
                    let second = second.approve(review).unwrap();
                    assert_ne!(first.as_ref(), second.lease_bytes());
                    drop(operation);
                    (second, first)
                }
                3 => {
                    let restored = operation.into_prepared();
                    assert_eq!(restored.review().hash(), review);
                    assert_eq!(restored.request().request_digest(), digest);
                    let operation = restored.approve(review).unwrap();
                    assert_ne!(first.as_ref(), operation.lease_bytes());
                    (operation, first)
                }
                _ => unreachable!(),
            };
            let candidate = foreign; // RED: store lease
            let before = seed_derivations_on_this_thread();
            let result = public_bip39_vault(NetworkId::Testnet)
                .finish_pq_transparent_authorized(operation, &candidate, None, &identity);
            assert_eq!(result.err(), Some(VaultPqError::LeaseMismatch));
            assert_eq!(seed_derivations_on_this_thread(), before);
        }
        // A rejected consumed operation cannot be retried; explicit new preparation
        // and approval still complete the unchanged original transaction.
        let prepared = prepare(&unsigned, 0x75);
        let review = prepared.review().hash();
        let operation = prepared.approve(review).unwrap();
        let lease = Zeroizing::new(*operation.lease_bytes());
        let response = public_bip39_vault(NetworkId::Testnet)
            .finish_pq_transparent_authorized(operation, &lease, None, &identity)
            .unwrap();
        assert_eq!(response.request_id(), request(0x75, &unsigned).request_id());
        if index == 1 {
            completes_move_in(&unsigned, &response, &wallet());
        } else if index == 3 {
            completes_shielding(&unsigned, &response, &wallet());
        } else {
            completes(&unsigned, &response, &wallet());
        }
    }
}
