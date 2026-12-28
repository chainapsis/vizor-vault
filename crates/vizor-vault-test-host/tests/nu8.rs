//! NU8 twins of the fresh NU7 Builder signing tests, on the synthetic NU8 schedule.
use pczt::Pczt;
use vizor_vault_core::{SupportedConsensusBranch, spend::SpendPolicy, spend::SpendReview};
use vizor_vault_protocol::{AccountExport, NetworkId, RequestId, SeedFingerprint, SigningRequest};
use vizor_vault_store::native_vault::VaultDraft;
use vizor_vault_test_host::{
    finalization::verify_and_finalize,
    fixture::{
        SYNTHETIC_VAULT_SEED, build_multiple_recipient_vault_nu8_fixture_for_seed_and_network,
        build_vault_nu8_fixture_for_network, synthetic_nu8_target_height,
    },
};
use zcash_primitives::transaction::{Transaction, builder::NU7_DEFAULT_TX_EXPIRY_DELTA};
use zcash_protocol::consensus::BranchId;

#[test]
fn fresh_mainnet_and_testnet_nu8_builders_sign_and_finalize_the_original_pczts() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let fixture = build_vault_nu8_fixture_for_network(network).unwrap();
        let signer_pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
        let expected_target = synthetic_nu8_target_height(network).unwrap();
        assert_eq!(fixture.target_height, expected_target);
        assert_eq!(
            *signer_pczt.global().consensus_branch_id(),
            u32::from(BranchId::Nu8)
        );
        assert_eq!(*signer_pczt.global().tx_version(), 6);
        assert_eq!(
            *signer_pczt.global().expiry_height(),
            expected_target + NU7_DEFAULT_TX_EXPIRY_DELTA,
            "the NU8 fixture keeps the height-aware NU7-era expiry delta"
        );

        let seed_fingerprint =
            zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED).unwrap();
        let account_export = AccountExport::new(
            network,
            0,
            SeedFingerprint::new(seed_fingerprint.to_bytes()),
            fixture.account_ufvk.clone(),
        )
        .unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x77; 32]),
            network,
            account_export.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let (review, response) = sign_current(&account_export, &request);
        assert_eq!(review.effect_hash, fixture.effect_hash);
        let review_hash = response.review_hash;
        let finalized =
            verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response).unwrap();
        let transaction = Transaction::read(&finalized.bytes[..], BranchId::Nu8).unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);
        assert_eq!(finalized.txid, *transaction.txid().as_ref());
        export(
            &format!("ironwood-ordinary-v6-{network:?}"),
            network,
            &fixture.proven_pczt,
            &finalized.bytes,
        );
    }
}
#[test]
fn fresh_mainnet_and_testnet_nu8_multiple_recipient_builders_sign_and_finalize_originals() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let fixture = build_multiple_recipient_vault_nu8_fixture_for_seed_and_network(
            &SYNTHETIC_VAULT_SEED,
            4,
            network,
        )
        .unwrap();
        let signer_pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
        assert_eq!(
            *signer_pczt.global().consensus_branch_id(),
            u32::from(BranchId::Nu8)
        );
        assert_eq!(*signer_pczt.global().tx_version(), 6);

        let seed_fingerprint =
            zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED).unwrap();
        let account_export = AccountExport::new(
            network,
            0,
            SeedFingerprint::new(seed_fingerprint.to_bytes()),
            fixture.account_ufvk.clone(),
        )
        .unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x78; 32]),
            network,
            account_export.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let (review, response) = sign_current(&account_export, &request);
        assert_eq!(review.effect_hash, fixture.effect_hash);
        assert_eq!(
            review
                .outputs
                .iter()
                .filter(|o| o.role == vizor_vault_core::spend::OutputRole::ExternalPayment)
                .count(),
            4
        );
        let review_hash = response.review_hash;
        let finalized =
            verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response).unwrap();
        let transaction = Transaction::read(&finalized.bytes[..], BranchId::Nu8).unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);
        assert_eq!(finalized.txid, *transaction.txid().as_ref());
        export(
            &format!("ironwood-multi-recipient-v6-{network:?}"),
            network,
            &fixture.proven_pczt,
            &finalized.bytes,
        );
    }
}

fn export(name: &str, network: NetworkId, proven: &[u8], tx_bytes: &[u8]) {
    let original = Pczt::parse(proven).unwrap();
    let signed = vizor_vault_test_host::nu8_export::Nu8Signed {
        tx_bytes: tx_bytes.to_vec(),
        signature_pools: vec![vizor_vault_protocol::PoolId::Ironwood],
    };
    vizor_vault_test_host::nu8_export::export_case(name, network, &original, &signed).unwrap();
}

fn sign_current(
    account: &AccountExport,
    request: &SigningRequest,
) -> (SpendReview, vizor_vault_protocol::SigningResponse) {
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, request.network)
        .unwrap()
        .complete_restore()
        .unwrap();
    assert!(
        material
            .account_export()
            .unwrap()
            .same_account_and_fingerprint(account)
    );
    let round = vizor_vault_test_host::round_fixture::single_request(request.clone()).unwrap();
    let identity = material.process_viewing_identity().unwrap();
    let prepared = identity
        .prepare_signing_request(
            SpendPolicy::provisional_exact(request.network, SupportedConsensusBranch::Nu8),
            round,
            vizor_vault_test_host::round_fixture::limits(),
        )
        .unwrap();
    let (_, review, hash) = prepared.member_reviews_with_hashes().next().unwrap();
    let review = review.payment().unwrap().clone();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let completed = material.finish_signing_round(operation, &lease).unwrap();
    let response = vizor_vault_protocol::SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        hash,
        completed.response().children()[0].signatures().to_vec(),
    )
    .unwrap();
    (review, response)
}
