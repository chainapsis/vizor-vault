#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;
#[path = "../../test-support/domain_vector.rs"]
mod domain_vector;
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
};

use pczt::Pczt;
use secp256k1::{Message as SecpMessage, PublicKey, SecretKey};
use serde_json::Value;
use sha2::{Digest as _, Sha256};
use vault_core::{
    NetworkId,
    signing_account::SigningAccountContext,
    signing_round_verification::{
        SigningRoundLimits, SigningRoundPrepareError, SigningRoundVerificationError,
        prepare_request,
    },
    spend::SpendPolicy,
};
#[cfg(feature = "test-authorization")]
use vault_protocol::UrFragmentEncoder;
use vault_protocol::{
    AccountExport, Message, RequestId, ReviewHash, SigningRequest, UrMessageType,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};
#[cfg(feature = "test-authorization")]
use vault_store::signing_round_capacity_fixture::{
    SigningRoundCapacityShape, signing_round_capacity_fixture,
};

#[path = "../../vault-protocol/tests/support/retained_response_facts.rs"]
mod retained_response_facts;
#[path = "../../vault-protocol/tests/support/retained_round_facts.rs"]
mod retained_round_facts;

// Retained signatures authenticate unchanged transaction effects. The new
// Hreq/Hreview headers are built from the current verifier, never old authority.
fn captured_response(
    body: &[u8],
    request: &SigningRoundRequest,
    review: ReviewHash,
) -> SigningRoundResponse {
    let facts = retained_response_facts::structural_response(body, request);
    assert!(facts.sapling_proof_keys().is_empty());
    SigningRoundResponse::new(request, review, facts.children().to_vec()).unwrap()
}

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
    // Retiring map entries 5/9 (35 bytes each) and 6 (2 bytes for
    // index zero) removes exactly 72 bytes from these public shapes.
    for (shape, canonical_bytes, fragments) in [
        (SigningRoundCapacityShape::LowIndices, 6_810, 12),
        (SigningRoundCapacityShape::HighIndices, 6_906, 12),
        (SigningRoundCapacityShape::WiderIndices, 7_194, 12),
        (SigningRoundCapacityShape::MaximumResponse, 57_570, 96),
    ] {
        let fixture = signing_round_capacity_fixture(shape);
        assert_eq!(
            fixture.response.encode_sensitive().unwrap().len(),
            canonical_bytes
        );
        assert_eq!(
            UrFragmentEncoder::for_signing_round_response(
                &fixture.response,
                vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES
            )
            .unwrap()
            .fragment_count(),
            fragments
        );
    }
}

fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1")
}

fn read(path: impl AsRef<Path>) -> Vec<u8> {
    fs::read(path).expect("accepted signing-round fixture")
}

fn account_export(case: &Path) -> AccountExport {
    let Message::AccountExport(export) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &current_account::encoded(&read(case.join("account-export.cbor"))),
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
        limits["reviewBytes"].as_u64().unwrap() as usize,
        limits["responseItems"].as_u64().unwrap() as usize,
    )
    .unwrap()
}

struct CaseResult {
    request_digests: Vec<[u8; 32]>,
    round_requests: Vec<SigningRoundRequest>,
}

struct ProjectedCase {
    context: SigningAccountContext,
    requests: Vec<SigningRoundRequest>,
    responses: Vec<Vec<u8>>,
}

fn load_case(case_name: &str) -> ProjectedCase {
    let case = fixture_root().join(case_name);
    let account = account_export(&case);
    let context = SigningAccountContext::from_account_export(&account).unwrap();
    let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
    let count = metadata["roundCount"].as_u64().unwrap() as usize;
    let mut requests = Vec::new();
    let mut responses = Vec::new();
    for index in 0..count {
        let body = read(case.join(format!("rounds/{index:03}-request.cbor")));
        assert!(SigningRoundRequest::decode(&body).is_err());
        let id: [u8; 32] = Sha256::digest(&body).into();
        let request = retained_round_facts::request(&body, id);
        let prepared = prepare_request(
            &context,
            SpendPolicy::provisional(account.network),
            request.clone(),
            limits(&case),
        )
        .unwrap();
        let frozen = read(case.join(format!("rounds/{index:03}-response.cbor")));
        assert!(SigningRoundResponse::decode(&frozen).is_err());
        let response = captured_response(
            &frozen,
            &request,
            ReviewHash::new(*prepared.review().binding().as_bytes()),
        )
        .encode()
        .unwrap();
        prepared.verify_response(&response).unwrap();
        requests.push(request);
        responses.push(response);
    }
    ProjectedCase {
        context,
        requests,
        responses,
    }
}

fn verify_case(case_name: &str) -> CaseResult {
    let case = fixture_root().join(case_name);
    let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
    let projected = load_case(case_name);
    let context = projected.context;
    let policy = SpendPolicy::provisional(context.account_export().network);
    let limits = limits(&case);
    let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
    let mut request_digests = Vec::with_capacity(round_count);
    let mut round_requests = Vec::with_capacity(round_count);
    let mut member_hashes = Vec::with_capacity(round_count);

    for round in 0..round_count {
        let request = projected.requests[round].clone();
        let response = &projected.responses[round];
        let review_facts: Value =
            serde_json::from_slice(&read(case.join(format!("rounds/{round:03}-review.json"))))
                .unwrap();
        let prepared = prepare_request(&context, policy, request.clone(), limits).unwrap();
        let projected = prepared
            .response_projection(vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES)
            .unwrap();
        assert_eq!(
            prepared.review().fee_zat(),
            review_facts["feeZat"].as_u64().unwrap()
        );
        assert_eq!(
            prepared.review().total_leaving_zat(),
            prepared
                .member_reviews()
                .map(|(_, r)| r.payment().unwrap().external_debit_zat)
                .sum::<u64>()
        );
        let expected_members = review_facts["members"].as_array().unwrap();
        assert_eq!(prepared.member_reviews().len(), expected_members.len());
        for (local, ((ordinal, member), expected)) in prepared
            .member_reviews()
            .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
            .zip(expected_members)
            .enumerate()
        {
            assert_eq!(ordinal, local as u32);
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
        assert_eq!(projected.canonical_bytes(), response.len());
        assert_eq!(
            projected.fragment_count(),
            vault_protocol::UrFragmentEncoder::for_signing_round_response(
                &SigningRoundResponse::decode(response).unwrap(),
                vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES
            )
            .unwrap()
            .fragment_count()
        );
        assert!(projected.fragment_count() <= 12);
        let hashes = prepared
            .member_review_hashes()
            .map(|(_, hash)| hex(hash.as_bytes()))
            .collect::<Vec<_>>();
        assert_eq!(hashes.len(), expected_members.len());
        member_hashes.push(hashes);
        let verified = prepared.verify_response(response).unwrap();
        assert_eq!(verified.response().round_digest(), request.round_digest());
        request_digests.push(*request.round_digest().as_bytes());
        round_requests.push(request);
    }
    // The original review still pins effects and coordinates. Pin the new
    // domain's hashes in request order, grouped by independent request.
    domain_vector::assert_vector(
        &format!("member-reviews-{}.json", case_name.replace('/', "-")),
        &serde_json::to_vec_pretty(&member_hashes).unwrap(),
    );
    CaseResult {
        request_digests,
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
        let projected = load_case(case_name);
        let context = projected.context;
        let policy = SpendPolicy::provisional(context.account_export().network);
        let limits = limits(&case);
        let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
        let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
        for round in 0..round_count {
            let request = projected.requests[round].clone();
            let response_bytes = &projected.responses[round];
            let response = SigningRoundResponse::decode(response_bytes).unwrap();
            let prepared = prepare_request(&context, policy, request.clone(), limits).unwrap();
            let actual = prepared.member_review_hashes().collect::<Vec<_>>();
            let expected_ordinals = request
                .children()
                .iter()
                .map(|child| child.ordinal())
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
                )
                .unwrap();
            prepared.verify_response(response_bytes).unwrap();
        }
    }
}

#[test]
fn captured_requests_verify_independently_in_reverse_order_without_previous_response() {
    for case in CASES.into_iter().filter(|case| case.contains("two-round")) {
        let result = verify_case(case);
        assert_eq!(result.request_digests.len(), 2);
        assert_ne!(result.request_digests[0], result.request_digests[1]);
        let projected = load_case(case);
        for index in (0..2).rev() {
            let request = result.round_requests[index].clone();
            let prepared = prepare_request(
                &projected.context,
                SpendPolicy::provisional(request.network()),
                request,
                limits(&fixture_root().join(case)),
            )
            .unwrap();
            prepared
                .verify_response(&projected.responses[index])
                .unwrap();
        }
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
            retained_round_facts::request(&read(case.join("rounds/000-request.cbor")), [0x91; 32]);
        assert_eq!(request.account_commitment(), pairing.account_commitment);
        assert_eq!(
            request
                .children()
                .iter()
                .map(|c| c.ordinal())
                .collect::<Vec<_>>(),
            (0..request.children().len() as u32).collect::<Vec<_>>()
        );
        assert!(!request.children().is_empty());
        assert!(SigningAccountContext::from_account_export(&pairing).is_ok());
        let projected = load_case(case_name);
        let request = projected.requests[0].clone();
        let prepared = prepare_request(
            &projected.context,
            SpendPolicy::provisional(pairing.network),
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
    let projected = load_case("testnet/base-independent-two-round");
    let context = projected.context;
    let first = projected.requests[0].clone();
    let second = projected.requests[1].clone();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x92; 32]),
        first.network(),
        first.account_commitment(),
        vec![
            SigningRoundRequestChild::new(0, first.children()[0].request().clone()),
            SigningRoundRequestChild::new(1, second.children()[0].request().clone()),
        ],
    )
    .unwrap();
    let prepare = || {
        prepare_request(
            &context,
            SpendPolicy::provisional(context.account_export().network),
            request.clone(),
            limits(&case),
        )
        .unwrap()
    };
    let prepared = prepare();
    let aggregate = ReviewHash::new(*prepared.review().binding().as_bytes());
    let children = (0..2)
        .map(|round| {
            let original_response =
                SigningRoundResponse::decode(&projected.responses[round]).unwrap();
            SigningRoundResponseItem::new(original_response.children()[0].signatures().to_vec())
        })
        .collect::<Vec<_>>();
    let normal = SigningRoundResponse::new(&request, aggregate, children.clone())
        .unwrap()
        .encode()
        .unwrap();
    prepared.verify_response(&normal).unwrap();
    assert!(SigningRoundResponse::new(&request, aggregate, children[..1].to_vec()).is_err());
    let mut extra = children.clone();
    extra.push(children[0].clone());
    assert!(SigningRoundResponse::new(&request, aggregate, extra).is_err());
    let mut reversed = children;
    reversed.swap(0, 1);
    let reversed = SigningRoundResponse::new(&request, aggregate, reversed)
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
    let projected = load_case("testnet/base-ordinary-ironwood");
    let context = projected.context;
    let request = projected.requests[0].clone();
    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let expected_review = ReviewHash::new(*prepared.review().binding().as_bytes());
    let response = SigningRoundResponse::decode(&projected.responses[0]).unwrap();
    let mut wrong_pool_items = clone_response_items(&response);
    wrong_pool_items[0].signatures_mut()[0].pool = vault_protocol::PoolId::Orchard;
    let wrong_pool =
        SigningRoundResponse::new(&request, expected_review, into_items(wrong_pool_items))
            .unwrap()
            .encode()
            .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_pool),
        Err(SigningRoundVerificationError::Coordinates)
    ));
    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let other = SigningRoundRequest::new(
        LogicalOperationId::new([0x93; 32]),
        request.network(),
        request.account_commitment(),
        request.children().to_vec(),
    )
    .unwrap();
    let wrong_request = SigningRoundResponse::new(
        &other,
        expected_review,
        into_items(clone_response_items(&response)),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_request),
        Err(SigningRoundVerificationError::Binding)
    ));
    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].signature[0] ^= 1;
    let mutated = SigningRoundResponse::new(&request, expected_review, into_items(items))
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        prepared.verify_response(&mutated),
        Err(SigningRoundVerificationError::Signature)
    ));

    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].action_index ^= 1;
    let wrong_coordinate = SigningRoundResponse::new(&request, expected_review, into_items(items))
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_coordinate),
        Err(SigningRoundVerificationError::Coordinates)
    ));

    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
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
    let extra_coordinate = SigningRoundResponse::new(&request, expected_review, into_items(items))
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
        SigningRoundResponse::new(&request, expected_review, into_items(items),),
        Err(vault_protocol::Error::DuplicateActionSignature { .. })
    ));

    let mut items = clone_response_items(&response);
    items[0].signatures_mut().push(extra);
    items[0]
        .signatures_mut()
        .sort_by_key(|signature| signature.action_index);
    items[0].signatures_mut().reverse();
    assert!(matches!(
        SigningRoundResponse::new(&request, expected_review, into_items(items),),
        Err(vault_protocol::Error::NonCanonicalActionOrder)
    ));

    let mut items = clone_response_items(&response);
    items[0].signatures_mut().clear();
    let missing = SigningRoundResponse::new(&request, expected_review, into_items(items));
    assert!(matches!(
        missing,
        Err(vault_protocol::Error::ActionSignatureCount(0))
    ));

    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let wrong_binding = SigningRoundResponse::new(
        &request,
        ReviewHash::new([0x44; 32]),
        into_items(clone_response_items(&response)),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_binding),
        Err(SigningRoundVerificationError::Binding)
    ));

    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let other =
        SigningRoundResponse::decode(&load_case("testnet/base-independent-two-round").responses[1])
            .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].signature = other.children()[0].signatures()[0].signature.clone();
    let wrong_sighash_signature =
        SigningRoundResponse::new(&request, expected_review, into_items(items))
            .unwrap()
            .encode()
            .unwrap();
    assert!(matches!(
        prepared.verify_response(&wrong_sighash_signature),
        Err(SigningRoundVerificationError::Signature)
    ));

    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let foreign_key_and_sighash = SigningRoundResponse::decode(
        &load_case("testnet/nfkd-hidden-owned-transparent-two-round").responses[0],
    )
    .unwrap();
    let mut items = clone_response_items(&response);
    items[0].signatures_mut()[0].signature = foreign_key_and_sighash.children()[0].signatures()[0]
        .signature
        .clone();
    let foreign_key_and_sighash_signature =
        SigningRoundResponse::new(&request, expected_review, into_items(items))
            .unwrap()
            .encode()
            .unwrap();
    assert!(matches!(
        prepared.verify_response(&foreign_key_and_sighash_signature),
        Err(SigningRoundVerificationError::Signature)
    ));

    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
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
    let projected_transparent = load_case("testnet/base-owned-transparent-two-round");
    let transparent_context = projected_transparent.context;
    let policy = SpendPolicy::provisional(NetworkId::Testnet);
    let second_request = projected_transparent.requests[1].clone();
    let second = prepare_request(
        &transparent_context,
        policy,
        second_request.clone(),
        limits(&transparent),
    )
    .unwrap();
    let review = ReviewHash::new(*second.review().binding().as_bytes());
    let stored = SigningRoundResponse::decode(&projected_transparent.responses[1]).unwrap();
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
    transparent_signature.signature = foreign_signature.into();
    let wrong_key = SigningRoundResponse::new(&second_request, review, into_items(items))
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        second.verify_response(&wrong_key),
        Err(SigningRoundVerificationError::Signature)
    ));

    let second = prepare_request(
        &transparent_context,
        policy,
        second_request.clone(),
        limits(&transparent),
    )
    .unwrap();
    let mut items = clone_response_items(&stored);
    let transparent_signature = items[0]
        .signatures_mut()
        .iter_mut()
        .find(|signature| signature.pool == vault_protocol::PoolId::Transparent)
        .unwrap();
    transparent_signature.signature = to_high_s(transparent_signature.compact().unwrap()).into();
    let high_s = SigningRoundResponse::new(&second_request, review, into_items(items))
        .unwrap()
        .encode()
        .unwrap();
    assert!(matches!(
        second.verify_response(&high_s),
        Err(SigningRoundVerificationError::Signature)
    ));
}

#[test]
fn current_graph_and_limit_mutations_reach_the_intended_verification_layer() {
    let ordinary = load_case("testnet/base-ordinary-ironwood");
    let original = ordinary.requests[0].children()[0].request().clone();
    let duplicate = SigningRequest::new(
        RequestId::new([0x7a; 32]),
        original.network,
        original.account_commitment,
        original.pczt().to_vec(),
    )
    .unwrap();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x7b; 32]),
        original.network,
        original.account_commitment,
        vec![
            SigningRoundRequestChild::new(0, original),
            SigningRoundRequestChild::new(1, duplicate),
        ],
    )
    .unwrap();
    let policy = SpendPolicy::provisional(NetworkId::Testnet);
    assert!(matches!(
        prepare_request(
            &ordinary.context,
            policy,
            request,
            limits(&fixture_root().join("testnet/base-ordinary-ironwood"))
        ),
        Err(SigningRoundPrepareError::Graph)
    ));

    let case = fixture_root().join("testnet/base-owned-transparent-two-round");
    let dependent = load_case("testnet/base-owned-transparent-two-round");
    let children = dependent
        .requests
        .iter()
        .enumerate()
        .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r.children()[0].request().clone()))
        .collect();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x7c; 32]),
        dependent.requests[0].network(),
        dependent.requests[0].account_commitment(),
        children,
    )
    .unwrap();
    let valid =
        prepare_request(&dependent.context, policy, request.clone(), limits(&case)).unwrap();
    assert_eq!(valid.review().verified_intermediates().len(), 1);
    let reversed = request
        .children()
        .iter()
        .rev()
        .enumerate()
        .map(|(i, c)| SigningRoundRequestChild::new(i as u32, c.request().clone()))
        .collect();
    let reversed = SigningRoundRequest::new(
        request.operation_id(),
        request.network(),
        request.account_commitment(),
        reversed,
    )
    .unwrap();
    assert!(matches!(
        prepare_request(&dependent.context, policy, reversed, limits(&case)),
        Err(SigningRoundPrepareError::Graph)
    ));
    let parent = request.children()[0].request();
    let child = Pczt::parse(request.children()[1].request().pczt()).unwrap();
    let output = *child.transparent().inputs()[0].prevout_index() as usize;
    let redacted = pczt::roles::redactor::Redactor::new(Pczt::parse(parent.pczt()).unwrap())
        .redact_transparent_with(|mut bundle| {
            bundle.redact_output(output, |mut output| {
                output.clear_bip32_derivation();
            });
        })
        .finish()
        .serialize()
        .unwrap();
    let changed = SigningRequest::new(
        parent.request_id,
        parent.network,
        parent.account_commitment,
        redacted,
    )
    .unwrap();
    let changed = SigningRoundRequest::new(
        request.operation_id(),
        request.network(),
        request.account_commitment(),
        vec![
            SigningRoundRequestChild::new(0, changed),
            request.children()[1].clone(),
        ],
    )
    .unwrap();
    // The child independently proves account ownership of the exact script.
    // Removing the parent's host derivation does not invalidate that current
    // edge; the former future-prefix ownership requirement has been retired.
    let changed = prepare_request(&dependent.context, policy, changed, limits(&case)).unwrap();
    assert_eq!(
        changed.review().verified_intermediates(),
        valid.review().verified_intermediates()
    );
    assert_ne!(changed.review().binding(), valid.review().binding());

    let independent = load_case("testnet/base-independent-two-round");
    let requests = &independent.requests;
    let two = SigningRoundRequest::new(
        LogicalOperationId::new([0x7d; 32]),
        requests[0].network(),
        requests[0].account_commitment(),
        requests
            .iter()
            .enumerate()
            .map(|(i, r)| {
                SigningRoundRequestChild::new(i as u32, r.children()[0].request().clone())
            })
            .collect(),
    )
    .unwrap();
    let generous = [64, 4096, 96, 8 * 1024 * 1024, 64];
    let mut exact = [0; 5];
    for (index, value) in exact.iter_mut().enumerate() {
        *value = minimum_accepted_limit(&independent.context, policy, &two, generous, index);
        assert!(*value > 1);
    }
    prepare_request(
        &independent.context,
        policy,
        two.clone(),
        round_limits_from(exact),
    )
    .unwrap();
    for (index, value) in exact.iter().copied().enumerate() {
        let mut small = exact;
        small[index] = value - 1;
        assert!(
            matches!(
                prepare_request(
                    &independent.context,
                    policy,
                    two.clone(),
                    round_limits_from(small)
                ),
                Err(SigningRoundPrepareError::ResourceLimit)
            ),
            "limit index {index}"
        );
    }
}

fn round_limits_from(values: [usize; 5]) -> SigningRoundLimits {
    SigningRoundLimits::new(values[0], values[1], values[2], values[3], values[4]).unwrap()
}

fn minimum_accepted_limit(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: &SigningRoundRequest,
    generous: [usize; 5],
    index: usize,
) -> usize {
    let mut low = 1usize;
    let mut high = generous[index];
    while low < high {
        let middle = low + (high - low) / 2;
        let mut candidate = generous;
        candidate[index] = middle;
        match prepare_request(
            context,
            policy,
            request.clone(),
            round_limits_from(candidate),
        ) {
            Ok(_) => high = middle,
            Err(SigningRoundPrepareError::ResourceLimit) => low = middle + 1,
            Err(error) => panic!("unexpected limit classification: {error:?}"),
        }
    }
    low
}

fn request_child_count(case: &Path) -> usize {
    retained_round_facts::request(&read(case.join("rounds/000-request.cbor")), [0x94; 32])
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

fn review_pool_name(pool: vault_core::spend::ReviewPool) -> &'static str {
    match pool {
        vault_core::spend::ReviewPool::Transparent => "transparent",
        vault_core::spend::ReviewPool::Orchard => "orchard",
        vault_core::spend::ReviewPool::Sapling => "sapling",
        vault_core::spend::ReviewPool::Ironwood => "ironwood",
        vault_core::spend::ReviewPool::QuantumSafe => "quantum_safe",
    }
}

fn verify_inventory() {
    let root = fixture_root();
    let all_paths = collect_relative_files(&root);
    assert_eq!(all_paths.len(), 109);

    let sums = String::from_utf8(read(root.join("SHA256SUMS"))).unwrap();
    let lines = sums.lines().collect::<Vec<_>>();
    assert_eq!(lines.len(), 108);
    let mut listed = Vec::with_capacity(lines.len());
    for line in lines {
        let (expected, relative) = line.split_once("  ").unwrap();
        assert_ne!(relative, "SHA256SUMS");
        assert_eq!(expected, hex(&Sha256::digest(read(root.join(relative)))));
        listed.push(relative.to_owned());
    }
    assert!(listed.windows(2).all(|pair| pair[0] < pair[1]));
    assert_eq!(listed.iter().collect::<BTreeSet<_>>().len(), 108);
    let expected_listed = all_paths
        .iter()
        .filter(|path| path.as_str() != "SHA256SUMS")
        .cloned()
        .collect::<Vec<_>>();
    assert_eq!(listed, expected_listed);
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
