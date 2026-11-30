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

#[path = "support/current_account.rs"]
mod current_account;

#[path = "../../test-support/current_signing_round_bindings.rs"]
mod current_round_bindings;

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

struct ProjectedCase {
    context: SigningAccountContext,
    requests: Vec<SigningRoundRequest>,
    responses: Vec<Vec<u8>>,
}

fn public_fixture_seed(case_name: &str) -> Vec<u8> {
    if case_name.contains("nfkd-hidden") {
        decode_hex_seed(concat!(
            "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
            "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
        ))
    } else {
        vec![
            0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93,
            0x24, 0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f,
            0xc4, 0x9a, 0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d,
            0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e,
            0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
        ]
    }
}

fn project_case(case_name: &str) -> ProjectedCase {
    let case = fixture_root().join(case_name);
    let frozen_account = account_export(&case);
    assert!(SigningAccountContext::from_account_export(&frozen_account).is_err());
    let current_account = current_account::account_export_from_seed(
        frozen_account.network,
        &public_fixture_seed(case_name),
    );
    let context = SigningAccountContext::from_account_export(&current_account).unwrap();
    let policy = SpendPolicyV2::provisional(current_account.network);
    let case_limits = limits(&case);
    let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
    let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
    let frozen_requests = (0..round_count)
        .map(|round| {
            SigningRoundRequest::decode(&read(case.join(format!("rounds/{round:03}-request.cbor"))))
                .unwrap()
        })
        .collect::<Vec<_>>();
    let projected_children = frozen_requests
        .iter()
        .map(|frozen_request| {
            frozen_request
                .children()
                .iter()
                .map(|child| {
                    SigningRoundRequestChild::new(
                        child.global_ordinal(),
                        SigningRequest::new(
                            child.request().request_id,
                            child.request().network,
                            current_account.account_commitment,
                            child.request().pczt().to_vec(),
                        )
                        .unwrap(),
                    )
                })
                .collect::<Vec<_>>()
        })
        .collect::<Vec<_>>();
    let frozen_manifest = frozen_requests[0].manifest().unwrap();
    let manifest = LogicalSigningManifest::new(
        frozen_manifest.operation_id(),
        frozen_manifest.network(),
        current_account.account_commitment,
        projected_children
            .iter()
            .flatten()
            .map(|child| {
                LogicalManifestChild::new(
                    child.global_ordinal(),
                    child.request().request_id,
                    child.request().request_digest,
                )
            })
            .collect(),
        frozen_manifest.rounds().to_vec(),
        frozen_manifest.edges().to_vec(),
    )
    .unwrap();
    let projected_manifest_digest = manifest.digest();
    let mut prior: Option<Arc<CustodyFreeVerifiedPrefix>> = None;
    let mut requests = Vec::with_capacity(round_count);
    let mut responses = Vec::with_capacity(round_count);

    for round in 0..round_count {
        let frozen_request = &frozen_requests[round];
        let children = projected_children[round].clone();
        let request = if round == 0 {
            SigningRoundRequest::round_zero(manifest.clone(), children).unwrap()
        } else {
            SigningRoundRequest::later(
                frozen_request.operation_id(),
                frozen_request.network(),
                current_account.account_commitment,
                projected_manifest_digest,
                frozen_request.round_index(),
                AcceptedPrefixDigest::new(prior.as_ref().unwrap().digest()),
                children,
            )
            .unwrap()
        };
        let prepared = match prior.take() {
            None => prepare_round_zero(&context, policy, request.clone(), case_limits).unwrap(),
            Some(prefix) => {
                prepare_round_continuation(&context, policy, request.clone(), prefix, case_limits)
                    .unwrap()
            }
        };
        let frozen_response = SigningRoundResponse::decode(&read(
            case.join(format!("rounds/{round:03}-response.cbor")),
        ))
        .unwrap();
        let frozen_review: Value =
            serde_json::from_slice(&read(case.join(format!("rounds/{round:03}-review.json"))))
                .unwrap();
        assert_current_case_bindings(case_name, round, &request, &prepared);
        // The default-feature lane checks all current bindings against fixed public
        // vectors. The test-authorization lane additionally recomputes the frozen
        // O/T member hashes without exposing a test helper in production builds.
        #[cfg(feature = "test-authorization")]
        {
            let frozen_hashes = frozen_review["memberReviewHashes"].as_array().unwrap();
            let current_reviews = prepared.member_reviews().collect::<Vec<_>>();
            assert_eq!(current_reviews.len(), frozen_hashes.len());
            for ((ordinal, review), expected) in current_reviews.iter().zip(frozen_hashes) {
                let child = frozen_request
                    .children()
                    .iter()
                    .find(|child| child.global_ordinal() == *ordinal)
                    .unwrap();
                assert_eq!(expected["ordinal"].as_u64().unwrap(), u64::from(*ordinal));
                let projected = vault_core::spend_v2::review_hash_for_account_projection_for_test(
                    review.payment().unwrap(),
                    child.request().account_commitment,
                    child.request().request_digest,
                )
                .unwrap();
                assert_eq!(
                    hex(projected.as_bytes()),
                    expected["reviewHash"].as_str().unwrap()
                );
            }
        }
        let frozen_prefix =
            decode_hex_32(metadata["rounds"][round]["prefixDigest"].as_str().unwrap());
        frozen_response
            .verify_binding(
                frozen_request,
                ReviewHash::new(decode_hex_32(
                    frozen_review["aggregateReviewBinding"].as_str().unwrap(),
                )),
                AcceptedPrefixDigest::new(frozen_prefix),
            )
            .unwrap();
        let response = SigningRoundResponse::new(
            &request,
            ReviewHash::new(*prepared.review().binding().as_bytes()),
            AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
            frozen_response.children().to_vec(),
        )
        .unwrap()
        .encode()
        .unwrap();
        let verified = prepared.verify_response(&response).unwrap();
        prior = Some(Arc::new(verified.into_parts().1));
        requests.push(request);
        responses.push(response);
    }
    ProjectedCase {
        context,
        requests,
        responses,
    }
}

fn assert_current_case_bindings(
    case_name: &str,
    round: usize,
    request: &SigningRoundRequest,
    prepared: &vault_core::signing_round_verification::PreparedCustodyFreeRound,
) -> Value {
    let actual = serde_json::json!({
        "roundDigest": hex(request.round_digest().as_bytes()),
        "aggregateReviewBinding": hex(prepared.review().binding().as_bytes()),
        "projectedPrefixDigest": hex(&prepared.projected_prefix_digest()),
        "memberReviewHashes": prepared.member_review_hashes().map(|(ordinal, hash)|
            serde_json::json!({"ordinal": ordinal, "reviewHash": hex(hash.as_bytes())})
        ).collect::<Vec<_>>(),
    });
    current_round_bindings::assert_current_round_bindings(case_name, round as u32, &actual)
}

fn verify_case(case_name: &str) -> CaseResult {
    let case = fixture_root().join(case_name);
    let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
    let projected = project_case(case_name);
    let context = projected.context;
    let policy = SpendPolicyV2::provisional(context.account_export().network);
    let limits = limits(&case);
    let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
    let mut prior: Option<Arc<CustodyFreeVerifiedPrefix>> = None;
    let mut prefix_digests = Vec::with_capacity(round_count);
    let mut round_requests = Vec::with_capacity(round_count);

    for round in 0..round_count {
        let request = projected.requests[round].clone();
        let response = &projected.responses[round];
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
        let expected_bindings = assert_current_case_bindings(case_name, round, &request, &prepared);
        let expected_prefix =
            decode_hex_32(expected_bindings["projectedPrefixDigest"].as_str().unwrap());
        assert_eq!(prepared.projected_prefix_digest(), expected_prefix);
        assert_eq!(prepared.final_round(), round + 1 == round_count);
        let verified = prepared.verify_response(response).unwrap();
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
        let projected = project_case(case_name);
        let context = projected.context;
        let policy = SpendPolicyV2::provisional(context.account_export().network);
        let limits = limits(&case);
        let metadata: Value = serde_json::from_slice(&read(case.join("case.json"))).unwrap();
        let round_count = metadata["roundCount"].as_u64().unwrap() as usize;
        let mut prior: Option<Arc<CustodyFreeVerifiedPrefix>> = None;

        for round in 0..round_count {
            let request = projected.requests[round].clone();
            let response_bytes = &projected.responses[round];
            let response = SigningRoundResponse::decode(response_bytes).unwrap();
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
            let verified = prepared.verify_response(response_bytes).unwrap();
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
        assert!(SigningAccountContext::from_account_export(&pairing).is_err());
        let projected = project_case(case_name);
        let request = projected.requests[0].clone();
        let prepared = prepare_round_zero(
            &projected.context,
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
    let projected = project_case("testnet/base-independent-two-round");
    let context = projected.context;
    let first = projected.requests[0].clone();
    let second = projected.requests[1].clone();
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
            SpendPolicyV2::provisional(context.account_export().network),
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
    let projected = project_case("testnet/base-ordinary-ironwood");
    let context = projected.context;
    let request = projected.requests[0].clone();
    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(NetworkId::Testnet),
        request.clone(),
        limits(&case),
    )
    .unwrap();
    let expected_review = ReviewHash::new(*prepared.review().binding().as_bytes());
    let expected_prefix = AcceptedPrefixDigest::new(prepared.projected_prefix_digest());
    let response = SigningRoundResponse::decode(&projected.responses[0]).unwrap();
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
    let projected_transparent = project_case("testnet/base-owned-transparent-two-round");
    let transparent_context = projected_transparent.context;
    let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
    let first_request = projected_transparent.requests[0].clone();
    let first = prepare_round_zero(
        &transparent_context,
        policy,
        first_request,
        limits(&transparent),
    )
    .unwrap()
    .verify_response(&projected_transparent.responses[0])
    .unwrap();
    let prior = Arc::new(first.into_parts().1);
    let second_request = projected_transparent.requests[1].clone();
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
    let projected = project_case("testnet/base-independent-two-round");
    let context = projected.context;
    let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
    let first = projected.requests[0].clone();
    let prepared = prepare_round_zero(&context, policy, first, limits(&case)).unwrap();
    let verified = prepared.verify_response(&projected.responses[0]).unwrap();
    let prior = Arc::new(verified.into_parts().1);
    let second = projected.requests[1].clone();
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
    let foreign_projected = project_case("testnet/nfkd-hidden-owned-transparent-two-round");
    let foreign_context = foreign_projected.context;
    let foreign_first = foreign_projected.requests[0].clone();
    let foreign_verified = prepare_round_zero(
        &foreign_context,
        policy,
        foreign_first,
        limits(&foreign_case),
    )
    .unwrap()
    .verify_response(&foreign_projected.responses[0])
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
    .verify_response(&projected.responses[1])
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
    let first = projected.requests[0].clone();
    assert!(matches!(
        prepare_round_zero(&context, policy, first, one_byte_prefix),
        Err(SigningRoundPrepareError::ResourceLimit)
    ));

    let ordinary = fixture_root().join("testnet/base-ordinary-ironwood");
    let ordinary_projected = project_case("testnet/base-ordinary-ironwood");
    let ordinary_context = ordinary_projected.context;
    let ordinary_round = ordinary_projected.requests[0].clone();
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
    let dependent_projected = project_case("testnet/base-owned-transparent-two-round");
    let context = dependent_projected.context;
    let original_first = dependent_projected.requests[0].clone();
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
    let original_second = &dependent_projected.requests[1];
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

    let projected_independent = project_case("testnet/base-independent-two-round");
    let first = projected_independent.requests[0].clone();
    let second = projected_independent.requests[1].clone();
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
    let independent_context = projected_independent.context;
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

fn decode_hex_seed(value: &str) -> Vec<u8> {
    value
        .as_bytes()
        .chunks_exact(2)
        .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
        .collect()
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
