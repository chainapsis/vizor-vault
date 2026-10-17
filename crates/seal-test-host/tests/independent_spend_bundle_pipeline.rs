//! New bundle signatures checked against immutable production-producer PCZTs.
//! These public captures are retained evidence, not a new producer invocation.

use std::path::PathBuf;

use seal_core::{
    independent_spend_bundle::validate_independent_spend_bundle,
    native_operation::{
        IndependentSpendBundleReviewBinding, NativeIndependentSpendBundleOperation,
    },
    native_vault::{VaultDraft, VaultMaterial},
};
use seal_protocol::{
    Message, NetworkId, ReviewHash,
    independent_spend_bundle::{
        IndependentSpendBundleId, IndependentSpendBundleRequest, IndependentSpendBundleRequestItem,
        IndependentSpendBundleResponse, IndependentSpendRequest, IndependentSpendResponse,
    },
};
use seal_test_host::{
    native_producer_corpus::{
        NativeCorpusCase, NativeCorpusRequest, validate_case, verify_and_finalize_case_response,
        verify_case_response,
    },
    native_producer_finalization::load_verified_sapling_parameters,
};

const CASES: [NativeCorpusCase; 2] = [
    NativeCorpusCase::MainnetMaximumNoChange,
    NativeCorpusCase::MainnetOrdinary,
];

fn public_material() -> VaultMaterial {
    // Public all-zero entropy, matching the immutable producer corpus.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft.confirm(&answers).unwrap()
}

fn signed_bundle() -> (
    IndependentSpendBundleRequest,
    IndependentSpendBundleResponse,
    Vec<ReviewHash>,
) {
    let material = public_material();
    let identity = material.process_viewing_identity().unwrap();
    let items = CASES
        .iter()
        .enumerate()
        .map(|(ordinal, case)| IndependentSpendBundleRequestItem {
            ordinal: ordinal as u32,
            request: match validate_case(*case).unwrap().request {
                NativeCorpusRequest::Legacy(request) => IndependentSpendRequest::Signing(request),
                NativeCorpusRequest::Context(request) => IndependentSpendRequest::Context(request),
            },
        })
        .collect();
    let request = IndependentSpendBundleRequest::new(
        IndependentSpendBundleId([0x72; 32]),
        NetworkId::Mainnet,
        material.account_export().unwrap().account_commitment,
        items,
    )
    .unwrap();
    let validated = validate_independent_spend_bundle(
        &request,
        identity.legacy_account(),
        identity.paired_account(),
    )
    .unwrap();
    let review_hashes = validated
        .review()
        .items
        .iter()
        .map(|item| item.review_hash)
        .collect();
    let binding = IndependentSpendBundleReviewBinding::from_bytes(
        request.bundle_id.0,
        request.network,
        *request.account_commitment.as_bytes(),
        request.bundle_digest.0,
        *validated.review_hash().as_bytes(),
    );
    let operation = NativeIndependentSpendBundleOperation::begin(validated, binding).unwrap();
    let lease = *operation.lease_bytes();
    let response = material
        .finish_independent_spend_bundle(operation, &lease)
        .unwrap();
    (request, response, review_hashes)
}

fn verified_children(
    request: &IndependentSpendBundleRequest,
    response: &IndependentSpendBundleResponse,
    review_hashes: &[ReviewHash],
) -> anyhow::Result<Vec<Vec<u8>>> {
    response.verify_binding(request)?;
    anyhow::ensure!(response.items.len() == CASES.len());
    anyhow::ensure!(review_hashes.len() == CASES.len());
    let mut children = Vec::with_capacity(CASES.len());
    for ((case, item), expected_hash) in CASES.iter().zip(&response.items).zip(review_hashes) {
        let (hash, message) = match &item.response {
            IndependentSpendResponse::Signing(value) => {
                (value.review_hash, Message::SigningResponse(value.clone()))
            }
            IndependentSpendResponse::Context(value) => (
                value.review_hash,
                Message::ContextSigningResponse(value.clone()),
            ),
        };
        anyhow::ensure!(hash == *expected_hash, "child review binding");
        let encoded = message.encode()?;
        verify_case_response(*case, &encoded)?;
        children.push(encoded);
    }
    Ok(children)
}

#[test]
fn independent_spend_bundle_verifies_fresh_signatures_against_each_original() {
    let (request, response, hashes) = signed_bundle();
    let children = verified_children(&request, &response, &hashes).unwrap();
    assert_eq!(children.len(), 2);
    println!(
        "two-child producer corpus: {} request bytes, {} response bytes",
        request.encode().unwrap().len(),
        response.encode().unwrap().len()
    );
    assert!(Message::decode(&request.encode().unwrap()).is_err());
    assert!(Message::decode(&response.encode().unwrap()).is_err());
}

#[test]
fn independent_spend_bundle_rejects_a_later_child_without_a_partial_result() {
    let (request, response, hashes) = signed_bundle();
    for change in 0..4 {
        let mut altered = response.clone();
        let child = &mut altered.items[1];
        match change {
            0 => child.ordinal = 0,
            _ => {
                let IndependentSpendResponse::Signing(value) = &mut child.response else {
                    panic!("the retained ordinary corpus request is kind 2");
                };
                match change {
                    1 => value.review_hash = ReviewHash::new([0x91; 32]),
                    2 => value.signatures[0].action_index = u32::MAX,
                    _ => value.signatures[0].signature[0] ^= 1,
                }
            }
        }
        assert!(verified_children(&request, &altered, &hashes).is_err());
    }
}

#[test]
#[ignore = "requires canonical public Sapling parameters via SEAL_SAPLING_PARAMS_DIR"]
fn independent_spend_bundle_finalizes_every_freshly_signed_original() {
    let directory = std::env::var_os("SEAL_SAPLING_PARAMS_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap()).join(".zcash-params"));
    let parameters = load_verified_sapling_parameters(
        &directory.join("sapling-spend.params"),
        &directory.join("sapling-output.params"),
    )
    .unwrap();
    let (request, response, hashes) = signed_bundle();
    let children = verified_children(&request, &response, &hashes).unwrap();
    let finalized = CASES
        .iter()
        .zip(children)
        .map(|(case, bytes)| verify_and_finalize_case_response(*case, &bytes, &parameters))
        .collect::<anyhow::Result<Vec<_>>>()
        .unwrap();
    assert_eq!(finalized.len(), 2);
    for (case, transaction) in CASES.iter().zip(finalized) {
        assert_eq!(transaction.txid, transaction.effect_hash);
        assert_eq!(transaction.bytes.len(), case.final_transaction().len());
        println!(
            "{}: {} verified signatures, {} finalized bytes",
            case.label(),
            transaction.signature_count,
            transaction.bytes.len()
        );
    }
}
