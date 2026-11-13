use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
    sync::Arc,
};

use pczt::Pczt;
use secp256k1::{Message as SecpMessage, PublicKey, SecretKey};
use serde_json::Value;
use sha2::{Digest as _, Sha256};
#[cfg(feature = "test-authorization")]
use vault_core::signing_round_capacity_fixture::{
    SigningRoundCapacityShape, signing_round_capacity_fixture,
};
use vault_core::{
    NetworkId,
    signing_account::SigningAccountContext,
    signing_round_verification::{
        CustodyFreeVerifiedPrefix, SigningRoundLimits, SigningRoundPrepareError,
        SigningRoundVerificationError, prepare_round_continuation, prepare_round_zero,
    },
    spend_v2::SpendPolicyV2,
};
#[cfg(feature = "test-authorization")]
use vault_protocol::UrFragmentEncoder;
use vault_protocol::{
    AccountExport, Message, RequestId, ReviewHash, SigningRequest, UrMessageType,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

const CASES: [&str; 8] = [
    "testnet/base-ordinary-ironwood",
    "testnet/base-independent-two-round",
    "testnet/base-owned-transparent-two-round",
    "testnet/nfkd-hidden-owned-transparent-two-round",
    "mainnet/base-ordinary-ironwood",
    "mainnet/base-independent-two-round",
    "mainnet/base-owned-transparent-two-round",
    "mainnet/nfkd-hidden-owned-transparent-two-round",
];

#[cfg(feature = "test-authorization")]
#[test]
fn canonical_capacity_responses_cover_current_action_index_widths() {
    for (shape, canonical_bytes, fragments) in [
        (SigningRoundCapacityShape::LowIndices, 6_882, 18),
        (SigningRoundCapacityShape::HighIndices, 6_978, 18),
        (SigningRoundCapacityShape::WiderIndices, 7_266, 19),
    ] {
        let fixture = signing_round_capacity_fixture(shape);
        assert_eq!(fixture.response.encode().unwrap().len(), canonical_bytes);
        assert_eq!(
            UrFragmentEncoder::for_signing_round_response(&fixture.response, 400)
                .unwrap()
                .fragment_count(),
            fragments
        );
    }
}

fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/signing-round-v1")
}

fn read(path: impl AsRef<Path>) -> Vec<u8> {
    fs::read(path).expect("accepted signing-round fixture")
}

fn account_export(case: &Path) -> AccountExport {
    let Message::AccountExport(export) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &read(case.join("account-export.cbor")),
    )
    .expect("canonical account export") else {
        panic!("account export fixture kind");
    };
    export
}

fn limits(case: &Path) -> SigningRoundLimits {
    let value: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
    let limits = &value["limits"];
    SigningRoundLimits::new(
        limits["members"].as_u64().unwrap() as usize,
        limits["facts"].as_u64().unwrap() as usize,
        limits["signatures"].as_u64().unwrap() as usize,
        limits["prefixBytes"].as_u64().unwrap() as usize,
        limits["reviewBytes"].as_u64().unwrap() as usize,
        limits["responseItems"].as_u64().unwrap() as usize,
    )
    .unwrap()
}

struct CaseResult {
    prefix_digests: Vec<[u8; 32]>,
    round_requests: Vec<SigningRoundRequest>,
}

fn verify_case(case_name: &str) -> CaseResult {
    let case = fixture_root().join(case_name);
    let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
    let account_pairing = account_export(&case);
    let context = SigningAccountContext::from_account_export(&account_pairing).unwrap();
    let policy = SpendPolicyV2::provisional(account_pairing.network);
    let limits = limits(&case);
    let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
    let mut prior: Option<Arc<CustodyFreeVerifiedPrefix>> = None;
    let mut prefix_digests = Vec::with_capacity(round_count);
    let mut round_requests = Vec::with_capacity(round_count);

    for round in 0..round_count {
        let request_bytes = read(case.join(format!("rounds/{round:03}-request.cbor")));
        let request = SigningRoundRequest::decode(&request_bytes).unwrap();
        let response = read(case.join(format!("rounds/{round:03}-response.cbor")));
        let review_facts: Value =
            serde_json::from_slice(&read(case.join(format!("rounds/{round:03}-review.json"))))
                .unwrap();
        let projection: Value = serde_json::from_slice(&read(
            case.join(format!("rounds/{round:03}-projection.json")),
        ))
        .unwrap();
        let prepared = match prior.take() {
            None => prepare_round_zero(&context, policy, request.clone(), limits).unwrap(),
            Some(prior) => {
                prepare_round_continuation(&context, policy, request.clone(), prior, limits)
                    .unwrap()
            }
        };
        let projected = prepared.response_projection(400).unwrap();
        assert_eq!(
            prepared.review().binding().as_bytes(),
            &decode_hex_32(review_facts["aggregateReviewBinding"].as_str().unwrap())
        );
        assert_eq!(
            prepared.review().fee_zat(),
            review_facts["feeZat"].as_u64().unwrap()
        );
        assert_eq!(
            prepared.review().total_leaving_zat(),
            review_facts["totalLeavingZat"].as_u64().unwrap()
        );
        let expected_members = review_facts["members"].as_array().unwrap();
        for ((ordinal, member), expected) in prepared
            .member_reviews()
            .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
            .zip(expected_members)
        {
            assert_eq!(ordinal, expected["ordinal"].as_u64().unwrap() as u32);
            assert_eq!(
                member.effect_hash,
                decode_hex_32(expected["effectHash"].as_str().unwrap())
            );
            assert_eq!(
                member.shielded_sighash,
                decode_hex_32(expected["shieldedSighash"].as_str().unwrap())
            );
            let expected_coordinates = expected["requiredSignatures"].as_array().unwrap();
            assert_eq!(member.required_signatures.len(), expected_coordinates.len());
            for (actual, expected) in member.required_signatures.iter().zip(expected_coordinates) {
                assert_eq!(
                    actual.action_index,
                    expected["actionIndex"].as_u64().unwrap() as u32
                );
                assert_eq!(
                    review_pool_name(actual.pool),
                    expected["pool"].as_str().unwrap()
                );
            }
        }
        assert_eq!(
            projected.canonical_bytes(),
            projection["projectedCanonicalBytes"].as_u64().unwrap() as usize
        );
        assert_eq!(
            projected.fragment_count(),
            projection["projectedPrimaryFragmentCount"]
                .as_u64()
                .unwrap() as usize
        );
        assert!(projected.fragment_count() <= 12);
        let expected_prefix =
            decode_hex_32(metadata["rounds"][round]["prefixDigest"].as_str().unwrap());
        assert_eq!(prepared.projected_prefix_digest(), expected_prefix);
        assert_eq!(prepared.final_round(), round + 1 == round_count);
        let verified = prepared.verify_response(&response).unwrap();
        assert_eq!(verified.prefix().digest(), expected_prefix);
        assert_eq!(verified.response().round_index(), round as u32);
        prefix_digests.push(expected_prefix);
        round_requests.push(request);
        prior = Some(Arc::new(verified.into_parts().1));
    }
    CaseResult {
        prefix_digests,
        round_requests,
    }
}

#[test]
fn captured_rounds_verify_with_default_features() {
    verify_inventory();
    for case in CASES {
        verify_case(case);
    }
}

#[test]
fn captured_member_reviews_follow_request_order_and_verify_compact_responses() {
    verify_inventory();
    for case_name in CASES {
        let case = fixture_root().join(case_name);
        let account_pairing = account_export(&case);
        let context = SigningAccountContext::from_account_export(&account_pairing).unwrap();
        let policy = SpendPolicyV2::provisional(account_pairing.network);
        let limits = limits(&case);
        let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
        let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
        let mut prior: Option<Arc<CustodyFreeVerifiedPrefix>> = None;

        for round in 0..round_count {
            let request = SigningRoundRequest::decode(&read(
                case.join(format!("rounds/{round:03}-request.cbor")),
            ))
            .unwrap();
            let response_bytes = read(case.join(format!("rounds/{round:03}-response.cbor")));
            let response = SigningRoundResponse::decode(&response_bytes).unwrap();
            let prepared = match prior.as_ref() {
                None => prepare_round_zero(&context, policy, request.clone(), limits).unwrap(),
                Some(prior) => prepare_round_continuation(
                    &context,
                    policy,
                    request.clone(),
                    Arc::clone(prior),
                    limits,
                )
                .unwrap(),
            };
            let actual = prepared.member_review_hashes().collect::<Vec<_>>();
            let expected_ordinals = request
                .children()
                .iter()
                .map(|child| child.global_ordinal())
                .collect::<Vec<_>>();
            assert_eq!(
                actual
                    .iter()
                    .map(|(ordinal, _)| *ordinal)
                    .collect::<Vec<_>>(),
                expected_ordinals
            );
            assert_eq!(actual.len(), response.children().len());
            response
                .verify_binding(
                    &request,
                    ReviewHash::new(*prepared.review().binding().as_bytes()),
                    AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
                )
                .unwrap();
            let verified = prepared.verify_response(&response_bytes).unwrap();
            prior = Some(Arc::new(verified.into_parts().1));
        }
    }
}

#[test]
fn captured_continuations_preserve_manifest_graph_and_prefix() {
    for case in CASES.into_iter().filter(|case| case.contains("two-round")) {
        let result = verify_case(case);
        assert_eq!(result.prefix_digests.len(), 2);
        assert_ne!(result.prefix_digests[0], result.prefix_digests[1]);
        assert_eq!(
            result.round_requests[1].expected_prefix_digest(),
            Some(AcceptedPrefixDigest::new(result.prefix_digests[0]))
        );
    }
}

#[test]
fn captured_request_facts_are_descriptive_and_request_bound() {
    for case_name in CASES {
        let case = fixture_root().join(case_name);
        let pairing = account_export(&case);
        assert_eq!(
            pairing.network,
            if case_name.starts_with("mainnet/") {
                NetworkId::Mainnet
            } else {
                NetworkId::Testnet
            }
        );
        let request =
            SigningRoundRequest::decode(&read(case.join("rounds/000-request.cbor"))).unwrap();
        assert_eq!(request.account_commitment(), pairing.account_commitment);
        assert_eq!(request.round_index(), 0);
        assert!(!request.children().is_empty());
        let context = SigningAccountContext::from_account_export(&pairing).unwrap();
        let prepared = prepare_round_zero(
            &context,
            SpendPolicyV2::provisional(pairing.network),
            request,
            limits(&case),
        )
        .unwrap();
        assert_eq!(
            prepared
                .member_reviews()
                .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
                .len(),
            request_child_count(&case)
        );
    }
}

#[test]
fn compact_response_binds_child_count_and_cryptographic_request_order() {
    let case = fixture_root().join("testnet/base-independent-two-round");
    let pairing = account_export(&case);
    let context = SigningAccountContext::from_account_export(&pairing).unwrap();
    let first = SigningRoundRequest::decode(&read(case.join("rounds/000-request.cbor"))).unwrap();
    let second = SigningRoundRequest::decode(&read(case.join("rounds/001-request.cbor"))).unwrap();
    let original_manifest = first.manifest().unwrap();
    let manifest = LogicalSigningManifest::new(
        original_manifest.operation_id(),
        original_manifest.network(),
        original_manifest.account_commitment(),
        original_manifest.children().to_vec(),
        vec![LogicalManifestRound::new(0, 0, 2)],
        original_manifest.edges().to_vec(),
    )
    .unwrap();
    let request = SigningRoundRequest::round_zero(
        manifest,
        vec![
            SigningRoundRequestChild::new(0, first.children()[0].request().clone()),
            SigningRoundRequestChild::new(1, second.children()[0].request().clone()),
        ],
    )
    .unwrap();
    let prepare = || {
        prepare_round_zero(
            &context,
            SpendPolicyV2::provisional(pairing.network),
            request.clone(),
            limits(&case),
        )
        .unwrap()
    };
    let prepared = prepare();
    let aggregate = ReviewHash::new(*prepared.review().binding().as_bytes());
    let prefix = AcceptedPrefixDigest::new(prepared.projected_prefix_digest());
    let children = (0..2)
        .map(|round| {
            let original_response = SigningRoundResponse::decode(&read(
                case.join(format!("rounds/{round:03}-response.cbor")),
            ))
            .unwrap();
            SigningRoundResponseItem::new(original_response.children()[0].signatures().to_vec())
        })
        .collect::<Vec<_>>();
    let normal = SigningRoundResponse::new(&request, aggregate, prefix, children.clone())
        .unwrap()
        .encode()
        .unwrap();
    prepared.verify_response(&normal).unwrap();
    assert!(
        SigningRoundResponse::new(&request, aggregate, prefix, children[..1].to_vec()).is_err()
    );
    let mut extra = children.clone();
    extra.push(children[0].clone());
    assert!(SigningRoundResponse::new(&request, aggregate, prefix, extra).is_err());
    let mut reversed = children;
    reversed.swap(0, 1);
    let reversed = SigningRoundResponse::new(&request, aggregate, prefix, reversed)
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        prepare().verify_response(&reversed),
        Err(SigningRoundVerificationError::Signature | SigningRoundVerificationError::Coordinates)
    ));
}

#[test]
fn response_mutations_reach_the_intended_verification_layer() {
    let case = fixture_root().join("testnet/base-ordinary-ironwood");
    let initial_pairing = account_export(&case);
    let context = SigningAccountContext::from_account_export(&initial_pairing).unwrap();
    let request = SigningRoundRequest::decode(&read(case.join("rounds/000-request.cbor"))).unwrap();
    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let expected_review = ReviewHash::new(*prepared.review().binding().as_bytes());
    let expected_prefix = AcceptedPrefixDigest::new(prepared.projected_prefix_digest());
    let response =
        SigningRoundResponse::decode(&read(case.join("rounds/000-response.cbor"))).unwrap();
    let mut wrong_pool_items = clone_response_items(&response);
    wrong_pool_items[0].signatures_mut()[0].pool = vault_protocol::PoolId::Orchard;
    let wrong_pool = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(wrong_pool_items),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_pool),
        Err(SigningRoundVerificationError::Coordinates)
    ));
    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let wrong_prefix = SigningRoundResponse::new(
        &request,
        expected_review,
        AcceptedPrefixDigest::new([0xff; 32]),
        into_items(clone_response_items(&response)),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_prefix),
        Err(SigningRoundVerificationError::Binding)
    ));
    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].signature[0] ^= 1;
    let mutated = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(items),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&mutated),
        Err(SigningRoundVerificationError::Signature)
    ));

    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].action_index ^= 1;
    let wrong_coordinate = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(items),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_coordinate),
        Err(SigningRoundVerificationError::Coordinates)
    ));

    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let mut items = clone_response_items(&response);
    let mut extra = items[0].signatures[0].clone();
    extra.action_index ^= 1;
    items[0].signatures_mut().push(extra.clone());
    items[0]
        .signatures_mut()
        .sort_by_key(|signature| signature.action_index);
    let extra_coordinate = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(items),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&extra_coordinate),
        Err(SigningRoundVerificationError::Coordinates)
    ));

    let mut items = clone_response_items(&response);
    let duplicate = items[0].signatures[0].clone();
    items[0].signatures_mut().push(duplicate);
    assert!(matches!(
        SigningRoundResponse::new(
            &request,
            expected_review,
            expected_prefix,
            into_items(items),
        ),
        Err(vault_protocol::Error::DuplicateActionSignature { .. })
    ));

    let mut items = clone_response_items(&response);
    items[0].signatures_mut().push(extra);
    items[0]
        .signatures_mut()
        .sort_by_key(|signature| signature.action_index);
    items[0].signatures_mut().reverse();
    assert!(matches!(
        SigningRoundResponse::new(
            &request,
            expected_review,
            expected_prefix,
            into_items(items),
        ),
        Err(vault_protocol::Error::NonCanonicalActionOrder)
    ));

    let mut items = clone_response_items(&response);
    items[0].signatures_mut().clear();
    let missing = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(items),
    );
    assert!(matches!(
        missing,
        Err(vault_protocol::Error::ActionSignatureCount(0))
    ));

    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let wrong_binding = SigningRoundResponse::new(
        &request,
        ReviewHash::new([0x44; 32]),
        expected_prefix,
        into_items(clone_response_items(&response)),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_binding),
        Err(SigningRoundVerificationError::Binding)
    ));

    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let other = SigningRoundResponse::decode(&read(
        fixture_root().join("testnet/base-independent-two-round/rounds/001-response.cbor"),
    ))
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].signature = other.children()[0].signatures()[0].signature;
    let wrong_sighash_signature = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(items),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_sighash_signature),
        Err(SigningRoundVerificationError::Signature)
    ));

    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let foreign_key_and_sighash = SigningRoundResponse::decode(&read(
        fixture_root()
            .join("testnet/nfkd-hidden-owned-transparent-two-round/rounds/000-response.cbor"),
    ))
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].signature =
        foreign_key_and_sighash.children()[0].signatures()[0].signature;
    let foreign_key_and_sighash_signature = SigningRoundResponse::new(
        &request,
        expected_review,
        expected_prefix,
        into_items(items),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&foreign_key_and_sighash_signature),
        Err(SigningRoundVerificationError::Signature)
    ));

    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request,
        limits(&case),
    )
    .unwrap();
    let mut malformed = read(case.join("rounds/000-response.cbor"));
    malformed[0] = 0x80;
    assert!(matches!(
        prepared.verify_response(&malformed),
        Err(SigningRoundVerificationError::Protocol)
    ));

    let transparent = fixture_root().join("testnet/base-owned-transparent-two-round");
    let transparent_pairing = account_export(&transparent);
    let transparent_context =
        SigningAccountContext::from_account_export(&transparent_pairing).unwrap();
    let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
    let first_request =
        SigningRoundRequest::decode(&read(transparent.join("rounds/000-request.cbor"))).unwrap();
    let first = prepare_round_zero(
        &transparent_context,
        policy,
        first_request,
        limits(&transparent),
    )
    .unwrap()
    .verify_response(&read(transparent.join("rounds/000-response.cbor")))
    .unwrap();
    let prior = Arc::new(first.into_parts().1);
    let second_request =
        SigningRoundRequest::decode(&read(transparent.join("rounds/001-request.cbor"))).unwrap();
    let second = prepare_round_continuation(
        &transparent_context,
        policy,
        second_request.clone(),
        Arc::clone(&prior),
        limits(&transparent),
    )
    .unwrap();
    let review = ReviewHash::new(*second.review().binding().as_bytes());
    let prefix = AcceptedPrefixDigest::new(second.projected_prefix_digest());
    let stored =
        SigningRoundResponse::decode(&read(transparent.join("rounds/001-response.cbor"))).unwrap();
    let transparent_fact = second
        .member_reviews()
        .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
        .flat_map(|(_, review)| review.transparent_inputs.iter())
        .next()
        .unwrap();
    let foreign_secret = SecretKey::from_secret_bytes([0x42; 32]).unwrap();
    let foreign_pubkey = PublicKey::from_secret_key(&foreign_secret).serialize();
    assert_ne!(foreign_pubkey, transparent_fact.pubkey);
    let foreign_signature = secp256k1::ecdsa::sign(
        SecpMessage::from_digest(transparent_fact.sighash),
        &foreign_secret,
    )
    .serialize_compact();
    let mut items = clone_response_items(&stored);
    let transparent_signature = items[0]
        .signatures_mut()
        .iter_mut()
        .find(|signature| signature.pool == vault_protocol::PoolId::Transparent)
        .unwrap();
    assert_eq!(
        transparent_signature.action_index,
        transparent_fact.action_index
    );
    transparent_signature.signature = foreign_signature;
    let wrong_key = SigningRoundResponse::new(&second_request, review, prefix, into_items(items))
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        second.verify_response(&wrong_key),
        Err(SigningRoundVerificationError::Signature)
    ));

    let second = prepare_round_continuation(
        &transparent_context,
        policy,
        second_request.clone(),
        prior,
        limits(&transparent),
    )
    .unwrap();
    let mut items = clone_response_items(&stored);
    let transparent_signature = items[0]
        .signatures_mut()
        .iter_mut()
        .find(|signature| signature.pool == vault_protocol::PoolId::Transparent)
        .unwrap();
    transparent_signature.signature = to_high_s(transparent_signature.signature);
    let high_s = SigningRoundResponse::new(&second_request, review, prefix, into_items(items))
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        second.verify_response(&high_s),
        Err(SigningRoundVerificationError::Signature)
    ));
}

#[test]
fn graph_and_limit_mutations_reach_the_intended_verification_layer() {
    let case = fixture_root().join("testnet/base-independent-two-round");
    let independent_pairing = account_export(&case);
    let context = SigningAccountContext::from_account_export(&independent_pairing).unwrap();
    let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
    let first = SigningRoundRequest::decode(&read(case.join("rounds/000-request.cbor"))).unwrap();
    let prepared = prepare_round_zero(&context, policy, first, limits(&case)).unwrap();
    let verified = prepared
        .verify_response(&read(case.join("rounds/000-response.cbor")))
        .unwrap();
    let prior = Arc::new(verified.into_parts().1);
    let second = SigningRoundRequest::decode(&read(case.join("rounds/001-request.cbor"))).unwrap();
    let wrong = SigningRoundRequest::later(
        second.operation_id(),
        second.network(),
        second.account_commitment(),
        second.manifest_digest(),
        second.round_index(),
        AcceptedPrefixDigest::new([0x5a; 32]),
        second.children().to_vec(),
    )
    .unwrap();
    let prior_identity = Arc::clone(&prior);
    let prior_digest = prior.digest();
    assert!(matches!(
        prepare_round_continuation(&context, policy, wrong, Arc::clone(&prior), limits(&case),),
        Err(SigningRoundPrepareError::Binding)
    ));
    assert!(Arc::ptr_eq(&prior, &prior_identity));
    assert_eq!(prior.digest(), prior_digest);

    let skipped = SigningRoundRequest::later(
        second.operation_id(),
        second.network(),
        second.account_commitment(),
        second.manifest_digest(),
        2,
        AcceptedPrefixDigest::new(prior.digest()),
        second.children().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        prepare_round_continuation(&context, policy, skipped, Arc::clone(&prior), limits(&case),),
        Err(SigningRoundPrepareError::Binding)
    ));
    assert!(Arc::ptr_eq(&prior, &prior_identity));
    assert_eq!(prior.digest(), prior_digest);

    let foreign_case = fixture_root().join("testnet/nfkd-hidden-owned-transparent-two-round");
    let foreign_pairing = account_export(&foreign_case);
    let foreign_context = SigningAccountContext::from_account_export(&foreign_pairing).unwrap();
    let foreign_first =
        SigningRoundRequest::decode(&read(foreign_case.join("rounds/000-request.cbor"))).unwrap();
    let foreign_verified = prepare_round_zero(
        &foreign_context,
        policy,
        foreign_first,
        limits(&foreign_case),
    )
    .unwrap()
    .verify_response(&read(foreign_case.join("rounds/000-response.cbor")))
    .unwrap();
    let foreign_prior = Arc::new(foreign_verified.into_parts().1);
    let foreign_digest = foreign_prior.digest();
    let forked = SigningRoundRequest::later(
        second.operation_id(),
        second.network(),
        second.account_commitment(),
        second.manifest_digest(),
        second.round_index(),
        AcceptedPrefixDigest::new(foreign_prior.digest()),
        second.children().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        prepare_round_continuation(
            &context,
            policy,
            forked,
            Arc::clone(&foreign_prior),
            limits(&case),
        ),
        Err(SigningRoundPrepareError::Binding)
    ));
    assert_eq!(foreign_prior.digest(), foreign_digest);

    let valid_second = prepare_round_continuation(
        &context,
        policy,
        second.clone(),
        Arc::clone(&prior),
        limits(&case),
    )
    .unwrap()
    .verify_response(&read(case.join("rounds/001-response.cbor")))
    .unwrap();
    let successor = Arc::new(valid_second.into_parts().1);
    let successor_identity = Arc::clone(&successor);
    let repeated = SigningRoundRequest::later(
        second.operation_id(),
        second.network(),
        second.account_commitment(),
        second.manifest_digest(),
        second.round_index(),
        AcceptedPrefixDigest::new(successor.digest()),
        second.children().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        prepare_round_continuation(
            &context,
            policy,
            repeated,
            Arc::clone(&successor),
            limits(&case),
        ),
        Err(SigningRoundPrepareError::Binding)
    ));
    assert!(Arc::ptr_eq(&successor, &successor_identity));

    let one_byte_prefix = SigningRoundLimits::new(64, 4096, 64, 1, 8 * 1024 * 1024, 64).unwrap();
    let first = SigningRoundRequest::decode(&read(case.join("rounds/000-request.cbor"))).unwrap();
    assert!(matches!(
        prepare_round_zero(&context, policy, first, one_byte_prefix),
        Err(SigningRoundPrepareError::ResourceLimit)
    ));

    let ordinary = fixture_root().join("testnet/base-ordinary-ironwood");
    let ordinary_pairing = account_export(&ordinary);
    let ordinary_context = SigningAccountContext::from_account_export(&ordinary_pairing).unwrap();
    let ordinary_round =
        SigningRoundRequest::decode(&read(ordinary.join("rounds/000-request.cbor"))).unwrap();
    let original = ordinary_round.children()[0].request().clone();
    let duplicate = SigningRequest::new(
        RequestId::new([0x7a; 32]),
        original.network,
        original.account_commitment,
        original.pczt().to_vec(),
    )
    .unwrap();
    let children = vec![
        LogicalManifestChild::new(0, original.request_id, original.request_digest),
        LogicalManifestChild::new(1, duplicate.request_id, duplicate.request_digest),
    ];
    let duplicate_manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0x7b; 32]),
        original.network,
        original.account_commitment,
        children,
        vec![LogicalManifestRound::new(0, 0, 2)],
        Vec::new(),
    )
    .unwrap();
    let duplicate_spend = SigningRoundRequest::round_zero(
        duplicate_manifest,
        vec![
            vault_protocol::signing_round::SigningRoundRequestChild::new(0, original),
            vault_protocol::signing_round::SigningRoundRequestChild::new(1, duplicate),
        ],
    )
    .unwrap();
    assert!(matches!(
        prepare_round_zero(
            &ordinary_context,
            policy,
            duplicate_spend,
            limits(&ordinary),
        ),
        Err(SigningRoundPrepareError::Graph)
    ));

    let dependent = fixture_root().join("testnet/base-owned-transparent-two-round");
    let account_pairing = account_export(&dependent);
    let context = SigningAccountContext::from_account_export(&account_pairing).unwrap();
    let original_first =
        SigningRoundRequest::decode(&read(dependent.join("rounds/000-request.cbor"))).unwrap();
    let original_manifest = original_first.manifest().unwrap();
    assert_eq!(original_manifest.edges().len(), 1);
    let edge = &original_manifest.edges()[0];
    let unproven_future_manifest = LogicalSigningManifest::new(
        original_manifest.operation_id(),
        original_manifest.network(),
        original_manifest.account_commitment(),
        original_manifest.children().to_vec(),
        original_manifest.rounds().to_vec(),
        vec![LogicalManifestEdge::new(
            edge.parent_ordinal(),
            edge.parent_pool(),
            edge.parent_output_index() + 1,
            edge.child_ordinal(),
            edge.child_pool(),
            edge.child_input_index(),
        )],
    )
    .unwrap();
    let unproven_future = SigningRoundRequest::round_zero(
        unproven_future_manifest,
        original_first.children().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        prepare_round_zero(&context, policy, unproven_future, limits(&dependent),),
        Err(SigningRoundPrepareError::Graph)
    ));

    let parent_request = original_first.children()[0].request();
    let parent_pczt =
        pczt::roles::redactor::Redactor::new(Pczt::parse(parent_request.pczt()).unwrap())
            .redact_transparent_with(|mut bundle| {
                bundle.redact_output(edge.parent_output_index() as usize, |mut output| {
                    output.clear_bip32_derivation();
                });
            })
            .finish();
    let external_parent = SigningRequest::new(
        parent_request.request_id,
        parent_request.network,
        parent_request.account_commitment,
        parent_pczt.serialize().unwrap(),
    )
    .unwrap();
    let mut external_children = original_manifest.children().to_vec();
    external_children[0] = LogicalManifestChild::new(
        0,
        external_parent.request_id,
        external_parent.request_digest,
    );
    let external_manifest = LogicalSigningManifest::new(
        original_manifest.operation_id(),
        original_manifest.network(),
        original_manifest.account_commitment(),
        external_children,
        original_manifest.rounds().to_vec(),
        original_manifest.edges().to_vec(),
    )
    .unwrap();
    let external_future_parent = SigningRoundRequest::round_zero(
        external_manifest,
        vec![vault_protocol::signing_round::SigningRoundRequestChild::new(0, external_parent)],
    )
    .unwrap();
    assert!(matches!(
        prepare_round_zero(&context, policy, external_future_parent, limits(&dependent),),
        Err(SigningRoundPrepareError::FutureTransparentDependencyUnproven)
    ));
    let missing_edge_manifest = LogicalSigningManifest::new(
        original_manifest.operation_id(),
        original_manifest.network(),
        original_manifest.account_commitment(),
        original_manifest.children().to_vec(),
        original_manifest.rounds().to_vec(),
        Vec::new(),
    )
    .unwrap();
    let bad_first = SigningRoundRequest::round_zero(
        missing_edge_manifest.clone(),
        original_first.children().to_vec(),
    )
    .unwrap();
    let prepared =
        prepare_round_zero(&context, policy, bad_first.clone(), limits(&dependent)).unwrap();
    let review = ReviewHash::new(*prepared.review().binding().as_bytes());
    let prefix = AcceptedPrefixDigest::new(prepared.projected_prefix_digest());
    let stored =
        SigningRoundResponse::decode(&read(dependent.join("rounds/000-response.cbor"))).unwrap();
    let rebound = SigningRoundResponse::new(
        &bad_first,
        review,
        prefix,
        into_items(clone_response_items(&stored)),
    )
    .unwrap()
    .encode()
    .unwrap();
    let verified = prepared.verify_response(&rebound).unwrap();
    let prior = Arc::new(verified.into_parts().1);
    let unchanged = prior.digest();
    let original_second =
        SigningRoundRequest::decode(&read(dependent.join("rounds/001-request.cbor"))).unwrap();
    let bad_second = SigningRoundRequest::later(
        missing_edge_manifest.operation_id(),
        missing_edge_manifest.network(),
        missing_edge_manifest.account_commitment(),
        missing_edge_manifest.digest(),
        1,
        AcceptedPrefixDigest::new(prior.digest()),
        original_second.children().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        prepare_round_continuation(
            &context,
            policy,
            bad_second,
            Arc::clone(&prior),
            limits(&dependent),
        ),
        Err(SigningRoundPrepareError::Graph)
    ));
    assert_eq!(prior.digest(), unchanged);

    let independent = fixture_root().join("testnet/base-independent-two-round");
    let first =
        SigningRoundRequest::decode(&read(independent.join("rounds/000-request.cbor"))).unwrap();
    let second =
        SigningRoundRequest::decode(&read(independent.join("rounds/001-request.cbor"))).unwrap();
    let manifest = first.manifest().unwrap();
    let one_round_manifest = LogicalSigningManifest::new(
        manifest.operation_id(),
        manifest.network(),
        manifest.account_commitment(),
        manifest.children().to_vec(),
        vec![LogicalManifestRound::new(0, 0, 2)],
        Vec::new(),
    )
    .unwrap();
    let two_member_request = SigningRoundRequest::round_zero(
        one_round_manifest,
        vec![first.children()[0].clone(), second.children()[0].clone()],
    )
    .unwrap();
    let independent_pairing = account_export(&independent);
    let independent_context =
        SigningAccountContext::from_account_export(&independent_pairing).unwrap();
    let generous = [64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64];
    let mut exact = [0; 6];
    for (index, value) in exact.iter_mut().enumerate() {
        *value = minimum_accepted_limit(
            &independent_context,
            policy,
            &two_member_request,
            generous,
            index,
        );
        assert!(*value > 1, "fixture must exercise an exact-minus-one bound");
    }
    let exact_limits = round_limits_from(exact);
    prepare_round_zero(
        &independent_context,
        policy,
        two_member_request.clone(),
        exact_limits,
    )
    .unwrap();
    for (index, value) in exact.iter().copied().enumerate() {
        let mut too_small = exact;
        too_small[index] = value - 1;
        assert!(
            matches!(
                prepare_round_zero(
                    &independent_context,
                    policy,
                    two_member_request.clone(),
                    round_limits_from(too_small),
                ),
                Err(SigningRoundPrepareError::ResourceLimit)
            ),
            "limit index {index} must reject exact-minus-one"
        );
    }
}

fn round_limits_from(values: [usize; 6]) -> SigningRoundLimits {
    SigningRoundLimits::new(
        values[0], values[1], values[2], values[3], values[4], values[5],
    )
    .unwrap()
}

fn minimum_accepted_limit(
    context: &SigningAccountContext,
    policy: SpendPolicyV2,
    request: &SigningRoundRequest,
    generous: [usize; 6],
    index: usize,
) -> usize {
    let mut low = 1usize;
    let mut high = generous[index];
    while low < high {
        let middle = low + (high - low) / 2;
        let mut candidate = generous;
        candidate[index] = middle;
        if prepare_round_zero(
            context,
            policy,
            request.clone(),
            round_limits_from(candidate),
        )
        .is_ok()
        {
            high = middle;
        } else {
            low = middle + 1;
        }
    }
    low
}

fn request_child_count(case: &Path) -> usize {
    SigningRoundRequest::decode(&read(case.join("rounds/000-request.cbor")))
        .unwrap()
        .children()
        .len()
}

struct MutableResponseItem {
    signatures: Vec<vault_protocol::ActionSignature>,
}

impl MutableResponseItem {
    fn signatures_mut(&mut self) -> &mut Vec<vault_protocol::ActionSignature> {
        &mut self.signatures
    }
}

fn clone_response_items(response: &SigningRoundResponse) -> Vec<MutableResponseItem> {
    response
        .children()
        .iter()
        .map(|item| MutableResponseItem {
            signatures: item.signatures().to_vec(),
        })
        .collect()
}

fn into_items(items: Vec<MutableResponseItem>) -> Vec<SigningRoundResponseItem> {
    items
        .into_iter()
        .map(|item| SigningRoundResponseItem::new(item.signatures))
        .collect()
}

fn review_pool_name(pool: vault_core::spend_v2::ReviewPoolV2) -> &'static str {
    match pool {
        vault_core::spend_v2::ReviewPoolV2::Transparent => "transparent",
        vault_core::spend_v2::ReviewPoolV2::Orchard => "orchard",
        vault_core::spend_v2::ReviewPoolV2::Sapling => "sapling",
        vault_core::spend_v2::ReviewPoolV2::Ironwood => "ironwood",
    }
}

type LockedPackage = (String, String, Option<String>, Option<String>);

// Cargo-generated lock syntax only. Dependency edges may gain optional native packages;
// every captured package identity/version/source/checksum must still be present.
fn locked_packages(lock: &str) -> BTreeSet<LockedPackage> {
    lock.split("[[package]]")
        .skip(1)
        .map(|section| {
            let field = |name: &str| {
                section.lines().find_map(|line| {
                    line.strip_prefix(&format!("{name} = \""))?
                        .strip_suffix('"')
                        .map(str::to_owned)
                })
            };
            (
                field("name").expect("lock package name"),
                field("version").expect("lock package version"),
                field("source"),
                field("checksum"),
            )
        })
        .collect()
}

fn capture_lock_is_subset(captured: &str, current: &str) -> bool {
    locked_packages(captured).is_subset(&locked_packages(current))
}

#[test]
fn capture_lock_allows_additions_but_rejects_package_drift() {
    let captured = "version = 4\n\n[[package]]\nname = \"signer\"\nversion = \"1.0.0\"\nsource = \"registry+test\"\nchecksum = \"frozen\"\n";
    let added =
        format!("{captured}\n[[package]]\nname = \"native-storage\"\nversion = \"2.0.0\"\n");
    assert!(capture_lock_is_subset(captured, &added));
    for changed in [
        captured.replace("1.0.0", "1.0.1"),
        captured.replace("frozen", "changed"),
        captured.replace("registry+test", "registry+other"),
        String::from("version = 4\n"),
    ] {
        assert!(!capture_lock_is_subset(captured, &changed));
    }
}

#[derive(Clone, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct DependencyVersion {
    version: String,
    checksum: String,
    source: String,
}

#[derive(Clone, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct DependencyTransition {
    name: String,
    old: DependencyVersion,
    new: DependencyVersion,
}

impl DependencyVersion {
    fn tuple(&self, name: &str) -> LockedPackage {
        (
            name.to_owned(),
            self.version.clone(),
            Some(self.source.clone()),
            Some(self.checksum.clone()),
        )
    }
}

fn dependency_transition() -> DependencyTransition {
    serde_json::from_str(include_str!("signing-round-dependency-transition.json"))
        .expect("one closed, committed dependency transition")
}

fn capture_lock_matches_transition(
    captured: &str,
    current: &str,
    transition: &DependencyTransition,
) -> bool {
    let mut captured = locked_packages(captured);
    let current = locked_packages(current);
    let old = transition.old.tuple(&transition.name);
    let new = transition.new.tuple(&transition.name);
    // The committed record is the sole exception. No retained version/source of
    // that package may disguise an incomplete or different replacement.
    if old == new
        || !captured.remove(&old)
        || captured.iter().any(|package| package.0 == transition.name)
        || !current.contains(&new)
        || current
            .iter()
            .filter(|package| package.0 == transition.name)
            .count()
            != 1
    {
        return false;
    }
    captured.is_subset(&current)
}

fn transition_test_lock(packages: &[LockedPackage]) -> String {
    let mut lock = String::from("version = 4\n");
    for (name, version, source, checksum) in packages {
        lock.push_str(&format!(
            "\n[[package]]\nname = \"{name}\"\nversion = \"{version}\"\n"
        ));
        if let Some(source) = source {
            lock.push_str(&format!("source = \"{source}\"\n"));
        }
        if let Some(checksum) = checksum {
            lock.push_str(&format!("checksum = \"{checksum}\"\n"));
        }
    }
    lock
}

#[test]
fn capture_transition_admits_only_the_committed_replacement() {
    let transition = dependency_transition();
    let old = transition.old.tuple(&transition.name);
    let new = transition.new.tuple(&transition.name);
    let captured = transition_test_lock(&[old]);
    let current = transition_test_lock(&[new]);
    assert!(capture_lock_matches_transition(
        &captured,
        &current,
        &transition
    ));
    let addition =
        format!("{current}\n[[package]]\nname = \"new-native-package\"\nversion = \"1.0.0\"\n");
    assert!(capture_lock_matches_transition(
        &captured,
        &addition,
        &transition
    ));
}

#[test]
fn capture_transition_rejects_an_absent_replacement_or_retained_old_tuple() {
    let transition = dependency_transition();
    let old = transition.old.tuple(&transition.name);
    let new = transition.new.tuple(&transition.name);
    let captured = transition_test_lock(std::slice::from_ref(&old));
    for current in [
        transition_test_lock(&[]),
        transition_test_lock(std::slice::from_ref(&old)),
        transition_test_lock(&[old, new]),
    ] {
        assert!(!capture_lock_matches_transition(
            &captured,
            &current,
            &transition
        ));
    }
}

#[test]
fn capture_transition_rejects_every_unrecorded_tuple_field_difference() {
    let transition = dependency_transition();
    let old = transition.old.tuple(&transition.name);
    let new = transition.new.tuple(&transition.name);
    for change in 0..4 {
        let mut changed = new.clone();
        match change {
            0 => changed.0.push_str("-changed"),
            1 => changed.1.push_str("-changed"),
            2 => changed.2 = Some(String::from("registry+other")),
            3 => changed.3 = Some(String::from("different-checksum")),
            _ => unreachable!(),
        }
        assert!(!capture_lock_matches_transition(
            &transition_test_lock(std::slice::from_ref(&old)),
            &transition_test_lock(&[changed]),
            &transition
        ));
        let mut changed = old.clone();
        match change {
            0 => changed.0.push_str("-changed"),
            1 => changed.1.push_str("-changed"),
            2 => changed.2 = Some(String::from("registry+other")),
            3 => changed.3 = Some(String::from("different-checksum")),
            _ => unreachable!(),
        }
        assert!(!capture_lock_matches_transition(
            &transition_test_lock(&[changed]),
            &transition_test_lock(std::slice::from_ref(&new)),
            &transition
        ));
    }
}

#[test]
fn capture_transition_rejects_missing_or_drifted_unrelated_packages() {
    let transition = dependency_transition();
    let old = transition.old.tuple(&transition.name);
    let new = transition.new.tuple(&transition.name);
    let other = (
        String::from("other"),
        String::from("1.0.0"),
        Some(String::from("registry+test")),
        Some(String::from("frozen")),
    );
    let captured = transition_test_lock(&[old, other.clone()]);
    assert!(!capture_lock_matches_transition(
        &captured,
        &transition_test_lock(std::slice::from_ref(&new)),
        &transition
    ));
    for field in 0..3 {
        let mut changed = other.clone();
        match field {
            0 => changed.1.push_str("-changed"),
            1 => changed.2 = Some(String::from("registry+other")),
            2 => changed.3 = Some(String::from("different-checksum")),
            _ => unreachable!(),
        }
        assert!(!capture_lock_matches_transition(
            &captured,
            &transition_test_lock(&[new.clone(), changed]),
            &transition
        ));
    }
}

#[test]
fn capture_transition_rejects_extra_versions_sources_and_unbound_records() {
    let transition = dependency_transition();
    let old = transition.old.tuple(&transition.name);
    let new = transition.new.tuple(&transition.name);
    let captured = transition_test_lock(std::slice::from_ref(&old));
    for field in 0..3 {
        let mut extra = old.clone();
        match field {
            0 => extra.1.push_str("-changed"),
            1 => extra.2 = Some(String::from("registry+other")),
            2 => extra.3 = Some(String::from("different-checksum")),
            _ => unreachable!(),
        }
        assert!(!capture_lock_matches_transition(
            &captured,
            &transition_test_lock(&[new.clone(), extra]),
            &transition
        ));
    }
    assert!(!capture_lock_matches_transition(
        &transition_test_lock(&[]),
        &transition_test_lock(std::slice::from_ref(&new)),
        &transition
    ));
    let mut no_change = transition.clone();
    no_change.new = transition.old.clone();
    assert!(!capture_lock_matches_transition(
        &captured, &captured, &no_change
    ));
}

#[test]
fn capture_transition_record_has_one_closed_shape() {
    let record = include_str!("signing-round-dependency-transition.json");
    let value: Value = serde_json::from_str(record).unwrap();
    assert!(serde_json::from_value::<DependencyTransition>(value.clone()).is_ok());
    assert!(
        serde_json::from_value::<DependencyTransition>(Value::Array(vec![value.clone()])).is_err()
    );
    let mut extra = value;
    extra["additionalTransition"] = Value::Bool(true);
    assert!(serde_json::from_value::<DependencyTransition>(extra).is_err());
}

fn verify_inventory() {
    let root = fixture_root();
    let all_paths = collect_relative_files(&root);
    assert_eq!(all_paths.len(), 110);

    let sums = String::from_utf8(read(root.join("SHA256SUMS"))).unwrap();
    let lines = sums.lines().collect::<Vec<_>>();
    assert_eq!(lines.len(), 109);
    let mut listed = Vec::with_capacity(lines.len());
    for line in lines {
        let (expected, relative) = line.split_once("  ").unwrap();
        assert_ne!(relative, "SHA256SUMS");
        assert_eq!(expected, hex(&Sha256::digest(read(root.join(relative)))));
        listed.push(relative.to_owned());
    }
    assert!(listed.windows(2).all(|pair| pair[0] < pair[1]));
    assert_eq!(listed.iter().collect::<BTreeSet<_>>().len(), 109);
    let expected_listed = all_paths
        .iter()
        .filter(|path| path.as_str() != "SHA256SUMS")
        .cloned()
        .collect::<Vec<_>>();
    assert_eq!(listed, expected_listed);

    let provenance: Value = serde_json::from_slice(&read(root.join("provenance.json"))).unwrap();
    assert_eq!(
        provenance["schema"].as_str(),
        Some("vizor-signing-round-fixture-provenance-v1")
    );
    assert_eq!(
        provenance["acceptedBase"].as_str(),
        Some("956640a41cfa77546016b569ee3a04a9f521c3c0")
    );
    assert_eq!(
        provenance["captureHeadBeforeCases"],
        provenance["captureHeadAfterCasesBeforeProvenancePublication"]
    );
    let workspace = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    // Bind frozen captures to their actual generating lockfile. Later native
    // storage dependencies must neither rewrite historical provenance nor
    // invalidate unchanged reference PCZT/signature interoperability tests.
    assert_eq!(
        provenance["cargoLockSha256"],
        hex(&Sha256::digest(read(
            root.parent().unwrap().join("signing-round-capture.lock")
        )))
    );
    assert!(
        capture_lock_matches_transition(
            &String::from_utf8(read(
                root.parent().unwrap().join("signing-round-capture.lock")
            ))
            .unwrap(),
            &String::from_utf8(read(workspace.join("Cargo.lock"))).unwrap(),
            &dependency_transition(),
        ),
        "captured package drift outside the exact committed replacement"
    );
    let publication: Value = serde_json::from_slice(&read(
        workspace.join("fixtures/protocol-v1-publication.json"),
    ))
    .unwrap();
    let published = publication["installedFiles"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| {
            entry["path"] == "crates/vault-core/tests/fixtures/signing-round-v1/provenance.json"
        })
        .unwrap();
    assert_eq!(
        published["sha256"],
        hex(&Sha256::digest(read(root.join("provenance.json"))))
    );
    assert_eq!(
        provenance["sourceClosureBinding"]["kind"].as_str(),
        Some("domain-and-length-delimited-four-source-closure-v1")
    );
    assert_eq!(
        provenance["sourceClosureBinding"]["sha256"],
        provenance["sourceClosureDigest"]
    );
    assert_eq!(
        provenance["intendedReleaseCommand"].as_str(),
        Some(
            "cargo run --locked --offline -p vault-test-host --bin generate_signing_round_verification_fixture"
        )
    );
    let invocation = provenance["actualInvocation"].as_array().unwrap();
    assert_eq!(invocation.len(), 3);
    assert_eq!(
        Path::new(invocation[0].as_str().unwrap())
            .file_name()
            .unwrap(),
        "generate_protocol_v1_fixtures"
    );
    assert!(Path::new(invocation[1].as_str().unwrap()).is_absolute());
    assert!(Path::new(invocation[2].as_str().unwrap()).is_absolute());
    let expected_cases = [
        "testnet/base-ordinary-ironwood",
        "mainnet/base-ordinary-ironwood",
        "testnet/base-independent-two-round",
        "mainnet/base-independent-two-round",
        "testnet/base-owned-transparent-two-round",
        "mainnet/base-owned-transparent-two-round",
        "testnet/nfkd-hidden-owned-transparent-two-round",
        "mainnet/nfkd-hidden-owned-transparent-two-round",
    ];
    assert_eq!(
        provenance["cases"].as_array().unwrap(),
        &expected_cases.map(Value::from)
    );
    assert_eq!(provenance["limits"]["members"], 64);
    assert_eq!(provenance["limits"]["facts"], 4096);
    assert_eq!(provenance["limits"]["signatures"], 64);
    assert_eq!(provenance["limits"]["prefixBytes"], 8 * 1024 * 1024);
    assert_eq!(provenance["limits"]["reviewBytes"], 8 * 1024 * 1024);
    assert_eq!(provenance["limits"]["responseItems"], 64);

    let rules = provenance["comparisonRules"].as_array().unwrap();
    assert_eq!(rules.len(), 13);
    let rule_pairs = rules
        .iter()
        .map(|rule| {
            (
                rule["artifact"].as_str().unwrap(),
                rule["class"].as_str().unwrap(),
            )
        })
        .collect::<BTreeSet<_>>();
    for required in [
        ("account-export.cbor", "exact_bytes"),
        ("manifest.cbor", "exact_bytes"),
        ("manifest.cbor", "randomized_bound_and_verified"),
        ("members/*-original.pczt", "randomized_bound_and_verified"),
        ("members/*-signer.pczt", "randomized_bound_and_verified"),
        ("rounds/*-request.cbor", "randomized_bound_and_verified"),
        ("rounds/*-response.cbor", "randomized_bound_and_verified"),
        ("rounds/*-review.json", "randomized_bound_and_verified"),
        ("rounds/*-projection.json", "randomized_bound_and_verified"),
        ("case.json", "exact_bytes"),
        ("case.json", "randomized_bound_and_verified"),
        ("provenance.json", "randomized_bound_and_verified"),
        ("SHA256SUMS", "randomized_bound_and_verified"),
    ] {
        assert!(rule_pairs.contains(&required));
    }

    let source_manifest = provenance["sourceManifest"].as_array().unwrap();
    let expected_sources = [
        "crates/vault-test-host/src/lib.rs",
        "crates/vault-test-host/src/signing_round_verification_fixture.rs",
        "crates/vault-test-host/src/bin/generate_signing_round_verification_fixture.rs",
        "crates/vault-test-host/tests/signing_round_verification_fixture.rs",
    ];
    assert_eq!(source_manifest.len(), expected_sources.len());
    let mut closure = Sha256::new();
    closure.update(b"vizor-signing-round-source-closure/v1\0");
    for (record, path) in source_manifest.iter().zip(expected_sources) {
        let bytes = read(workspace.join(path));
        let digest = Sha256::digest(&bytes);
        assert_eq!(record["path"], path);
        assert_eq!(record["mode"], 420);
        assert_eq!(record["bytes"], bytes.len());
        assert_eq!(record["sha256"], hex(&digest));
        closure.update((path.len() as u64).to_be_bytes());
        closure.update(path.as_bytes());
        closure.update(420u32.to_be_bytes());
        closure.update((bytes.len() as u64).to_be_bytes());
        closure.update(digest);
    }
    assert_eq!(provenance["sourceClosureDigest"], hex(&closure.finalize()));

    let descriptors = provenance["files"].as_array().unwrap();
    assert_eq!(descriptors.len(), 108);
    let expected_descriptors = all_paths
        .iter()
        .filter(|path| path.as_str() != "SHA256SUMS" && path.as_str() != "provenance.json")
        .cloned()
        .collect::<Vec<_>>();
    let descriptor_paths = descriptors
        .iter()
        .map(|descriptor| descriptor["path"].as_str().unwrap().to_owned())
        .collect::<Vec<_>>();
    assert_eq!(descriptor_paths, expected_descriptors);
    for descriptor in descriptors {
        let relative = descriptor["path"].as_str().unwrap();
        let bytes = read(root.join(relative));
        assert_eq!(descriptor["bytes"], bytes.len());
        assert_eq!(descriptor["sha256"], hex(&Sha256::digest(&bytes)));
        let expected_class = if relative.ends_with("account-export.cbor") {
            "exact_bytes"
        } else {
            "randomized_bound_and_verified"
        };
        assert_eq!(descriptor["comparison"], expected_class);
    }
}

fn collect_relative_files(root: &Path) -> Vec<String> {
    fn visit(root: &Path, path: &Path, files: &mut Vec<String>) {
        for entry in fs::read_dir(path).unwrap() {
            let entry = entry.unwrap();
            if entry.file_type().unwrap().is_dir() {
                visit(root, &entry.path(), files);
            } else {
                files.push(
                    entry
                        .path()
                        .strip_prefix(root)
                        .unwrap()
                        .to_string_lossy()
                        .into_owned(),
                );
            }
        }
    }
    let mut files = Vec::new();
    visit(root, root, &mut files);
    files.sort();
    files
}

fn decode_hex_32(value: &str) -> [u8; 32] {
    let mut out = [0; 32];
    for (index, slot) in out.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).unwrap();
    }
    out
}

fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut result = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        result.push(DIGITS[(byte >> 4) as usize] as char);
        result.push(DIGITS[(byte & 0x0f) as usize] as char);
    }
    result
}

fn to_high_s(mut signature: [u8; 64]) -> [u8; 64] {
    const ORDER: [u8; 32] = [
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xfe, 0xba, 0xae, 0xdc, 0xe6, 0xaf, 0x48, 0xa0, 0x3b, 0xbf, 0xd2, 0x5e, 0x8c, 0xd0, 0x36,
        0x41, 0x41,
    ];
    let mut high = [0u8; 32];
    let mut borrow = 0u16;
    for index in (0..32).rev() {
        let minuend = u16::from(ORDER[index]);
        let subtrahend = u16::from(signature[32 + index]) + borrow;
        if minuend >= subtrahend {
            high[index] = (minuend - subtrahend) as u8;
            borrow = 0;
        } else {
            high[index] = (minuend + 256 - subtrahend) as u8;
            borrow = 1;
        }
    }
    assert_eq!(borrow, 0);
    signature[32..].copy_from_slice(&high);
    signature
}
