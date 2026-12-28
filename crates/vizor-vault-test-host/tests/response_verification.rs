use orchard::keys::{SpendAuthorizingKey, SpendingKey};
use pczt::{Pczt, roles::signer::Signer};
use vizor_vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestDigest, RequestId, ReviewHash,
    SigningRequest, SigningResponse,
};
use vizor_vault_test_host::{
    finalization::{HostVerificationError, verify_and_finalize},
    fixture::{SYNTHETIC_SENDER_SEED, effect_hash},
};
use zcash_protocol::consensus::{NetworkConstants, Parameters, TEST_NETWORK};

const FROZEN_SIGNER_VIEW: &[u8] = include_bytes!("../../../fixtures/pczt-validation/signer.pczt");
const FROZEN_PROVEN: &[u8] = include_bytes!("../../../fixtures/pczt-validation/proven.pczt");

fn request() -> SigningRequest {
    SigningRequest::new(
        RequestId::new([0x11; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([0x22; 32]),
        FROZEN_SIGNER_VIEW.to_vec(),
    )
    .unwrap()
}

fn review_hash() -> ReviewHash {
    ReviewHash::new([0x33; 32])
}

fn valid_response(request: &SigningRequest) -> SigningResponse {
    let pczt = Pczt::parse(FROZEN_SIGNER_VIEW).unwrap();
    let action_index = pczt
        .ironwood()
        .actions()
        .iter()
        .position(|action| action.spend().spend_auth_sig().is_none())
        .unwrap();
    let sk = SpendingKey::from_zip32_seed(
        &SYNTHETIC_SENDER_SEED,
        TEST_NETWORK.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .unwrap();
    let mut signer = Signer::new(pczt).unwrap();
    signer
        .sign_ironwood(action_index, &SpendAuthorizingKey::from(&sk))
        .unwrap();
    let signed = signer.finish();
    let signature = *signed.ironwood().actions()[action_index]
        .spend()
        .spend_auth_sig()
        .as_ref()
        .unwrap();
    SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        review_hash(),
        vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: action_index as u32,
            signature: signature.into(),
        }],
    )
    .unwrap()
}

#[test]
fn frozen_request_signatures_finalize_original_proven_pczt() {
    let request = request();
    let finalized = verify_and_finalize(
        FROZEN_PROVEN,
        &request,
        review_hash(),
        &valid_response(&request),
    )
    .unwrap();
    assert_eq!(finalized.txid, effect_hash(FROZEN_PROVEN).unwrap());
    assert_eq!(finalized.effect_hash, finalized.txid);
    assert!(!finalized.bytes.is_empty());
}

#[test]
fn host_rejects_wrong_request_and_review_bindings() {
    let request = request();
    let response = valid_response(&request);
    let other_request = SigningRequest::new(
        RequestId::new([0x44; 32]),
        request.network,
        request.account_commitment,
        request.pczt().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        verify_and_finalize(FROZEN_PROVEN, &other_request, review_hash(), &response),
        Err(HostVerificationError::RequestBinding)
    ));
    let mut stale_network = request.clone();
    stale_network.network = match request.network {
        NetworkId::Mainnet => NetworkId::Testnet,
        NetworkId::Testnet => NetworkId::Mainnet,
    };
    assert!(matches!(
        verify_and_finalize(FROZEN_PROVEN, &stale_network, review_hash(), &response),
        Err(HostVerificationError::RequestBinding)
    ));
    let mut internally_inconsistent_request = request.clone();
    internally_inconsistent_request.request_digest = RequestDigest::new([0x66; 32]);
    assert!(matches!(
        verify_and_finalize(
            FROZEN_PROVEN,
            &internally_inconsistent_request,
            review_hash(),
            &response
        ),
        Err(HostVerificationError::RequestBinding)
    ));
    assert!(matches!(
        verify_and_finalize(
            FROZEN_PROVEN,
            &request,
            ReviewHash::new([0x55; 32]),
            &response
        ),
        Err(HostVerificationError::ReviewBinding)
    ));
}

#[test]
fn host_rejects_missing_unexpected_and_duplicate_signature_locations() {
    let request = request();
    let response = valid_response(&request);
    let missing = SigningResponse {
        signatures: vec![],
        ..response.clone()
    };
    assert!(matches!(
        verify_and_finalize(FROZEN_PROVEN, &request, review_hash(), &missing),
        Err(HostVerificationError::SignatureSetMismatch)
    ));

    let mut unexpected_signature = response.signatures[0].clone();
    unexpected_signature.action_index ^= 1;
    let unexpected = SigningResponse {
        signatures: vec![unexpected_signature],
        ..response.clone()
    };
    assert!(matches!(
        verify_and_finalize(FROZEN_PROVEN, &request, review_hash(), &unexpected),
        Err(HostVerificationError::SignatureSetMismatch)
    ));

    let duplicate = SigningResponse {
        signatures: vec![response.signatures[0].clone(); 2],
        ..response
    };
    assert!(matches!(
        verify_and_finalize(FROZEN_PROVEN, &request, review_hash(), &duplicate),
        Err(HostVerificationError::DuplicateSignature)
    ));
}

#[test]
fn host_rejects_signature_that_fails_upstream_redpallas_verification() {
    let request = request();
    let mut response = valid_response(&request);
    response.signatures[0].signature[0] ^= 1;
    assert!(matches!(
        verify_and_finalize(FROZEN_PROVEN, &request, review_hash(), &response),
        Err(HostVerificationError::InvalidSignature(_))
    ));
}
