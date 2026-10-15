use std::sync::OnceLock;

use seal_core::{
    AccountContext, Error, Policy,
    mixed_pool::{
        MixedPoolPolicy, sign_mixed_pool_authorized, validate_mixed_pool_signing_request,
    },
    native_operation::{BeginError, NativeOperation, ReviewBinding},
    native_vault::{VaultDraft, VaultMaterial},
    validate_signing_request,
};
use seal_protocol::{Message, NetworkId, PoolId, RequestId, SigningRequest, SigningResponse};
use seal_test_host::{
    finalization::{HostVerificationError, verify_and_finalize},
    fixture::{SYNTHETIC_RECIPIENT_SEED, SYNTHETIC_SENDER_SEED, SYNTHETIC_VAULT_SEED},
    mixed_pool_fixture::{
        CHANGE_ZAT, FEE_ZAT, MixedPoolFixture, ORCHARD_INPUT_ZAT, RECIPIENT_ZAT,
        build_foreign_ironwood_input_fixture, build_foreign_orchard_input_fixture,
        build_mixed_pool_fixture, build_mixed_pool_fixture_for_seed, prove_mixed_pool_fixture,
    },
};

fn fixture() -> &'static MixedPoolFixture {
    static FIXTURE: OnceLock<MixedPoolFixture> = OnceLock::new();
    FIXTURE.get_or_init(|| build_mixed_pool_fixture().unwrap())
}

fn request_for(fixture: &MixedPoolFixture) -> (SigningRequest, AccountContext) {
    let commitment =
        seal_protocol::compute_account_commitment(NetworkId::Testnet, 0, &fixture.account_ufvk)
            .unwrap();
    let account =
        AccountContext::from_ufvk(NetworkId::Testnet, &fixture.account_ufvk, commitment).unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x72; 32]),
        NetworkId::Testnet,
        commitment,
        fixture.signer_pczt.clone(),
    )
    .unwrap();
    (request, account)
}

fn sign_response(fixture: &MixedPoolFixture) -> (SigningRequest, SigningResponse) {
    let (request, account) = request_for(fixture);
    let validated =
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account)
            .unwrap();
    let response =
        sign_mixed_pool_authorized(validated.authorize_for_test(), &SYNTHETIC_SENDER_SEED).unwrap();
    (request, response)
}

#[test]
fn both_pools_are_verified_signed_and_extracted_without_changing_effects() {
    let fixture = fixture();
    let (request, account) = request_for(fixture);
    let validated =
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account)
            .unwrap();
    let review = validated.review();
    assert_eq!(review.fee_zat, FEE_ZAT);
    assert_eq!(review.external.amount_zat, RECIPIENT_ZAT);
    assert_eq!(review.change.amount_zat, CHANGE_ZAT);
    assert_eq!(review.orchard_value_balance_zat, ORCHARD_INPUT_ZAT as i64);
    assert_eq!(
        review.ironwood_value_balance_zat,
        -((ORCHARD_INPUT_ZAT - FEE_ZAT) as i64)
    );
    assert_eq!(validated.effect_hash(), &fixture.effect_hash);
    assert_eq!(validated.required_signatures().len(), 2);
    assert_eq!(validated.required_signatures()[0].pool, PoolId::Orchard);
    assert_eq!(validated.required_signatures()[1].pool, PoolId::Ironwood);
    let review_hash = *validated.review_hash();
    let response =
        sign_mixed_pool_authorized(validated.authorize_for_test(), &SYNTHETIC_SENDER_SEED).unwrap();
    assert_eq!(response.signatures.len(), 2);
    let wire = Message::SigningResponse(response).encode().unwrap();
    let Message::SigningResponse(response) = Message::decode(&wire).unwrap() else {
        panic!("mixed-pool signing response");
    };
    let proven = prove_mixed_pool_fixture(fixture).unwrap();
    let final_tx = verify_and_finalize(&proven, &request, review_hash, &response).unwrap();
    assert_eq!(final_tx.txid, fixture.effect_hash);
    assert_eq!(final_tx.effect_hash, fixture.effect_hash);
    assert!(!final_tx.bytes.is_empty());
}

#[test]
fn mixed_pool_request_cannot_enter_ordinary_admission() {
    let (request, account) = request_for(fixture());
    assert!(matches!(
        validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &request, &account),
        Err(Error::UnsupportedPools)
    ));
}

#[test]
fn foreign_orchard_input_is_rejected_even_when_ironwood_input_is_owned() {
    let fixture = build_foreign_orchard_input_fixture().unwrap();
    let (request, account) = request_for(&fixture);
    assert!(matches!(
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account),
        Err(Error::InvalidPczt(_))
    ));
}

#[test]
fn foreign_ironwood_input_is_rejected_even_when_orchard_input_is_owned() {
    let fixture = build_foreign_ironwood_input_fixture().unwrap();
    let (request, account) = request_for(&fixture);
    assert!(matches!(
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account),
        Err(Error::InvalidPczt(_))
    ));
}

#[test]
fn wrong_seed_cannot_sign_an_authorized_mixed_request() {
    let (request, account) = request_for(fixture());
    let validated =
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account)
            .unwrap();
    assert!(matches!(
        sign_mixed_pool_authorized(validated.authorize_for_test(), &SYNTHETIC_RECIPIENT_SEED),
        Err(Error::SeedDoesNotMatchAccount)
    ));
}

#[test]
fn wrong_network_is_rejected_before_mixed_pool_verification() {
    let (mut request, account) = request_for(fixture());
    request.network = NetworkId::Mainnet;
    assert!(matches!(
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account),
        Err(Error::NetworkMismatch)
    ));
}

#[test]
fn changed_account_commitment_cannot_reuse_a_mixed_pool_request() {
    let (mut request, account) = request_for(fixture());
    request.account_commitment = seal_protocol::AccountCommitment::new([0x73; 32]);
    assert!(matches!(
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account),
        Err(Error::AccountCommitmentMismatch)
    ));
}

#[test]
fn claimed_digest_must_match_the_exact_mixed_pool_request() {
    let (mut request, account) = request_for(fixture());
    request.request_digest = seal_protocol::RequestDigest::new([0x74; 32]);
    assert!(matches!(
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account),
        Err(Error::RequestDigestMismatch)
    ));
}

#[test]
fn partial_response_cannot_be_applied_to_the_original_transaction() {
    let fixture = fixture();
    let (request, mut response) = sign_response(fixture);
    response.signatures.pop();
    assert!(matches!(
        verify_and_finalize(
            &fixture.base_pczt,
            &request,
            response.review_hash,
            &response
        ),
        Err(HostVerificationError::SignatureSetMismatch)
    ));
}

#[test]
fn signature_from_the_other_pool_cannot_replace_the_required_signature() {
    let fixture = fixture();
    let (request, mut response) = sign_response(fixture);
    response.signatures[0].signature = response.signatures[1].signature;
    assert!(matches!(
        verify_and_finalize(
            &fixture.base_pczt,
            &request,
            response.review_hash,
            &response
        ),
        Err(HostVerificationError::InvalidSignature(_))
    ));
}

fn public_synthetic_vault() -> VaultMaterial {
    // Published entropy-zero BIP39 fixture; these words control no funds.
    let mut words = [0u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore(&words).unwrap();
    let answers = draft
        .confirmation_positions()
        .map(|position| words[usize::from(position)]);
    draft.confirm(&answers).unwrap()
}

#[test]
fn native_vault_completes_the_same_reviewed_mixed_operation() {
    let fixture = build_mixed_pool_fixture_for_seed(&SYNTHETIC_VAULT_SEED).unwrap();
    let (request, account) = request_for(&fixture);
    let validated =
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account)
            .unwrap();
    let expected_review_hash = *validated.review_hash();
    let binding = ReviewBinding::from_bytes(
        *validated.request_digest().as_bytes(),
        *validated.review_hash().as_bytes(),
        *validated.effect_hash(),
    );
    let operation = NativeOperation::begin_mixed_pool(validated, binding).unwrap();
    let lease = *operation.lease_bytes();
    let response = public_synthetic_vault().finish(operation, &lease).unwrap();
    assert_eq!(response.signatures.len(), 2);
    let proven = prove_mixed_pool_fixture(&fixture).unwrap();
    let finalized =
        verify_and_finalize(&proven, &request, expected_review_hash, &response).unwrap();
    assert_eq!(finalized.txid, fixture.effect_hash);
}

#[test]
fn native_mixed_approval_rejects_each_substituted_binding() {
    let (request, account) = request_for(fixture());
    for field in 0..3 {
        let validated = validate_mixed_pool_signing_request(
            MixedPoolPolicy::bounded_testnet(),
            &request,
            &account,
        )
        .unwrap();
        let mut digest = *validated.request_digest().as_bytes();
        let mut review = *validated.review_hash().as_bytes();
        let mut effects = *validated.effect_hash();
        match field {
            0 => digest[0] ^= 1,
            1 => review[0] ^= 1,
            _ => effects[0] ^= 1,
        }
        let binding = ReviewBinding::from_bytes(digest, review, effects);
        assert!(matches!(
            NativeOperation::begin_mixed_pool(validated, binding),
            Err(BeginError::BindingMismatch)
        ));
    }
}

#[test]
fn native_mixed_completion_rejects_a_substituted_lease() {
    let fixture = build_mixed_pool_fixture_for_seed(&SYNTHETIC_VAULT_SEED).unwrap();
    let (request, account) = request_for(&fixture);
    let validated =
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account)
            .unwrap();
    let binding = ReviewBinding::from_bytes(
        *validated.request_digest().as_bytes(),
        *validated.review_hash().as_bytes(),
        *validated.effect_hash(),
    );
    let operation = NativeOperation::begin_mixed_pool(validated, binding).unwrap();
    let mut lease = *operation.lease_bytes();
    lease[0] ^= 1;
    assert!(public_synthetic_vault().finish(operation, &lease).is_err());
}

#[test]
fn native_mixed_completion_rejects_a_different_vault_account() {
    let (request, account) = request_for(fixture());
    let validated =
        validate_mixed_pool_signing_request(MixedPoolPolicy::bounded_testnet(), &request, &account)
            .unwrap();
    let binding = ReviewBinding::from_bytes(
        *validated.request_digest().as_bytes(),
        *validated.review_hash().as_bytes(),
        *validated.effect_hash(),
    );
    let operation = NativeOperation::begin_mixed_pool(validated, binding).unwrap();
    let lease = *operation.lease_bytes();
    assert!(matches!(
        public_synthetic_vault().finish(operation, &lease),
        Err(seal_core::native_vault::VaultError::SigningFailed)
    ));
}
