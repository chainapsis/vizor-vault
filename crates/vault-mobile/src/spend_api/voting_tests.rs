use super::*;
use vault_core::{
    governance::{GovernanceContext, PaddingOpening, RealNoteOpening, context_key},
    signing_account::SigningAccountContext,
    signing_round_verification::{self as rounds, SigningMemberReview, SigningRoundLimits},
};
use vault_protocol::{
    RequestId, SigningRequest,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
#[path = "../../../vault-core/tests/support/governance_fixture.rs"]
mod fixtures;
#[path = "../../../vault-core/tests/support/governance.rs"]
mod support;

fn prepared(f: &fixtures::Fixture) -> rounds::PreparedCustodyFreeRound {
    let context = fixtures::account(f);
    let account = context.account_context();
    let requests: Vec<_> = (0..f.pczts.len())
        .map(|i| {
            SigningRequest::new(
                RequestId::new([i as u8; 32]),
                account.network(),
                account.account_commitment(),
                fixtures::decorate(f, i),
            )
            .unwrap()
        })
        .collect();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0x67; 32]),
        account.network(),
        account.account_commitment(),
        requests
            .iter()
            .enumerate()
            .map(|(i, r)| LogicalManifestChild::new(i as u32, r.request_id, r.request_digest))
            .collect(),
        vec![LogicalManifestRound::new(0, 0, requests.len() as u32)],
        vec![],
    )
    .unwrap();
    let request = SigningRoundRequest::round_zero(
        manifest,
        requests
            .into_iter()
            .enumerate()
            .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r))
            .collect(),
    )
    .unwrap();
    rounds::prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(account.network()),
        request,
        SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 256 * 1024, 64).unwrap(),
    )
    .unwrap()
}

fn facts<'a>(
    p: &'a rounds::PreparedCustodyFreeRound,
    prefix: &'a [u8; 32],
    binding: &'a [u8; 32],
) -> RoundReviewProjectionFacts<'a> {
    static ID: [u8; 32] = [0x67; 32];
    static MANIFEST: [u8; 32] = [0x68; 32];
    RoundReviewProjectionFacts {
        voting: p.review().voting_delegation(),
        operation_id: &ID,
        manifest_digest: &MANIFEST,
        round_index: 0,
        round_count: p.round_count(),
        first_ordinal: 0,
        end_ordinal: p.member_reviews().len() as u32,
        expected_prefix_digest: None,
        projected_prefix_digest: prefix,
        final_round: true,
        review_binding: binding,
        fee_zat: 0,
        change_index_unusual: false,
        member_change_index_reviews: &[],
        total_leaving_zat: 0,
        projected_response_canonical_bytes: 512,
        projected_response_fragment_count: 2,
        pools: &[],
        verified_intermediates: &[],
    }
}

#[test]
fn voting_projection_uses_verified_originals_without_openings_or_payment_facts() {
    for f in &fixtures::FIXTURES {
        assert_eq!(f.signatures.len(), f.pczts.len());
        let prepared = prepared(f);
        let prefix = prepared.projected_prefix_digest();
        let binding = *prepared.review().binding().as_bytes();
        let bytes = encode_round_review_json(
            facts(&prepared, &prefix, &binding),
            prepared
                .member_reviews()
                .zip(prepared.member_review_hashes())
                .map(|((ordinal, review), (hash_ordinal, hash))| {
                    assert_eq!(ordinal, hash_ordinal);
                    (ordinal, review, hash)
                }),
        )
        .unwrap();
        let value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(value["schema_version"], 2);
        assert_eq!(value["purpose"], "voting_delegation");
        let content = &value["content"];
        assert_eq!(content.as_object().unwrap().len(), 9);
        assert!(content.get("fee_zat").is_none());
        assert!(content.get("total_leaving_zat").is_none());
        let voting = prepared.review().voting_delegation().unwrap();
        assert_eq!(content["delegated_amount_zat"], voting.delegated_amount_zat);
        assert_eq!(content["hotkey_receiver"].as_str().unwrap().len(), 86);
        for member in content["members"].as_array().unwrap() {
            let review = &member["review"];
            assert_eq!(review.as_object().unwrap().len(), 19);
            for forbidden in [
                "real_notes",
                "padding",
                "van_blinding",
                "rho",
                "rseed",
                "context",
            ] {
                assert!(review.get(forbidden).is_none());
            }
            assert_eq!(
                review["required_signatures"],
                serde_json::json!([{"pool":"ironwood","action_index":0}])
            );
        }
        assert_eq!(
            encode_round_review_json_with_cap(
                facts(&prepared, &prefix, &binding),
                prepared
                    .member_reviews()
                    .zip(prepared.member_review_hashes())
                    .map(|((o, r), (_, h))| (o, r, h)),
                bytes.len() - 1
            )
            .unwrap_err(),
            VaultNativeStatus::ResponseLimit
        );
    }
}

#[test]
fn voting_projection_rejects_purpose_schema_private_fields_and_fact_mutations() {
    let prepared = prepared(&fixtures::FIXTURES[3]);
    let prefix = prepared.projected_prefix_digest();
    let binding = *prepared.review().binding().as_bytes();
    let projection = facts(&prepared, &prefix, &binding);
    let expected: Vec<_> = prepared
        .member_reviews()
        .zip(prepared.member_review_hashes())
        .map(|((ordinal, member), (_, hash))| {
            let SigningMemberReview::VotingDelegation(review) = member else {
                panic!("voting fixture")
            };
            super::VotingMemberEnvelope {
                global_ordinal: ordinal,
                review: super::VotingMemberJson::new(review, *hash.as_bytes()),
            }
        })
        .collect();
    let bytes = encode_round_review_json(
        projection,
        prepared
            .member_reviews()
            .zip(prepared.member_review_hashes())
            .map(|((o, r), (_, h))| (o, r, h)),
    )
    .unwrap();
    let facts = facts(&prepared, &prefix, &binding);
    for mutate in [
        |v: &mut serde_json::Value| v["schema_version"] = serde_json::json!(1),
        |v: &mut serde_json::Value| v["purpose"] = serde_json::json!("payment"),
        |v: &mut serde_json::Value| v["content"]["real_notes"] = serde_json::json!([]),
        |v: &mut serde_json::Value| v["content"]["ballot_count"] = serde_json::json!(999),
        |v: &mut serde_json::Value| {
            v["content"]["members"][1]["global_ordinal"] = serde_json::json!(0)
        },
        |v: &mut serde_json::Value| {
            v["content"]["members"][0]["review"]["round_name"] = serde_json::json!("changed")
        },
        |v: &mut serde_json::Value| {
            v["content"]["members"][0]["review"]["hotkey_receiver"] =
                serde_json::json!("00".repeat(43))
        },
        |v: &mut serde_json::Value| {
            v["content"]["members"][0]["review"]["raw_amount_zat"] = serde_json::json!("19000000")
        },
        |v: &mut serde_json::Value| {
            v["content"]["members"][0]["review"]["required_signatures"][0]["pool"] =
                serde_json::json!("orchard")
        },
    ] {
        let mut value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        mutate(&mut value);
        assert_eq!(
            super::strict_voting_review(
                &serde_json::to_vec(&value).unwrap(),
                &expected,
                &facts,
                prepared.review().voting_delegation().unwrap()
            ),
            Err(VaultNativeStatus::BindingMismatch)
        );
    }
}
