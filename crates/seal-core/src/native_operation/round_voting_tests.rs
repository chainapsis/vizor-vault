use super::*;
use crate::{
    RequestId, SigningRequest,
    governance::{CONTEXT_KEY, GovernanceContext, PaddingOpening, RealNoteOpening},
    native_vault::process_viewing_identity_from_raw_seed_for_test,
    signing_round_verification::{self as rounds, SigningPurpose},
    spend_v2::{bundle_sign_observer, reset_bundle_sign_observer},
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
fn identity(f: &fixtures::Fixture) -> (VaultProcessViewingIdentity, [u8; 64]) {
    let value: serde_json::Value = serde_json::from_str(f.manifest).unwrap();
    let seed = support::bytes(&value["public_synthetic_seed_hex"]);
    let network = fixtures::paired(f).paired_account().base_account.network;
    (
        process_viewing_identity_from_raw_seed_for_test(network, &seed).unwrap(),
        seed,
    )
}

#[test]
fn voting_round_uses_fresh_selected_material_and_original_pczt_signature_mapping() {
    for f in &fixtures::FIXTURES {
        let (identity, seed) = identity(f);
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
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        let completed = operation.finish(&lease, &identity, &seed).unwrap();
        assert_eq!(bundle_sign_observer(), f.pczts.len());
        pure.verify_response(completed.canonical_response())
            .unwrap();
        for (index, item) in completed.response().children().iter().enumerate() {
            let mut signer =
                pczt::roles::signer::Signer::new(pczt::Pczt::parse(f.pczts[index]).unwrap())
                    .unwrap();
            signer
                .apply_orchard_spend_auth_signature(
                    &pczt::roles::signer::SpendAuthSignature::from_parts(
                        orchard::ValuePool::Ironwood,
                        0,
                        item.response().signatures[0].signature,
                    ),
                )
                .unwrap();
            assert_eq!(f.signatures[index].len(), 64);
        }
    }
}

#[test]
fn voting_round_revalidates_every_member_before_first_signature_and_checks_exact_lease_identity() {
    let f = &fixtures::FIXTURES[3];
    let (identity, seed) = identity(f);
    let request = request(f);
    let policy = SpendPolicyV2::provisional(request.network());
    for changed in [0, 1] {
        let mut prepared = identity
            .prepare_signing_round_zero(policy, request.clone(), limits())
            .unwrap();
        prepared.state.members[changed].invalidate_review_hash_for_test();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        assert!(matches!(
            operation.finish(&lease, &identity, &seed),
            Err(SigningRoundFinishError::Revalidation)
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }
    for wrong_seed in [false, true] {
        let prepared = identity
            .prepare_signing_round_zero(policy, request.clone(), limits())
            .unwrap();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let mut lease = *operation.lease_bytes();
        if !wrong_seed {
            lease[0] ^= 1;
        }
        reset_bundle_sign_observer();
        let result = operation.finish(
            &lease,
            &identity,
            if wrong_seed { &[0x75; 64] } else { &seed },
        );
        assert!(matches!(
            (wrong_seed, result),
            (false, Err(SigningRoundFinishError::LeaseMismatch))
                | (true, Err(SigningRoundFinishError::Revalidation))
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }
}

#[test]
fn voting_round_prefix_byte_limit_accepts_exact_and_rejects_one_less() {
    let f = &fixtures::FIXTURES[3];
    let (identity, _) = identity(f);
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
