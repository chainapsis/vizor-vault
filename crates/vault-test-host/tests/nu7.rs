use pczt::Pczt;
use vault_core::{
    AccountContext, Policy, SupportedConsensusBranch,
    independent_spend_bundle::{IndependentSpendBundleError, validate_independent_spend_bundle},
    linked_tex::{LinkedTexError, sign_linked_tex_authorized, validate_linked_tex_request},
    multiple_recipient::{
        MAX_RECIPIENTS, MultipleRecipientPolicy, sign_multiple_recipient_authorized,
        validate_multiple_recipient_signing_request,
    },
    native_operation::{
        IndependentSpendBundleReviewBinding, NativeIndependentSpendBundleOperation,
    },
    native_vault::{VaultDraft, VaultMaterial},
    sign_authorized,
    spend_v2::SpendError,
    validate_signing_request,
};
use vault_protocol::{
    AccountCapabilities, AccountCommitment, AccountExport, NetworkId, RequestId, SeedFingerprint,
    SigningRequest,
    independent_spend_bundle::{
        IndependentSpendBundleId, IndependentSpendBundleRequest, IndependentSpendBundleRequestItem,
        IndependentSpendRequest, IndependentSpendResponse,
    },
};
use vault_test_host::{
    finalization::verify_and_finalize,
    fixture::{
        FixtureBuild, SYNTHETIC_VAULT_SEED, build_independent_batch_item_for_seed_and_network,
        build_independent_batch_nu7_item_for_seed_and_network,
        build_multiple_recipient_vault_nu7_fixture_for_seed_and_network,
        build_vault_nu7_fixture_for_network, prove_pczt, synthetic_nu7_target_height,
    },
    linked_tex_fixture::{
        LinkedTexRequestBuild, build_linked_tex_nu7_request_for_network,
        build_linked_tex_request_for_network, verify_and_finalize_linked_tex,
    },
};
use zcash_primitives::transaction::{Transaction, builder::NU7_DEFAULT_TX_EXPIRY_DELTA};
use zcash_protocol::consensus::BranchId;

#[test]
fn fresh_mainnet_and_testnet_nu7_builders_sign_and_finalize_the_original_pczts() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let fixture = build_vault_nu7_fixture_for_network(network).unwrap();
        let signer_pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
        let expected_target = synthetic_nu7_target_height(network).unwrap();
        assert_eq!(fixture.target_height, expected_target);
        assert_eq!(
            *signer_pczt.global().consensus_branch_id(),
            u32::from(BranchId::Nu7)
        );
        assert_eq!(*signer_pczt.global().tx_version(), 6);
        assert_eq!(
            *signer_pczt.global().expiry_height(),
            expected_target + NU7_DEFAULT_TX_EXPIRY_DELTA,
            "the fresh ordinary fixture must use the height-aware NU7 expiry"
        );

        let seed_fingerprint =
            zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED).unwrap();
        let capabilities = AccountCapabilities::new(
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
        )
        .unwrap();
        let account_export = AccountExport::new(
            network,
            0,
            SeedFingerprint::new(seed_fingerprint.to_bytes()),
            fixture.account_ufvk.clone(),
            capabilities,
        )
        .unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x77; 32]),
            network,
            account_export.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let account = AccountContext::from_ufvk(
            network,
            &fixture.account_ufvk,
            account_export.account_commitment,
        )
        .unwrap();
        let validated = validate_signing_request(
            Policy::exact(network, SupportedConsensusBranch::Nu7),
            &request,
            &account,
        )
        .unwrap();
        assert_eq!(validated.effect_hash(), &fixture.effect_hash);
        let review_hash = *validated.review_hash();
        let response =
            sign_authorized(validated.authorize_for_test(), &SYNTHETIC_VAULT_SEED).unwrap();
        let finalized =
            verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response).unwrap();
        let transaction = Transaction::read(&finalized.bytes[..], BranchId::Nu7).unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);
        assert_eq!(finalized.txid, *transaction.txid().as_ref());
    }
}

#[test]
fn fresh_mainnet_and_testnet_nu7_multiple_recipient_builders_sign_and_finalize_originals() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let fixture = build_multiple_recipient_vault_nu7_fixture_for_seed_and_network(
            &SYNTHETIC_VAULT_SEED,
            MAX_RECIPIENTS,
            network,
        )
        .unwrap();
        let signer_pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
        assert_eq!(
            *signer_pczt.global().consensus_branch_id(),
            u32::from(BranchId::Nu7)
        );
        assert_eq!(*signer_pczt.global().tx_version(), 6);

        let seed_fingerprint =
            zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED).unwrap();
        let capabilities = AccountCapabilities::new(
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
        )
        .unwrap();
        let account_export = AccountExport::new(
            network,
            0,
            SeedFingerprint::new(seed_fingerprint.to_bytes()),
            fixture.account_ufvk.clone(),
            capabilities,
        )
        .unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x78; 32]),
            network,
            account_export.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let account = AccountContext::from_ufvk(
            network,
            &fixture.account_ufvk,
            account_export.account_commitment,
        )
        .unwrap();
        let validated = validate_multiple_recipient_signing_request(
            MultipleRecipientPolicy::exact(network, SupportedConsensusBranch::Nu7),
            &request,
            &account,
        )
        .unwrap();
        assert_eq!(validated.effect_hash(), &fixture.effect_hash);
        assert_eq!(validated.review().recipients.len(), MAX_RECIPIENTS);
        let review_hash = *validated.review_hash();
        let response = sign_multiple_recipient_authorized(
            validated.authorize_for_test(),
            &SYNTHETIC_VAULT_SEED,
        )
        .unwrap();
        let finalized =
            verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response).unwrap();
        let transaction = Transaction::read(&finalized.bytes[..], BranchId::Nu7).unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);
        assert_eq!(finalized.txid, *transaction.txid().as_ref());
    }
}

#[test]
fn fresh_mainnet_and_testnet_nu7_independent_bundles_sign_exact_originals_and_reject_mixed_eras() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let material = public_vault_material(network);
        let identity = material.process_viewing_identity().unwrap();
        let account = material.account_export().unwrap();
        let fixtures = [0, 1].map(|ordinal| {
            build_independent_batch_nu7_item_for_seed_and_network(
                &SYNTHETIC_VAULT_SEED,
                ordinal,
                true,
                network,
            )
            .unwrap()
        });
        for fixture in &fixtures {
            let pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
            assert_eq!(
                *pczt.global().consensus_branch_id(),
                u32::from(BranchId::Nu7)
            );
            assert_eq!(fixture.account_ufvk, account.canonical_ufvk);
        }
        let request =
            independent_bundle_request(network, account.account_commitment, [0x79; 32], &fixtures);
        let validated = validate_independent_spend_bundle(
            &request,
            identity.legacy_account(),
            identity.paired_account(),
        )
        .unwrap();
        let review_hashes = validated
            .review()
            .items
            .iter()
            .map(|item| item.review_hash)
            .collect::<Vec<_>>();
        let binding = IndependentSpendBundleReviewBinding::from_bytes(
            request.bundle_id.0,
            request.network,
            *request.account_commitment.as_bytes(),
            request.bundle_digest.0,
            *validated.review_hash().as_bytes(),
        );
        let operation = NativeIndependentSpendBundleOperation::begin(validated, binding).unwrap();
        let lease = *operation.lease_bytes();
        let response = material
            .finish_independent_spend_bundle(operation, &lease)
            .unwrap();
        response.verify_binding(&request).unwrap();
        for (((fixture, item), request_item), review_hash) in fixtures
            .iter()
            .zip(&response.items)
            .zip(&request.items)
            .zip(review_hashes)
        {
            let IndependentSpendRequest::Signing(original) = &request_item.request;
            let IndependentSpendResponse::Signing(signed) = &item.response;
            let finalized =
                verify_and_finalize(&fixture.proven_pczt, original, review_hash, signed).unwrap();
            assert_eq!(finalized.effect_hash, fixture.effect_hash);
            assert_eq!(finalized.txid, fixture.effect_hash);
            let transaction = Transaction::read(&finalized.bytes[..], BranchId::Nu7).unwrap();
            assert_eq!(finalized.txid, *transaction.txid().as_ref());
        }

        let nu6_3 = build_independent_batch_item_for_seed_and_network(
            &SYNTHETIC_VAULT_SEED,
            1,
            true,
            network,
        )
        .unwrap();
        let mixed = independent_bundle_request(
            network,
            account.account_commitment,
            [0x7a; 32],
            &[fixtures[0].clone(), nu6_3],
        );
        assert!(matches!(
            validate_independent_spend_bundle(
                &mixed,
                identity.legacy_account(),
                identity.paired_account(),
            ),
            Err(IndependentSpendBundleError::Member {
                ordinal: 1,
                source: SpendError::UnsupportedConsensusBranch,
            })
        ));
    }
}

fn public_vault_material(network: NetworkId) -> VaultMaterial {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft.confirm(&answers).unwrap()
}

fn independent_bundle_request(
    network: NetworkId,
    account_commitment: AccountCommitment,
    bundle_id: [u8; 32],
    fixtures: &[FixtureBuild],
) -> IndependentSpendBundleRequest {
    let items = fixtures
        .iter()
        .enumerate()
        .map(|(ordinal, fixture)| IndependentSpendBundleRequestItem {
            ordinal: ordinal as u32,
            request: IndependentSpendRequest::Signing(
                SigningRequest::new(
                    RequestId::new([0x90 + ordinal as u8; 32]),
                    network,
                    account_commitment,
                    fixture.signer_pczt.clone(),
                )
                .unwrap(),
            ),
        })
        .collect();
    IndependentSpendBundleRequest::new(
        IndependentSpendBundleId(bundle_id),
        network,
        account_commitment,
        items,
    )
    .unwrap()
}

#[test]
fn fresh_regtest_linked_tex_pairs_obey_mainnet_and_testnet_exact_branch_policies() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let nu6_3 = build_linked_tex_request_for_network(network).unwrap();
        let nu6_3_response = sign_exact_linked_tex(&nu6_3, SupportedConsensusBranch::Nu6_3);
        assert_wrong_linked_tex_branch_is_rejected(&nu6_3, SupportedConsensusBranch::Nu7);
        nu6_3_response.verify_binding(&nu6_3.request).unwrap();
        assert_linked_tex_response_finalizes(
            &nu6_3,
            &nu6_3_response,
            SupportedConsensusBranch::Nu6_3,
        );

        let nu7 = build_linked_tex_nu7_request_for_network(network).unwrap();
        for original in [nu7.request.funding.pczt(), nu7.request.payment.pczt()] {
            let pczt = Pczt::parse(original).unwrap();
            assert_eq!(
                *pczt.global().consensus_branch_id(),
                u32::from(BranchId::Nu7)
            );
            assert_eq!(*pczt.global().tx_version(), 6);
            assert_eq!(*pczt.global().expiry_height(), nu7.request.expiry_height);
        }
        assert_eq!(
            nu7.request.expiry_height,
            synthetic_nu7_target_height(network).unwrap() + NU7_DEFAULT_TX_EXPIRY_DELTA,
            "the synthetic Regtest proposal must carry a profile-policy-compatible NU7 expiry"
        );
        assert_wrong_linked_tex_branch_is_rejected(&nu7, SupportedConsensusBranch::Nu6_3);
        let response = sign_exact_linked_tex(&nu7, SupportedConsensusBranch::Nu7);
        response.verify_binding(&nu7.request).unwrap();
        assert_linked_tex_response_finalizes(&nu7, &response, SupportedConsensusBranch::Nu7);
    }
}

fn sign_exact_linked_tex(
    build: &LinkedTexRequestBuild,
    branch: SupportedConsensusBranch,
) -> vault_protocol::LinkedTexResponse {
    let validated = validate_linked_tex_request(
        Policy::exact(build.request.network, branch),
        &build.request,
        &build.extension,
        &build.account,
    )
    .unwrap();
    sign_linked_tex_authorized(validated.authorize_for_test(), &build.seed).unwrap()
}

fn assert_wrong_linked_tex_branch_is_rejected(
    build: &LinkedTexRequestBuild,
    wrong_branch: SupportedConsensusBranch,
) {
    assert!(matches!(
        validate_linked_tex_request(
            Policy::exact(build.request.network, wrong_branch),
            &build.request,
            &build.extension,
            &build.account,
        ),
        Err(LinkedTexError::Pczt(
            vault_core::Error::UnsupportedConsensusBranch
        ))
    ));
}

fn assert_linked_tex_response_finalizes(
    build: &LinkedTexRequestBuild,
    response: &vault_protocol::LinkedTexResponse,
    branch: SupportedConsensusBranch,
) {
    let proven_funding = prove_pczt(build.request.funding.pczt()).unwrap();
    let (funding, payment) =
        verify_and_finalize_linked_tex(&proven_funding, &build.request, response).unwrap();
    let branch = BranchId::from(branch);
    let funding_tx = Transaction::read(&funding.bytes[..], branch).unwrap();
    let payment_tx = Transaction::read(&payment.bytes[..], branch).unwrap();
    assert_eq!(funding.txid, *build.request.funding.effect_hash.as_bytes());
    assert_eq!(payment.txid, *build.request.payment.effect_hash.as_bytes());
    assert_eq!(funding.txid, *funding_tx.txid().as_ref());
    assert_eq!(payment.txid, *payment_tx.txid().as_ref());
}
