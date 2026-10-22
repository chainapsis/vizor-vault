use pczt::{
    Pczt,
    roles::{
        signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
        updater::Updater,
    },
};
use transparent::keys::AccountPrivKey;
use vault_core::{
    AccountContext, Policy,
    linked_tex::{
        LinkedTexError, LinkedTexReview, compute_linked_tex_review_hash,
        preflight_linked_tex_request, sign_linked_tex_authorized, validate_linked_tex_request,
    },
};
use vault_protocol::{
    AccountCommitment, EffectHash, LinkedTexFundingRequest, LinkedTexPaymentRequest,
    LinkedTexRequest, NetworkId, RequestId, ReviewHash, TexAccountExtension, TexCapabilities,
};
use vault_test_host::{finalization::verify_and_finalize, fixture::prove_pczt};
use vault_test_host::{
    fixture::effect_hash,
    linked_tex_fixture::{
        build_linked_tex_fixture_for_network, build_negative_shielded_funding_pczt,
    },
};
use zcash_keys::address::Address;
use zcash_protocol::consensus::Network;
use zcash_protocol::consensus::TEST_NETWORK;

fn request_fixture() -> (
    Vec<u8>,
    AccountContext,
    TexAccountExtension,
    LinkedTexRequest,
) {
    request_fixture_for_network(NetworkId::Testnet)
}

fn request_fixture_for_network(
    network: NetworkId,
) -> (
    Vec<u8>,
    AccountContext,
    TexAccountExtension,
    LinkedTexRequest,
) {
    let fixture = build_linked_tex_fixture_for_network(network).unwrap();
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let account = AccountContext::from_synthetic_seed(network, &fixture.seed).unwrap();
    let tpriv = AccountPrivKey::from_seed(&params, &fixture.seed, zip32::AccountId::ZERO).unwrap();
    let extension = TexAccountExtension::new(
        network,
        0,
        account.account_commitment(),
        tpriv.to_account_pubkey().serialize().try_into().unwrap(),
        TexCapabilities::new(TexCapabilities::SIGN_LINKED_TEX).unwrap(),
    )
    .unwrap();
    let funding_effect = effect_hash(&fixture.funding_pczt).unwrap();
    let payment_effect = effect_hash(&fixture.payment_pczt).unwrap();
    let review = LinkedTexReview {
        network: network.into(),
        account_commitment: *account.account_commitment().as_bytes(),
        expiry_height: fixture.expiry_height,
        funding_input_zat: 100_000,
        shielded_change_zat: 0,
        ephemeral_value_zat: 85_000,
        funding_fee_zat: 15_000,
        recipient_value_zat: 75_000,
        payment_fee_zat: 10_000,
        total_debit_zat: 100_000,
        ephemeral_index: fixture.ephemeral_index,
        ephemeral_output_index: fixture.ephemeral_output_index,
        recipient_p2pkh_hash: [4; 20],
    };
    let review_hash = ReviewHash(compute_linked_tex_review_hash(&review).unwrap());
    let account_commitment = account.account_commitment();
    let funding = LinkedTexFundingRequest::new(
        RequestId([1; 32]),
        network,
        account_commitment,
        fixture.funding_pczt,
        review_hash,
        EffectHash(funding_effect),
        fixture.ephemeral_index,
        fixture.ephemeral_pubkey,
        fixture.ephemeral_output_index,
        85_000,
        15_000,
        0,
    )
    .unwrap();
    let payment = LinkedTexPaymentRequest::new(
        RequestId([2; 32]),
        network,
        account_commitment,
        fixture.payment_pczt,
        review_hash,
        EffectHash(payment_effect),
        funding_effect,
        fixture.ephemeral_output_index,
        85_000,
        75_000,
        10_000,
    )
    .unwrap();
    let request = LinkedTexRequest::new(
        RequestId([3; 32]),
        network,
        account_commitment,
        extension.tex_context_commitment,
        fixture.expiry_height,
        Address::Tex([4; 20]).to_zcash_address(&params).encode(),
        [4; 20],
        funding,
        payment,
    )
    .unwrap();
    (fixture.seed, account, extension, request)
}

#[test]
fn validates_genuine_two_step_linked_tex_pair() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let (_seed, account, extension, request) = request_fixture_for_network(network);
        let validated =
            validate_linked_tex_request(Policy::nu6_3(network), &request, &extension, &account)
                .unwrap();
        assert_eq!(validated.review().total_debit_zat, 100_000);
        assert_eq!(validated.review().shielded_change_zat, 0);
    }
}

#[test]
fn rejects_a_valid_pair_under_the_other_network_policy() {
    let (_seed, account, extension, request) = request_fixture();
    assert!(matches!(
        validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Mainnet),
            &request,
            &extension,
            &account,
        ),
        Err(LinkedTexError::Pczt(vault_core::Error::NetworkMismatch))
    ));
}

#[test]
fn keyless_preflight_bounds_shape_without_granting_ownership() {
    let (_seed, account, extension, request) = request_fixture();
    let preflight =
        preflight_linked_tex_request(Policy::nu6_3(NetworkId::Testnet), request.clone()).unwrap();
    assert!(preflight.validate(&extension, &account).is_ok());
    let foreign = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[1; 64]).unwrap();
    let preflight =
        preflight_linked_tex_request(Policy::nu6_3(NetworkId::Testnet), request.clone()).unwrap();
    assert!(preflight.validate(&extension, &foreign).is_err());
    assert!(
        preflight_linked_tex_request(Policy::nu6_3(NetworkId::Mainnet), request.clone(),).is_err()
    );

    let mut corrupt_digest = request.clone();
    corrupt_digest.linked_digest.0[0] ^= 1;
    assert!(
        preflight_linked_tex_request(Policy::nu6_3(NetworkId::Testnet), corrupt_digest,).is_err()
    );

    let mut bounded_policy = Policy::nu6_3(NetworkId::Testnet);
    bounded_policy.max_actions = 0;
    assert!(preflight_linked_tex_request(bounded_policy, request.clone()).is_err());
    let mut bounded_policy = Policy::nu6_3(NetworkId::Testnet);
    bounded_policy.max_pczt_bytes = 1;
    assert!(preflight_linked_tex_request(bounded_policy, request.clone()).is_err());

    // A canonical public shape still needs account/change ownership checks.
    let mut wrong_account = request.clone();
    wrong_account.account_commitment = AccountCommitment([0x6e; 32]);
    assert!(
        preflight_linked_tex_request(Policy::nu6_3(NetworkId::Testnet), wrong_account,).is_err()
    );
    let foreign_address = Address::Tex([5; 20])
        .to_zcash_address(&TEST_NETWORK)
        .encode();
    let changed = rebind_linked_metadata(
        &request,
        request.network,
        foreign_address,
        request.payment.review_hash,
    );
    assert!(preflight_linked_tex_request(Policy::nu6_3(NetworkId::Testnet), changed,).is_err());
}

/// Rebuilds every host-controlled digest while preserving the actual payment
/// effects, recipient script and values. Metadata consistency is not ownership.
fn rebind_linked_metadata(
    request: &LinkedTexRequest,
    network: NetworkId,
    address: String,
    review_hash: ReviewHash,
) -> LinkedTexRequest {
    let payment = Updater::new(Pczt::parse(request.payment.pczt()).unwrap())
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(address.clone());
                Ok(())
            })
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    assert_eq!(
        effect_hash(&payment).unwrap(),
        *request.payment.effect_hash.as_bytes()
    );
    LinkedTexRequest::new(
        request.request_id,
        network,
        request.account_commitment,
        request.tex_context_commitment,
        request.expiry_height,
        address,
        request.recipient_p2pkh_hash,
        LinkedTexFundingRequest::new(
            request.funding.request_id,
            network,
            request.account_commitment,
            request.funding.pczt().to_vec(),
            review_hash,
            request.funding.effect_hash,
            request.funding.ephemeral_index,
            request.funding.ephemeral_pubkey,
            request.funding.ephemeral_output_index,
            request.funding.ephemeral_value_zat,
            request.funding.fee_zat,
            request.funding.shielded_change_zat,
        )
        .unwrap(),
        LinkedTexPaymentRequest::new(
            request.payment.request_id,
            network,
            request.account_commitment,
            payment,
            review_hash,
            request.payment.effect_hash,
            request.payment.parent_effect_txid,
            request.payment.parent_output_index,
            request.payment.input_value_zat,
            request.payment.recipient_value_zat,
            request.payment.fee_zat,
        )
        .unwrap(),
    )
    .unwrap()
}

#[test]
fn linked_request_metadata_rebuild_preserves_the_valid_producer_request() {
    let (_seed, account, extension, request) = request_fixture();
    let rebuilt = rebind_linked_metadata(
        &request,
        request.network,
        request.original_tex_address.clone(),
        request.payment.review_hash,
    );
    assert_eq!(rebuilt, request);
    assert!(
        validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Testnet),
            &rebuilt,
            &extension,
            &account,
        )
        .is_ok()
    );
}

#[test]
fn linked_request_rejects_foreign_tex_address_even_with_matching_output_metadata() {
    let (_seed, account, extension, request) = request_fixture();
    let foreign_address = Address::Tex([5; 20])
        .to_zcash_address(&TEST_NETWORK)
        .encode();
    let changed = rebind_linked_metadata(
        &request,
        request.network,
        foreign_address,
        request.payment.review_hash,
    );
    assert_ne!(changed.linked_digest, request.linked_digest);
    let result = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &changed,
        &extension,
        &account,
    );
    assert!(result.is_err(), "a different TEX recipient was accepted");
    assert!(matches!(
        result,
        Err(LinkedTexError::BindingMismatch("TEX recipient address"))
    ));
}

#[test]
fn linked_request_rejects_matching_address_and_hash_that_disagree_with_the_script() {
    let (_seed, account, extension, request) = request_fixture();
    let changed = rebind_linked_metadata(
        &request,
        request.network,
        Address::Tex([5; 20])
            .to_zcash_address(&TEST_NETWORK)
            .encode(),
        request.payment.review_hash,
    );
    let changed = LinkedTexRequest::new(
        changed.request_id,
        changed.network,
        changed.account_commitment,
        changed.tex_context_commitment,
        changed.expiry_height,
        changed.original_tex_address,
        [5; 20],
        changed.funding,
        changed.payment,
    )
    .unwrap();
    assert!(matches!(
        validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Testnet),
            &changed,
            &extension,
            &account
        ),
        Err(LinkedTexError::BindingMismatch("payment topology"))
    ));
}

#[test]
fn linked_request_rejects_invalid_tex_checksum_even_with_matching_output_metadata() {
    let (_seed, account, extension, request) = request_fixture();
    let mut address = request.original_tex_address.clone();
    let last = address.pop().unwrap();
    address.push(if last == 'q' { 'p' } else { 'q' });
    // The public protocol now rejects this before core admission. Also check
    // the core boundary directly so callers cannot bypass the address binding.
    assert!(matches!(
        LinkedTexRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            request.tex_context_commitment,
            request.expiry_height,
            address.clone(),
            request.recipient_p2pkh_hash,
            request.funding.clone(),
            request.payment.clone(),
        ),
        Err(vault_protocol::Error::InvalidTexAddress)
    ));
    let mut changed = request.clone();
    changed.original_tex_address = address;
    let result = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &changed,
        &extension,
        &account,
    );
    assert!(result.is_err(), "an invalid TEX checksum was accepted");
    assert!(matches!(
        result,
        Err(LinkedTexError::BindingMismatch("TEX recipient address"))
    ));
}

#[test]
fn linked_request_rejects_rehashed_mainnet_label_on_testnet_transactions() {
    let (_seed, account, extension, request) = request_fixture();
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account,
    )
    .unwrap();
    let mut review = validated.review().clone();
    review.network = vault_core::ReviewNetwork::Mainnet;
    let changed = rebind_linked_metadata(
        &request,
        NetworkId::Mainnet,
        Address::Tex(request.recipient_p2pkh_hash)
            .to_zcash_address(&Network::MainNetwork)
            .encode(),
        ReviewHash(compute_linked_tex_review_hash(&review).unwrap()),
    );
    let result = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &changed,
        &extension,
        &account,
    );
    assert!(
        result.is_err(),
        "a mainnet label on testnet PCZTs was accepted"
    );
    assert!(matches!(
        result,
        Err(LinkedTexError::Pczt(vault_core::Error::NetworkMismatch))
    ));
}

#[test]
fn rejects_funding_whose_shielded_change_exceeds_its_spend() {
    let (seed, account, extension, request) = request_fixture();
    let funding_pczt = build_negative_shielded_funding_pczt(&seed, request.expiry_height).unwrap();
    let funding = LinkedTexFundingRequest::new(
        request.funding.request_id,
        request.network,
        request.account_commitment,
        funding_pczt,
        request.funding.review_hash,
        request.funding.effect_hash,
        request.funding.ephemeral_index,
        request.funding.ephemeral_pubkey,
        request.funding.ephemeral_output_index,
        request.funding.ephemeral_value_zat,
        request.funding.fee_zat,
        request.funding.shielded_change_zat,
    )
    .unwrap();
    let changed = LinkedTexRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        request.tex_context_commitment,
        request.expiry_height,
        request.original_tex_address.clone(),
        request.recipient_p2pkh_hash,
        funding,
        request.payment.clone(),
    )
    .unwrap();
    assert!(matches!(
        validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Testnet),
            &changed,
            &extension,
            &account,
        ),
        Err(LinkedTexError::BindingMismatch("funding shielded totals"))
    ));
}

#[test]
fn ordinary_profile_rejects_linked_funding_pczt() {
    let (_seed, account, _extension, request) = request_fixture();
    let ordinary = vault_protocol::SigningRequest::new(
        request.funding.request_id,
        NetworkId::Testnet,
        AccountCommitment(*account.account_commitment().as_bytes()),
        request.funding.pczt().to_vec(),
    )
    .unwrap();
    assert!(
        vault_core::validate_signing_request(
            Policy::nu6_3(NetworkId::Testnet),
            &ordinary,
            &account,
        )
        .is_err()
    );
}

#[test]
fn rejects_extension_from_a_foreign_seed() {
    let (_seed, account, _extension, request) = request_fixture();
    let foreign =
        AccountPrivKey::from_seed(&Network::TestNetwork, &[9; 32], zip32::AccountId::ZERO).unwrap();
    let extension = TexAccountExtension::new(
        NetworkId::Testnet,
        0,
        account.account_commitment(),
        foreign.to_account_pubkey().serialize().try_into().unwrap(),
        TexCapabilities::new(TexCapabilities::SIGN_LINKED_TEX).unwrap(),
    )
    .unwrap();
    assert!(
        validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Testnet),
            &request,
            &extension,
            &account,
        )
        .is_err()
    );
}

#[test]
fn rejects_wrong_funding_dependency_before_authorization() {
    let (_seed, account, extension, request) = request_fixture();
    let payment = LinkedTexPaymentRequest::new(
        request.payment.request_id,
        request.network,
        request.account_commitment,
        request.payment.pczt().to_vec(),
        request.payment.review_hash,
        request.payment.effect_hash,
        [7; 32],
        request.payment.parent_output_index,
        request.payment.input_value_zat,
        request.payment.recipient_value_zat,
        request.payment.fee_zat,
    )
    .unwrap();
    let malformed = LinkedTexRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        request.tex_context_commitment,
        request.expiry_height,
        request.original_tex_address,
        request.recipient_p2pkh_hash,
        request.funding,
        payment,
    )
    .unwrap();
    assert!(
        validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Testnet),
            &malformed,
            &extension,
            &account,
        )
        .is_err()
    );
}

#[test]
fn signs_only_the_complete_revalidated_pair() {
    let (seed, account, extension, request) = request_fixture();
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account,
    )
    .unwrap();
    let response = sign_linked_tex_authorized(validated.authorize_for_test(), &seed).unwrap();
    response.verify_binding(&request).unwrap();
    assert_eq!(response.funding.signatures.len(), 1);
    assert_eq!(response.payment.input_index, 0);
    assert!(response.payment.signature.as_bytes().starts_with(&[0x30]));
}

#[test]
fn rejects_foreign_seed_without_returning_a_partial_response() {
    let (_seed, account, extension, request) = request_fixture();
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account,
    )
    .unwrap();
    assert!(sign_linked_tex_authorized(validated.authorize_for_test(), &[8; 32]).is_err());
}

#[test]
fn native_owner_binds_the_complete_review_and_issues_a_fresh_lease() {
    let (_seed, account, extension, request) = request_fixture();
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account,
    )
    .unwrap();
    let binding = vault_core::native_operation::LinkedTexReviewBinding::from_bytes(
        *request.linked_digest.as_bytes(),
        *validated.review_hash(),
    );
    let operation =
        vault_core::native_operation::NativeLinkedTexOperation::begin(validated, binding).unwrap();
    assert_ne!(*operation.lease_bytes(), [0; 32]);

    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account,
    )
    .unwrap();
    let wrong = vault_core::native_operation::LinkedTexReviewBinding::from_bytes(
        [7; 32],
        *validated.review_hash(),
    );
    assert!(matches!(
        vault_core::native_operation::NativeLinkedTexOperation::begin(validated, wrong),
        Err(vault_core::native_operation::BeginError::BindingMismatch)
    ));
}

#[test]
fn detached_pair_signatures_finalize_both_original_pczts() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        assert_detached_pair_signatures_finalize(network);
    }
}

fn assert_detached_pair_signatures_finalize(network: NetworkId) {
    let (seed, account, extension, request) = request_fixture_for_network(network);
    let validated =
        validate_linked_tex_request(Policy::nu6_3(network), &request, &extension, &account)
            .unwrap();
    let response = sign_linked_tex_authorized(validated.authorize_for_test(), &seed).unwrap();

    let proven_funding = prove_pczt(request.funding.pczt()).unwrap();
    let funding_request = vault_protocol::SigningRequest::new(
        request.funding.request_id,
        request.network,
        request.account_commitment,
        request.funding.pczt().to_vec(),
    )
    .unwrap();
    let funding = verify_and_finalize(
        &proven_funding,
        &funding_request,
        request.funding.review_hash,
        &response.funding,
    )
    .unwrap();
    assert_eq!(funding.txid, *request.funding.effect_hash.as_bytes());

    response.verify_binding(&request).unwrap();
    let payment_pczt = Updater::new(Pczt::parse(request.payment.pczt()).unwrap())
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_hash160_preimage(request.funding.ephemeral_pubkey.to_vec());
                Ok(())
            })
        })
        .unwrap()
        .finish();
    assert_eq!(
        effect_hash(&payment_pczt.clone().serialize().unwrap()).unwrap(),
        *request.payment.effect_hash.as_bytes()
    );
    let mut payment_signer = Signer::new(payment_pczt).unwrap();
    let signature =
        secp256k1::ecdsa::Signature::from_der(response.payment.signature.as_bytes()).unwrap();
    payment_signer
        .append_transparent_signature(response.payment.input_index as usize, signature)
        .unwrap();
    let payment = SpendFinalizer::new(payment_signer.finish())
        .finalize_spends()
        .unwrap();
    let payment = TransactionExtractor::new(payment).extract().unwrap();
    assert_eq!(
        *payment.txid().as_ref(),
        *request.payment.effect_hash.as_bytes()
    );
    let mut payment_bytes = Vec::new();
    payment.write(&mut payment_bytes).unwrap();
    assert!(!payment_bytes.is_empty());
}
