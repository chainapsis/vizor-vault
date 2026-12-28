use super::*;
use crate::test_governance::fixtures;
use vizor_vault_core::signing_round_verification::{
    self as rounds, SigningMemberReview, SigningRoundLimits,
};
use vizor_vault_protocol::{
    RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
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
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x67; 32]),
        account.network(),
        account.account_commitment(),
        requests
            .into_iter()
            .enumerate()
            .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r))
            .collect(),
    )
    .unwrap();
    rounds::prepare_request(
        &context,
        SpendPolicy::provisional(account.network()),
        request,
        SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap(),
    )
    .unwrap()
}

fn facts<'a>(
    p: &'a rounds::PreparedCustodyFreeRound,
    request_digest: &'a [u8; 32],
    binding: &'a [u8; 32],
) -> RoundReviewProjectionFacts<'a> {
    static ID: [u8; 32] = [0x67; 32];
    RoundReviewProjectionFacts {
        voting: p.review().voting_delegation(),
        operation_id: &ID,
        request_digest,
        network: match p
            .member_reviews()
            .next()
            .unwrap()
            .1
            .voting_delegation()
            .unwrap()
            .network
        {
            vizor_vault_core::ReviewNetwork::Mainnet => NetworkId::Mainnet,
            vizor_vault_core::ReviewNetwork::Testnet => NetworkId::Testnet,
        },
        account_commitment: &p
            .member_reviews()
            .next()
            .unwrap()
            .1
            .voting_delegation()
            .unwrap()
            .account_commitment,
        member_count: p.member_reviews().len() as u32,
        review_binding: binding,
        fee_zat: 0,
        fee_above_standard: false,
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
fn both_tx1_effects_profiles_project_integer_voting_schema_one() {
    use vizor_vault_test_host::governance_app_fixture::tx1_profile;

    for (network, height) in [
        (NetworkId::Mainnet, 3_685_001),
        (NetworkId::Testnet, 4_726_001),
    ] {
        let account = tx1_profile::account(network);
        for fixture in [tx1_profile::load(height), tx1_profile::load_v2(network)] {
            let request = tx1_profile::round(&fixture);
            let id = request.operation_id();
            let digest = request.round_digest();
            let prepared = rounds::prepare_request(
                &account,
                SpendPolicy::provisional(network),
                request,
                SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap(),
            )
            .unwrap();
            let binding = prepared.review().binding();
            let mut projection = facts(&prepared, digest.as_bytes(), binding.as_bytes());
            projection.operation_id = id.as_bytes();
            let bytes = encode_round_review_json(
                projection,
                prepared
                    .member_reviews()
                    .zip(prepared.member_review_hashes())
                    .map(|((ordinal, review), (_, hash))| (ordinal, review, hash)),
            )
            .unwrap();
            let value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
            assert_eq!(value["purpose"], "voting_delegation");
            assert_eq!(value["schema_version"].as_u64(), Some(1));
            assert_eq!(
                value["content"]["members"][0]["review"]["schema_version"].as_u64(),
                Some(1)
            );
        }
    }
}

#[test]
fn voting_projection_uses_verified_originals_without_openings_or_payment_facts() {
    for f in &fixtures::FIXTURES {
        assert_eq!(f.signatures.len(), f.pczts.len());
        let prepared = prepared(f);
        let request_digest = [0x68; 32];
        let binding = *prepared.review().binding().as_bytes();
        let bytes = encode_round_review_json(
            facts(&prepared, &request_digest, &binding),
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
        assert_eq!(value["schema_version"], 1);
        assert_eq!(value["purpose"], "voting_delegation");
        let content = &value["content"];
        assert_eq!(content.as_object().unwrap().len(), 9);
        assert!(content.get("fee_zat").is_none());
        assert!(content.get("total_leaving_zat").is_none());
        let voting = prepared.review().voting_delegation().unwrap();
        assert_eq!(content["delegated_amount_zat"], voting.delegated_amount_zat);
        assert_eq!(content["hotkey_receiver"].as_str().unwrap().len(), 86);
        assert!((1..=128).contains(&voting.hotkey_address.len()));
        for member in content["members"].as_array().unwrap() {
            let review = &member["review"];
            assert_eq!(review["schema_version"], 1);
            assert_eq!(review.as_object().unwrap().len(), 19);
            assert!((1..=128).contains(&review["hotkey_address"].as_str().unwrap().len()));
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
                facts(&prepared, &request_digest, &binding),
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
    let request_digest = [0x68; 32];
    let binding = *prepared.review().binding().as_bytes();
    let projection = facts(&prepared, &request_digest, &binding);
    let expected: Vec<_> = prepared
        .member_reviews()
        .zip(prepared.member_review_hashes())
        .map(|((ordinal, member), (_, hash))| {
            let SigningMemberReview::VotingDelegation(review) = member else {
                panic!("voting fixture")
            };
            super::VotingMemberEnvelope {
                ordinal,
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
    let facts = facts(&prepared, &request_digest, &binding);
    for mutate in [
        |v: &mut serde_json::Value| v["schema_version"] = serde_json::json!(3),
        |v: &mut serde_json::Value| v["purpose"] = serde_json::json!("payment"),
        |v: &mut serde_json::Value| v["content"]["real_notes"] = serde_json::json!([]),
        |v: &mut serde_json::Value| v["content"]["ballot_count"] = serde_json::json!(999),
        |v: &mut serde_json::Value| v["content"]["members"][1]["ordinal"] = serde_json::json!(0),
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
        |v: &mut serde_json::Value| {
            v["content"]["members"][0]["review"]["required_signatures"][0]["action_index"] =
                serde_json::json!(1)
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

fn public_sources() -> Vec<GovernanceReview> {
    prepared(&fixtures::FIXTURES[3])
        .member_reviews()
        .map(|(_, member)| match member {
            SigningMemberReview::VotingDelegation(review) => review.clone(),
            _ => panic!("voting fixture"),
        })
        .collect()
}

fn aggregate_sources(members: &[GovernanceReview]) -> rounds::SigningRoundVotingReview {
    let first = &members[0];
    rounds::SigningRoundVotingReview {
        round_id: first.round_id,
        round_name: first.round_name.clone(),
        snapshot_height: first.snapshot_height,
        hotkey_address: first.hotkey_address.clone(),
        hotkey_receiver: first.hotkey_receiver,
        raw_amount_zat: members.iter().map(|r| r.raw_amount_zat).sum(),
        delegated_amount_zat: members.iter().map(|r| r.delegated_amount_zat).sum(),
        ballot_count: members.iter().map(|r| r.ballot_count).sum(),
    }
}

// Exercise the production serializer/read-back gate with independently supplied
// public facts. Core verification of real requests is covered by prepared().
fn encode_public_sources(
    members: &[GovernanceReview],
    voting: &rounds::SigningRoundVotingReview,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let facts = RoundReviewProjectionFacts {
        voting: Some(voting),
        operation_id: &[0x71; 32],
        request_digest: &[0x72; 32],
        network: match members[0].network {
            vizor_vault_core::ReviewNetwork::Mainnet => NetworkId::Mainnet,
            vizor_vault_core::ReviewNetwork::Testnet => NetworkId::Testnet,
        },
        account_commitment: &members[0].account_commitment,
        member_count: members.len() as u32,
        review_binding: &[0x74; 32],
        fee_zat: 0,
        fee_above_standard: false,
        change_index_unusual: false,
        member_change_index_reviews: &[],
        total_leaving_zat: 0,
        projected_response_canonical_bytes: 512,
        projected_response_fragment_count: 2,
        pools: &[],
        verified_intermediates: &[],
    };
    encode_round_review_json(
        facts,
        members.iter().enumerate().map(|(ordinal, review)| {
            (
                ordinal as u32,
                SigningMemberReview::VotingDelegation(review),
                vizor_vault_protocol::ReviewHash::new([0x75; 32]),
            )
        }),
    )
}

#[test]
fn voting_projection_bounds_each_address_in_utf8_bytes() {
    let original = public_sources();
    let mut accepted = Vec::new();
    for (name, address) in [
        ("empty", String::new()),
        ("129 ASCII bytes", "a".repeat(129)),
        ("130 UTF8 bytes", "é".repeat(65)),
    ] {
        for aggregate in [false, true] {
            let mut members = original.clone();
            let mut voting = aggregate_sources(&members);
            if aggregate {
                voting.hotkey_address = address.clone();
            } else {
                members[0].hotkey_address = address.clone();
            }
            if !matches!(
                encode_public_sources(&members, &voting),
                Err(VaultNativeStatus::BindingMismatch)
            ) {
                accepted.push((name, aggregate));
            }
        }
    }
    assert!(
        accepted.is_empty(),
        "invalid address facts accepted: {accepted:?}"
    );
    for address in ["a".repeat(128), "é".repeat(64)] {
        let mut members = original.clone();
        members[0].hotkey_address = address;
        let voting = aggregate_sources(&members);
        assert!(encode_public_sources(&members, &voting).is_ok());
    }
}

#[test]
fn voting_projection_enforces_member_and_aggregate_ballot_invariants() {
    use vizor_vault_core::governance::{BALLOT_DIVISOR, MAX_MONEY};
    let maximum = MAX_MONEY / BALLOT_DIVISOR;
    let original = public_sources();
    let mut invalid = Vec::new();
    for (name, ballots, raw, delegated) in [
        ("zero ballots", 0, BALLOT_DIVISOR, BALLOT_DIVISOR),
        (
            "member maximum plus one",
            maximum + 1,
            MAX_MONEY + BALLOT_DIVISOR,
            MAX_MONEY + BALLOT_DIVISOR,
        ),
        ("member quantization", 1, 2 * BALLOT_DIVISOR, BALLOT_DIVISOR),
        (
            "member delegated amount",
            1,
            BALLOT_DIVISOR,
            BALLOT_DIVISOR + 1,
        ),
    ] {
        let mut members = vec![original[0].clone()];
        members[0].ballot_count = ballots;
        members[0].raw_amount_zat = raw;
        members[0].delegated_amount_zat = delegated;
        invalid.push((name, members.clone(), aggregate_sources(&members)));
    }
    for (name, field) in [
        ("aggregate raw sum", 0),
        ("aggregate delegated sum", 1),
        ("aggregate ballot sum", 2),
    ] {
        let members = original.clone();
        let mut voting = aggregate_sources(&members);
        match field {
            0 => voting.raw_amount_zat += 1,
            1 => voting.delegated_amount_zat += 1,
            2 => voting.ballot_count += 1,
            _ => unreachable!(),
        }
        invalid.push((name, members, voting));
    }
    let mut members = original.clone();
    for r in &mut members {
        r.ballot_count = maximum;
        r.raw_amount_zat = MAX_MONEY;
        r.delegated_amount_zat = MAX_MONEY;
    }
    invalid.push((
        "aggregate exceeds ceiling",
        members.clone(),
        aggregate_sources(&members),
    ));
    let mut overflow = original.clone();
    let voting = aggregate_sources(&overflow);
    overflow[0].raw_amount_zat = u64::MAX;
    overflow[1].raw_amount_zat = 1;
    invalid.push(("u64 raw sum wrap candidates", overflow, voting));
    let accepted: Vec<_> = invalid
        .iter()
        .filter_map(|(name, members, voting)| {
            (!matches!(
                encode_public_sources(members, voting),
                Err(VaultNativeStatus::BindingMismatch)
            ))
            .then_some(*name)
        })
        .collect();
    assert!(
        accepted.is_empty(),
        "invalid voting arithmetic accepted: {accepted:?}"
    );

    // Raw remainders accumulate across members; aggregate quantization must not
    // round them into an extra ballot that no individual member authorized.
    for (count, ballots, remainder) in [
        (1, maximum, 0),
        (2, maximum / 2, 0),
        (2, 1, BALLOT_DIVISOR - 1),
    ] {
        let mut members = vec![original[0].clone(); count];
        for r in &mut members {
            r.ballot_count = ballots;
            r.delegated_amount_zat = ballots * BALLOT_DIVISOR;
            r.raw_amount_zat = r.delegated_amount_zat + remainder;
        }
        let voting = aggregate_sources(&members);
        assert!(encode_public_sources(&members, &voting).is_ok());
    }
}
