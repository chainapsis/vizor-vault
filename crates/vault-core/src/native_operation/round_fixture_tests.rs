use super::*;

use std::path::{Path, PathBuf};

use sha2::{Digest as _, Sha256};
use vault_protocol::{
    Message, NetworkId, PoolId, ReviewHash, SigningRequest,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::{AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild},
};

use crate::{
    native_vault::{VaultDraft, VaultMaterial},
    spend_v2::{ReviewPoolV2, SpendPolicyV2, bundle_sign_observer, reset_bundle_sign_observer},
};

#[derive(Clone, Copy)]
struct ExpectedPool {
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
}

#[derive(Clone, Copy)]
struct ProducerCase {
    fixture: &'static str,
    network: NetworkId,
    fee_zat: u64,
    total_leaving_zat: u64,
    pools: [ExpectedPool; 3],
}

fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures")
}

fn read_bound(root: &Path, manifest: &serde_json::Value, key: &str) -> Vec<u8> {
    let descriptor = &manifest["files"][key];
    let relative = descriptor["path"].as_str().unwrap_or(key);
    let bytes = std::fs::read(root.join(relative)).unwrap();
    assert_eq!(descriptor["bytes"].as_u64(), Some(bytes.len() as u64));
    assert_eq!(
        descriptor["sha256"].as_str(),
        Some(hex_sha256(&bytes).as_str())
    );
    bytes
}

fn hex_sha256(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let digest = Sha256::digest(bytes);
    let mut encoded = String::with_capacity(digest.len() * 2);
    for byte in digest {
        encoded.push(HEX[usize::from(byte >> 4)] as char);
        encoded.push(HEX[usize::from(byte & 0x0f)] as char);
    }
    encoded
}

fn public_vault(network: NetworkId) -> VaultMaterial {
    // Published BIP39 256-bit entropy-zero vector: 23 `abandon`, then `art`.
    // This is intentionally different from an SDK raw `[0; 32]` seed.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft.confirm(&answers).unwrap()
}

fn limits() -> NativeSigningRoundLimits {
    NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
}

fn pool(
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
) -> ExpectedPool {
    ExpectedPool {
        pool,
        input_zat,
        owned_output_zat,
        external_output_zat,
        net_zat,
    }
}

fn assert_review(review: &SigningRoundReview, case: ProducerCase) {
    assert_eq!(review.fee_zat(), case.fee_zat, "{} fee", case.fixture);
    assert_eq!(
        review.total_leaving_zat(),
        case.total_leaving_zat,
        "{} total leaving",
        case.fixture
    );
    assert_eq!(review.pools().len(), case.pools.len());
    for (actual, expected) in review.pools().iter().zip(case.pools) {
        assert_eq!(actual.pool(), expected.pool, "{} pool", case.fixture);
        assert_eq!(
            actual.input_zat(),
            expected.input_zat,
            "{} {:?} input",
            case.fixture,
            expected.pool
        );
        assert_eq!(
            actual.owned_output_zat(),
            expected.owned_output_zat,
            "{} {:?} owned output",
            case.fixture,
            expected.pool
        );
        assert_eq!(
            actual.external_output_zat(),
            expected.external_output_zat,
            "{} {:?} external output",
            case.fixture,
            expected.pool
        );
        assert_eq!(
            actual.net_zat(),
            expected.net_zat,
            "{} {:?} net",
            case.fixture,
            expected.pool
        );
    }
}

fn one_member_round(request: SigningRequest) -> SigningRoundRequest {
    let child = LogicalManifestChild::new(0, request.request_id, request.request_digest);
    let operation_id = LogicalOperationId::new(*request.request_id.as_bytes());
    let manifest = LogicalSigningManifest::new(
        operation_id,
        request.network,
        request.account_commitment,
        vec![child],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, request)])
        .unwrap()
}

fn assert_complete_response(
    material: VaultMaterial,
    prepared: PreparedSigningRound,
) -> CompletedSigningRound {
    let request = prepared.state.request.clone();
    let aggregate_review = ReviewHash::new(*prepared.review().binding().as_bytes());
    let child_reviews = prepared
        .state
        .members
        .iter()
        .zip(request.children())
        .map(|(member, child)| (child.global_ordinal(), *member.review_hash()))
        .collect::<Vec<_>>();
    let accessor_reviews = prepared
        .member_reviews_with_hashes()
        .map(|(ordinal, review, hash)| (ordinal, review.payment().expect("payment fixture"), hash))
        .map(|(ordinal, review, hash)| {
            assert_eq!(review.schema_version, 3);
            (ordinal, hash)
        })
        .collect::<Vec<_>>();
    assert_eq!(accessor_reviews, child_reviews);
    let expected_locations = prepared
        .state
        .members
        .iter()
        .map(|member| {
            member
                .required_signatures()
                .iter()
                .map(|location| {
                    let pool = match location.pool {
                        ReviewPoolV2::Transparent => PoolId::Transparent,
                        ReviewPoolV2::Orchard => PoolId::Orchard,
                        ReviewPoolV2::Ironwood => PoolId::Ironwood,
                        ReviewPoolV2::Sapling => panic!("Sapling is not admitted"),
                    };
                    (pool, location.action_index)
                })
                .collect::<Vec<_>>()
        })
        .collect::<Vec<_>>();
    let observed = prepared.review().binding();
    let operation = prepared.approve(observed).unwrap();
    let lease = *operation.lease_bytes();
    let authorized_identity = material.process_viewing_identity().unwrap();
    let completed = material
        .finish_signing_round_authorized(operation, &lease, &authorized_identity)
        .unwrap();

    let decoded =
        vault_protocol::signing_round::SigningRoundResponse::decode(completed.canonical_response())
            .unwrap();
    assert_eq!(&decoded, completed.response());
    decoded
        .verify_binding(
            &request,
            aggregate_review,
            AcceptedPrefixDigest::new(completed.candidate().digest()),
            &child_reviews,
        )
        .unwrap();
    assert_eq!(decoded.children().len(), expected_locations.len());
    for (child, expected) in decoded.children().iter().zip(expected_locations) {
        let actual = child
            .response()
            .signatures
            .iter()
            .map(|signature| (signature.pool, signature.action_index))
            .collect::<Vec<_>>();
        assert_eq!(actual, expected);
        assert!(
            child
                .response()
                .signatures
                .iter()
                .all(|signature| signature.signature != [0; 64])
        );
    }
    completed
}

#[test]
fn public_bip39_vault_completes_all_retained_native_producer_rounds() {
    let ordinary = [
        pool(PoolId::Transparent, 0, 0, 0, 0),
        pool(PoolId::Orchard, 100_000, 70_000, 0, 30_000),
        pool(PoolId::Ironwood, 0, 0, 10_000, 0),
    ];
    let self_payment = [
        pool(PoolId::Transparent, 0, 0, 0, 0),
        pool(PoolId::Orchard, 100_000, 70_000, 0, 30_000),
        pool(PoolId::Ironwood, 0, 10_000, 0, -10_000),
    ];
    let maximum = [
        pool(PoolId::Transparent, 0, 0, 0, 0),
        pool(PoolId::Orchard, 0, 0, 0, 0),
        pool(PoolId::Ironwood, 120_000, 0, 105_000, 120_000),
    ];
    let cases = [
        ProducerCase {
            fixture: "testnet-ordinary",
            network: NetworkId::Testnet,
            fee_zat: 20_000,
            total_leaving_zat: 30_000,
            pools: ordinary,
        },
        ProducerCase {
            fixture: "testnet-self-payment",
            network: NetworkId::Testnet,
            fee_zat: 20_000,
            total_leaving_zat: 20_000,
            pools: self_payment,
        },
        ProducerCase {
            fixture: "testnet-maximum-no-change",
            network: NetworkId::Testnet,
            fee_zat: 15_000,
            total_leaving_zat: 120_000,
            pools: maximum,
        },
        ProducerCase {
            fixture: "mainnet-ordinary",
            network: NetworkId::Mainnet,
            fee_zat: 20_000,
            total_leaving_zat: 30_000,
            pools: ordinary,
        },
        ProducerCase {
            fixture: "mainnet-self-payment",
            network: NetworkId::Mainnet,
            fee_zat: 20_000,
            total_leaving_zat: 20_000,
            pools: self_payment,
        },
        ProducerCase {
            fixture: "mainnet-maximum-no-change",
            network: NetworkId::Mainnet,
            fee_zat: 15_000,
            total_leaving_zat: 120_000,
            pools: maximum,
        },
    ];

    for case in cases {
        let root = fixture_root()
            .join("native-producer-roundtrip")
            .join(case.fixture);
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["fixture"].as_str(), Some(case.fixture));
        assert_eq!(
            manifest["network"].as_str(),
            Some(match case.network {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            })
        );
        assert_eq!(
            manifest["public_entropy_hex"].as_str(),
            Some("00".repeat(32).as_str())
        );

        let Message::AccountPairingEnvelopeV1(pairing) =
            Message::decode(&read_bound(&root, &manifest, "account")).unwrap()
        else {
            panic!("{} pairing shape", case.fixture)
        };
        let Message::SigningRequest(request) =
            Message::decode(&read_bound(&root, &manifest, "request")).unwrap()
        else {
            panic!("{} request shape", case.fixture)
        };
        let material = public_vault(case.network);
        let identity = material.process_viewing_identity().unwrap();
        assert_eq!(identity.paired_account().network(), case.network);
        assert_eq!(
            identity.paired_account().account_commitment(),
            pairing.base_account.account_commitment
        );
        assert_eq!(
            request.account_commitment,
            pairing.base_account.account_commitment
        );

        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicyV2::provisional(case.network),
                one_member_round(request),
                limits(),
            )
            .unwrap();
        assert_review(prepared.review(), case);
        assert_complete_response(material, prepared);
    }
}

#[test]
fn public_bip39_vault_preserves_finish_resource_classification() {
    let root = fixture_root()
        .join("native-producer-roundtrip")
        .join("testnet-ordinary");
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    let Message::SigningRequest(request) =
        Message::decode(&read_bound(&root, &manifest, "request")).unwrap()
    else {
        panic!("testnet-ordinary request shape")
    };
    let material = public_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    let prepared = identity
        .prepare_signing_round_zero(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            one_member_round(request),
            limits(),
        )
        .unwrap();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    reset_bundle_sign_observer();
    fail_next_signing_round_finish_with_resource_limit();
    assert!(matches!(
        material.finish_signing_round(operation, &lease),
        Err(crate::native_vault::VaultSigningRoundFinishError::Round(
            SigningRoundFinishError::ResourceLimit
        ))
    ));
    assert_eq!(bundle_sign_observer(), 0);
}

#[test]
fn public_bip39_vault_cancels_the_verified_linked_tex_intermediate() {
    let root = fixture_root()
        .join("transparent-tex-operations")
        .join("linked-ordinary-shielded-parent-testnet");
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(
        manifest["fixture"].as_str(),
        Some("linked-ordinary-shielded-parent-testnet")
    );
    assert_eq!(
        manifest["producer_manifest"]["mnemonic_entropy_hex"].as_str(),
        Some("00".repeat(32).as_str())
    );
    let Message::AccountPairingEnvelopeV1(pairing) =
        Message::decode(&read_bound(&root, &manifest, "account.cbor")).unwrap()
    else {
        panic!("linked pairing shape")
    };
    let Message::TransparentOperationRequest(linked) =
        Message::decode(&read_bound(&root, &manifest, "request.cbor")).unwrap()
    else {
        panic!("linked request shape")
    };
    assert_eq!(linked.transactions.len(), 2);
    let material = public_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    assert_eq!(
        identity.paired_account().account_commitment(),
        pairing.base_account.account_commitment
    );
    assert_eq!(
        linked.account_commitment,
        pairing.base_account.account_commitment
    );

    let children = linked
        .transactions
        .iter()
        .map(|transaction| {
            SigningRequest::new(
                transaction.request_id,
                linked.network,
                linked.account_commitment,
                transaction.pczt().to_vec(),
            )
            .unwrap()
        })
        .collect::<Vec<_>>();
    let manifest_children = children
        .iter()
        .enumerate()
        .map(|(ordinal, child)| {
            LogicalManifestChild::new(
                u32::try_from(ordinal).unwrap(),
                child.request_id,
                child.request_digest,
            )
        })
        .collect::<Vec<_>>();
    let edge = linked.edge.expect("linked edge");
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(*linked.operation_id.as_bytes()),
        linked.network,
        linked.account_commitment,
        manifest_children,
        vec![LogicalManifestRound::new(0, 0, 2)],
        vec![LogicalManifestEdge::new(
            0,
            PoolId::Transparent,
            edge.parent_output_index,
            1,
            PoolId::Transparent,
            edge.child_input_index,
        )],
    )
    .unwrap();
    let request = SigningRoundRequest::round_zero(
        manifest,
        children
            .into_iter()
            .enumerate()
            .map(|(ordinal, child)| {
                SigningRoundRequestChild::new(u32::try_from(ordinal).unwrap(), child)
            })
            .collect(),
    )
    .unwrap();
    let prepared = identity
        .prepare_signing_round_zero(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            request.clone(),
            limits(),
        )
        .unwrap();
    assert_review(
        prepared.review(),
        ProducerCase {
            fixture: "linked-ordinary-shielded-parent-testnet",
            network: NetworkId::Testnet,
            fee_zat: 25_000,
            total_leaving_zat: 125_000,
            pools: [
                pool(PoolId::Transparent, 110_000, 110_000, 100_000, 0),
                pool(PoolId::Orchard, 0, 0, 0, 0),
                pool(PoolId::Ironwood, 250_000, 125_000, 0, 125_000),
            ],
        },
    );
    let [intermediate] = prepared.review().verified_intermediates() else {
        panic!("expected exactly one verified linked intermediate")
    };
    assert_eq!(intermediate.parent_ordinal(), 0);
    assert_eq!(intermediate.pool(), PoolId::Transparent);
    assert_eq!(intermediate.action_index(), edge.parent_output_index);
    assert_eq!(intermediate.value_zat(), 110_000);
    let completed = assert_complete_response(material, prepared);
    assert_eq!(completed.response().children().len(), 2);

    for failing in 0..2 {
        let mut prepared = identity
            .prepare_signing_round_zero(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request.clone(),
                limits(),
            )
            .unwrap();
        prepared.state.members[failing].invalidate_review_hash_for_test();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        assert!(matches!(
            public_vault(NetworkId::Testnet).finish_signing_round(operation, &lease),
            Err(crate::native_vault::VaultSigningRoundFinishError::Round(
                SigningRoundFinishError::Revalidation
            ))
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }
}

#[test]
fn linked_external_transparent_parents_cannot_move_to_a_future_round() {
    for fixture in [
        "linked-ordinary-shielded-parent-testnet",
        "linked-ordinary-transparent-parent-testnet",
    ] {
        let root = fixture_root()
            .join("transparent-tex-operations")
            .join(fixture);
        let descriptor: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        let Message::TransparentOperationRequest(linked) =
            Message::decode(&read_bound(&root, &descriptor, "request.cbor")).unwrap()
        else {
            panic!("{fixture} request shape")
        };
        let requests = linked
            .transactions
            .iter()
            .map(|transaction| {
                SigningRequest::new(
                    transaction.request_id,
                    linked.network,
                    linked.account_commitment,
                    transaction.pczt().to_vec(),
                )
                .unwrap()
            })
            .collect::<Vec<_>>();
        let edge = linked.edge.unwrap();
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new(*linked.operation_id.as_bytes()),
            linked.network,
            linked.account_commitment,
            requests
                .iter()
                .enumerate()
                .map(|(ordinal, request)| {
                    LogicalManifestChild::new(
                        ordinal as u32,
                        request.request_id,
                        request.request_digest,
                    )
                })
                .collect(),
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
            ],
            vec![LogicalManifestEdge::new(
                0,
                PoolId::Transparent,
                edge.parent_output_index,
                1,
                PoolId::Transparent,
                edge.child_input_index,
            )],
        )
        .unwrap();
        let round_zero = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, requests[0].clone())],
        )
        .unwrap();
        let material = public_vault(linked.network);
        let identity = material.process_viewing_identity().unwrap();
        let result = identity.prepare_signing_round_zero(
            SpendPolicyV2::provisional(linked.network),
            round_zero,
            limits(),
        );
        assert!(matches!(
            result,
            Err(SigningRoundPrepareError::FutureTransparentDependencyUnproven)
        ));
        if fixture == "linked-ordinary-shielded-parent-testnet" {
            let round_zero = SigningRoundRequest::round_zero(
                LogicalSigningManifest::new(
                    LogicalOperationId::new(*linked.operation_id.as_bytes()),
                    linked.network,
                    linked.account_commitment,
                    requests
                        .iter()
                        .enumerate()
                        .map(|(ordinal, request)| {
                            LogicalManifestChild::new(
                                ordinal as u32,
                                request.request_id,
                                request.request_digest,
                            )
                        })
                        .collect(),
                    vec![
                        LogicalManifestRound::new(0, 0, 1),
                        LogicalManifestRound::new(1, 1, 2),
                    ],
                    vec![LogicalManifestEdge::new(
                        0,
                        PoolId::Transparent,
                        edge.parent_output_index,
                        1,
                        PoolId::Transparent,
                        edge.child_input_index,
                    )],
                )
                .unwrap(),
                vec![SigningRoundRequestChild::new(0, requests[0].clone())],
            )
            .unwrap();
            skip_next_prepare_future_parent_guard_for_test();
            let prepared = identity
                .prepare_signing_round_zero(
                    SpendPolicyV2::provisional(linked.network),
                    round_zero,
                    limits(),
                )
                .unwrap();
            let binding = prepared.review().binding();
            let operation = prepared.approve(binding).unwrap();
            let lease = *operation.lease_bytes();
            reset_bundle_sign_observer();
            assert!(matches!(
                material.finish_signing_round(operation, &lease),
                Err(crate::native_vault::VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::BindingMismatch
                ))
            ));
            assert_eq!(bundle_sign_observer(), 0);
        }
    }
}
