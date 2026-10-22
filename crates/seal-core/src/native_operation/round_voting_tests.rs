use super::*;
use crate::{
    RequestId, SigningRequest,
    governance::{CONTEXT_KEY, GovernanceContext, PaddingOpening, RealNoteOpening},
    native_vault::process_viewing_identity_from_raw_seed_for_test,
    signing_round_verification::{self as rounds, SigningPurpose},
    transparent_operation::TransparentOperationContext,
};
use seal_protocol::logical_manifest::{
    LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
};
use seal_protocol::signing_round::SigningRoundRequestChild;
#[path = "../../tests/support/governance_fixture.rs"]
mod fixtures;
#[path = "../../tests/support/governance.rs"]
mod support;

fn limits() -> NativeSigningRoundLimits {
    NativeSigningRoundLimits::new(64, 4096, 64, 256 * 1024, 256 * 1024, 64).unwrap()
}
fn request(f: &fixtures::Fixture) -> SigningRoundRequest {
    let account = fixtures::paired(f);
    let children: Vec<_> = (0..f.pczts.len())
        .map(|index| {
            let mut id = [0x59; 32];
            id[0] = index as u8;
            SigningRoundRequestChild::new(
                index as u32,
                SigningRequest::new(
                    RequestId::new(id),
                    account.paired_account().base_account.network,
                    account.paired_account().base_account.account_commitment,
                    fixtures::decorate(f, index),
                )
                .unwrap(),
            )
        })
        .collect();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0x54; 32]),
        account.paired_account().base_account.network,
        account.paired_account().base_account.account_commitment,
        children
            .iter()
            .map(|child| {
                LogicalManifestChild::new(
                    child.global_ordinal(),
                    child.request().request_id,
                    child.request().request_digest,
                )
            })
            .collect(),
        vec![LogicalManifestRound::new(0, 0, children.len() as u32)],
        vec![],
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, children).unwrap()
}
fn identity(f: &fixtures::Fixture) -> VaultProcessViewingIdentity {
    let value: serde_json::Value = serde_json::from_str(f.manifest).unwrap();
    let seed: [u8; 64] = support::bytes(&value["public_synthetic_seed_hex"]);
    let network = fixtures::paired(f).paired_account().base_account.network;
    process_viewing_identity_from_raw_seed_for_test(network, &seed).unwrap()
}

#[test]
fn voting_round_prepares_original_raw_sdk_pczt_mapping() {
    for f in &fixtures::FIXTURES {
        let identity = identity(f);
        let request = request(f);
        let policy = SpendPolicyV2::provisional(request.network());
        let prepared = identity
            .prepare_signing_round_zero(policy, request.clone(), limits())
            .unwrap();
        assert_eq!(
            prepared.review().purpose(),
            SigningPurpose::VotingDelegation
        );
        let payload = prepared.encode_member_review_payload().unwrap();
        assert!(payload.starts_with(b"SRVW\x02"));
        assert_eq!(payload[13], 1);
        let pure = rounds::prepare_round_zero(
            identity.transparent_operation(),
            policy,
            request.clone(),
            limits(),
        )
        .unwrap();
        assert_eq!(prepared.review(), pure.review());
        assert_eq!(
            prepared.projected_prefix_digest(),
            pure.projected_prefix_digest()
        );
        assert_eq!(prepared.round_count(), 1);
        assert_eq!(
            f.signatures
                .iter()
                .filter(|value| value.len() == 64)
                .count(),
            f.pczts.len()
        );
    }
}

#[test]
fn voting_round_rejects_an_unobserved_review_binding() {
    let f = &fixtures::FIXTURES[3];
    let identity = identity(f);
    let request = request(f);
    let policy = SpendPolicyV2::provisional(request.network());
    let prepared = identity
        .prepare_signing_round_zero(policy, request, limits())
        .unwrap();
    let mut wrong = prepared.review().binding();
    wrong.0[0] ^= 1;
    assert!(matches!(
        prepared.approve(wrong),
        Err(SigningRoundApprovalError::BindingMismatch)
    ));
}

#[test]
fn voting_round_prefix_byte_limit_accepts_exact_and_rejects_one_less() {
    let f = &fixtures::FIXTURES[3];
    let identity = identity(f);
    let request = request(f);
    let policy = SpendPolicyV2::provisional(request.network());
    let prepared = identity
        .prepare_signing_round_zero(policy, request.clone(), limits())
        .unwrap();
    let bytes = prepared.state.candidate.canonical_cbor().len();
    for (bound, pass) in [(bytes, true), (bytes - 1, false)] {
        let limits = NativeSigningRoundLimits::new(64, 4096, 64, bound, 256 * 1024, 64).unwrap();
        let result = identity.prepare_signing_round_zero(policy, request.clone(), limits);
        if pass {
            assert!(result.is_ok());
        } else {
            assert!(matches!(
                result,
                Err(SigningRoundPrepareError::ResourceLimit)
            ));
        }
    }
}
