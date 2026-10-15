use pczt::{
    Pczt,
    roles::{
        signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
        updater::Updater,
    },
};
use seal_core::{
    AccountContext, Policy,
    linked_tex::{
        LinkedTexReview, compute_linked_tex_review_hash, sign_linked_tex_authorized,
        validate_linked_tex_request,
    },
};
use seal_protocol::{
    AccountCommitment, EffectHash, LinkedTexFundingRequest, LinkedTexPaymentRequest,
    LinkedTexRequest, NetworkId, RequestId, ReviewHash, TexAccountExtension, TexCapabilities,
};
use seal_test_host::{finalization::verify_and_finalize, fixture::prove_pczt};
use seal_test_host::{
    fixture::effect_hash, linked_tex_fixture::build_linked_tex_fixture_for_network,
};
use transparent::keys::AccountPrivKey;
use zcash_keys::address::Address;
use zcash_protocol::consensus::Network;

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
        Err(seal_core::linked_tex::LinkedTexError::ExtensionMismatch)
    ));
}

#[test]
fn ordinary_profile_rejects_linked_funding_pczt() {
    let (_seed, account, _extension, request) = request_fixture();
    let ordinary = seal_protocol::SigningRequest::new(
        request.funding.request_id,
        NetworkId::Testnet,
        AccountCommitment(*account.account_commitment().as_bytes()),
        request.funding.pczt().to_vec(),
    )
    .unwrap();
    assert!(seal_core::validate_signing_request(
        Policy::nu6_3(NetworkId::Testnet),
        &ordinary,
        &account,
    )
    .is_err());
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
    let binding = seal_core::native_operation::LinkedTexReviewBinding::from_bytes(
        *request.linked_digest.as_bytes(),
        *validated.review_hash(),
    );
    let operation =
        seal_core::native_operation::NativeLinkedTexOperation::begin(validated, binding).unwrap();
    assert_ne!(*operation.lease_bytes(), [0; 32]);

    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account,
    )
    .unwrap();
    let wrong = seal_core::native_operation::LinkedTexReviewBinding::from_bytes(
        [7; 32],
        *validated.review_hash(),
    );
    assert!(matches!(
        seal_core::native_operation::NativeLinkedTexOperation::begin(validated, wrong),
        Err(seal_core::native_operation::BeginError::BindingMismatch)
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
    let funding_request = seal_protocol::SigningRequest::new(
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
