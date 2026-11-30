//! Public synthetic passphrase signing, with no platform credential simulation.

use vault_core::{
    native_operation::{NativeSpendOperation, SpendReviewBinding},
    native_vault::{VaultDraft, VaultError, VaultMaterial},
    passphrase::NativePassphrase,
    signing_account::SigningAccountContext,
    spend_v2::{SpendPolicyV2, SpendScopeV2, validate_spend_v2},
};
use vault_protocol::{NetworkId, RequestId, ReviewHash, SigningRequest};
use vault_test_host::{
    finalization::verify_and_finalize, fixture::build_independent_batch_item_for_seed_and_network,
};

fn public_material(network: NetworkId) -> VaultMaterial {
    // Public entropy-zero BIP39 vector: 23 abandon words followed by art.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();
    let answers = draft
        .confirmation_positions()
        .map(|position| words[position as usize]);
    draft.confirm(&answers).unwrap()
}

fn passphrase(value: &str) -> NativePassphrase {
    NativePassphrase::from_utf8(value.as_bytes().to_vec().into()).unwrap()
}

fn operation(
    material: &VaultMaterial,
    passphrase: &NativePassphrase,
    request: &SigningRequest,
) -> (NativeSpendOperation, [u8; 32], ReviewHash) {
    let view = material
        .process_viewing_identity_with_passphrase(passphrase)
        .unwrap();
    let export = view.account_export().unwrap();
    let account = SigningAccountContext::from_account_export(&export).unwrap();
    let validated = validate_spend_v2(
        SpendPolicyV2::provisional(request.network),
        request,
        account.account_context(),
        SpendScopeV2::Single,
    )
    .unwrap();
    let hash = *validated.review_hash();
    let binding = SpendReviewBinding::from_bytes(
        *validated.request_id().as_bytes(),
        *validated.request_digest().as_bytes(),
        *hash.as_bytes(),
        *validated.effect_hash(),
        *validated.shielded_sighash(),
    );
    let operation = NativeSpendOperation::begin(validated, binding).unwrap();
    let lease = *operation.lease_bytes();
    (operation, lease, hash)
}

#[test]
fn fresh_passphrase_material_signs_both_networks_and_rejects_base_or_typo() {
    // Independently computed with Python unicodedata.normalize('NFKD', ...)
    // and hashlib.pbkdf2_hmac('sha512', mnemonic, 'mnemonic' + passphrase, 2048).
    // This public seed is fixture input, never a seed getter from VaultMaterial.
    let seed = hex::decode(concat!(
        "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
        "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
    ))
    .unwrap();
    let reviewed = passphrase("Café");
    let equivalent = passphrase("Cafe\u{301}");
    let typo = passphrase("Cafe");

    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let material = public_material(network);
        let protected = material.protected_payload().unwrap();
        let account = material.account_export_with_passphrase(&reviewed).unwrap();
        let fixture =
            build_independent_batch_item_for_seed_and_network(&seed, 0, true, network).unwrap();
        assert_eq!(account.canonical_ufvk, fixture.account_ufvk);
        let request = SigningRequest::new(
            RequestId::new([0x64; 32]),
            network,
            account.account_commitment,
            fixture.signer_pczt,
        )
        .unwrap();

        let (pending, lease, hash) = operation(&material, &reviewed, &request);
        // A fresh parsed protected record replaces the review-time material.
        let fresh =
            VaultMaterial::from_protected_payload_for_network(&protected[..], network).unwrap();
        let response = fresh
            .finish_spend_with_passphrase(pending, &lease, &equivalent)
            .unwrap();
        let finalized =
            verify_and_finalize(&fixture.proven_pczt, &request, hash, &response).unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);

        let (pending, lease, _) = operation(&material, &reviewed, &request);
        assert!(matches!(
            fresh.finish_spend_with_passphrase(pending, &lease, &typo),
            Err(VaultError::SigningFailed)
        ));
        let (pending, lease, _) = operation(&material, &reviewed, &request);
        assert!(matches!(
            fresh.finish_spend(pending, &lease),
            Err(VaultError::SigningFailed)
        ));
        let (pending, mut wrong_lease, _) = operation(&material, &reviewed, &request);
        wrong_lease[0] ^= 1;
        assert!(matches!(
            fresh.finish_spend_with_passphrase(pending, &wrong_lease, &equivalent),
            Err(VaultError::SigningFailed)
        ));
        assert_eq!(*protected, *fresh.protected_payload().unwrap());
    }
}
