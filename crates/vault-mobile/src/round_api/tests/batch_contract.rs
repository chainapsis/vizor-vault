use super::*;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

fn batch_input_root() -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/adapter-contracts/batch-inputs")
}

fn capture_batch_continuation() -> Value {
    capture_batch_with_authority_faults(false)
}

fn capture_batch_with_authority_faults(authority_faults: bool) -> Value {
    let foreign_review = authority_faults.then(fixture_tests::retired_review_capability);
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests: Vec<_> = (0..3)
        .map(|ordinal| {
            // Keep the producer's original dummy signatures too; normalize no PCZT fields.
            let pczt =
                std::fs::read(batch_input_root().join(format!("{ordinal:03}.pczt"))).unwrap();
            SigningRequest::new(
                RequestId::new([0xa0 + ordinal as u8; 32]),
                crate::selected_network(),
                selection.account_commitment,
                pczt,
            )
            .unwrap()
        })
        .collect();
    assert_ne!(requests[1].request_digest, requests[2].request_digest);
    let zero_request = final_one_child_round(requests[0].clone());
    let zero = prepare_request(
        zero_request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let zero_snapshot = review(zero.review()).unwrap();
    let predecessor: Value = serde_json::from_slice(zero_snapshot.review_json()).unwrap();
    let zero_binding = zero_snapshot.review_binding();
    drop(zero_snapshot);
    let response = finish(
        approve(zero.review(), zero_binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(
            hex::encode(accepted.accepted.binding.request.request_digest.as_bytes()),
            predecessor["request_digest"]
        );
        assert_eq!(
            accepted.accepted.binding.review.as_bytes(),
            zero_binding.as_bytes()
        );
    }
    let request = SigningRoundRequest::new(
        LogicalOperationId::new(*requests[1].request_id.as_bytes()),
        crate::selected_network(),
        selection.account_commitment,
        vec![
            SigningRoundRequestChild::new(0, requests[1].clone()),
            SigningRoundRequestChild::new(1, requests[2].clone()),
        ],
    )
    .unwrap();
    let identity = RoundRequestIdentity::from_request(&request).unwrap();
    let wrong_request = SigningRoundRequest::new(
        LogicalOperationId::new(*requests[0].request_id.as_bytes()),
        request.network(),
        request.account_commitment(),
        request.children().to_vec(),
    )
    .unwrap();
    let rejected = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let mut encoder = UrFragmentEncoder::for_signing_round_request(&wrong_request, 80).unwrap();
    for index in 0..encoder.fragment_count() {
        let result = scan_frame(&rejected.scan, &encoder.next_fragment().unwrap());
        if index + 1 == encoder.fragment_count() {
            assert!(matches!(result, Err(VaultNativeStatus::BindingMismatch)));
        } else {
            assert!(result.is_ok());
        }
    }
    assert!(redisplay(&response).is_ok());
    // The generic replacement handoff rotates only after its own verified review.
    let begun = prepare_next_request_through_intake(&request);
    assert!(redisplay(&response).is_err());
    let snapshot = review(begun.review()).unwrap();
    let projected: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    let proof = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(active) = round.as_ref() else {
            panic!("active continuation")
        };
        let ActiveRoundPhase::Reviewing(reviewing) = &active.phase else {
            panic!("reviewing")
        };
        let RoundPrepared::Round(prepared) = &reviewing.prepared else {
            panic!("payment")
        };
        let geometry = snapshot.projected_response_geometry();
        let projected_again = spend_api::encode_round_review_json(
            spend_api::RoundReviewProjectionFacts {
                voting: None,
                operation_id: identity.operation_id.as_bytes(),
                request_digest: identity.request_digest.as_bytes(),
                network: identity.network,
                account_commitment: identity.account_commitment.as_bytes(),
                member_count: identity.member_count,
                review_binding: reviewing.binding.review.as_bytes(),
                fee_zat: prepared.review().fee_zat(),
                fee_above_standard: prepared.review().fee_above_standard(),
                change_index_unusual: prepared.review().change_index_unusual(),
                member_change_index_reviews: prepared.review().member_change_index_reviews(),
                total_leaving_zat: prepared.review().total_leaving_zat(),
                projected_response_canonical_bytes: geometry.canonical_bytes,
                projected_response_fragment_count: geometry.fragment_count,
                pools: prepared.review().pools(),
                verified_intermediates: prepared.review().verified_intermediates(),
            },
            prepared.member_reviews_with_hashes(),
        )
        .unwrap();
        assert_eq!(projected_again.as_slice(), snapshot.review_json());
        assert_eq!(reviewing.binding.request, identity);
        assert_eq!(
            snapshot.review_binding().as_bytes(),
            reviewing.binding.review.as_bytes()
        );
        assert_eq!(
            projected["review_binding"],
            hex::encode(snapshot.review_binding().as_bytes())
        );
        assert_eq!(
            projected["operation_id"],
            hex::encode(identity.operation_id.as_bytes())
        );
        assert_eq!(
            projected["request_digest"],
            hex::encode(identity.request_digest.as_bytes())
        );
        assert_eq!(projected["member_count"], 2);
        let members = projected["content"]["members"].as_array().unwrap();
        assert_eq!(members.len(), 2);
        let commitments: Vec<_> = prepared.member_reviews_with_hashes().zip(request.children()).zip(members)
            .map(|(((ordinal, facts, hash), child), member)| {
                let payment = facts.payment().unwrap();
                assert_eq!(ordinal, child.ordinal());
                assert_eq!(payment.request_id, *child.request().request_id.as_bytes());
                assert_eq!(payment.request_digest, *child.request().request_digest.as_bytes());
                assert_eq!(member["ordinal"], ordinal);
                assert_eq!(member["review"]["request_id"], hex::encode(payment.request_id));
                assert_eq!(member["review"]["request_digest"], hex::encode(payment.request_digest));
                assert_eq!(member["review"]["review_hash"], hex::encode(hash.as_bytes()));
                assert_eq!(member["review"]["account_commitment"], hex::encode(identity.account_commitment.as_bytes()));
                json!({"ordinal": ordinal, "request_id": hex::encode(payment.request_id),
                    "request_digest": hex::encode(payment.request_digest), "review_hash": hex::encode(hash.as_bytes())})
            }).collect();
        json!({"review_binding": hex::encode(snapshot.review_binding().as_bytes()),
            "operation_id": hex::encode(identity.operation_id.as_bytes()),
            "request_digest": hex::encode(identity.request_digest.as_bytes()),
            "account_commitment": hex::encode(identity.account_commitment.as_bytes()),
            "network": projected["network"], "member_count": identity.member_count,
            "members": commitments})
    };
    let binding = *snapshot.review_binding().as_bytes();
    drop(snapshot);
    if let Some(foreign_review) = foreign_review {
        fixture_tests::assert_review_authority_faults(
            begun.review().clone().into_token(),
            foreign_review,
            &binding,
        );
    }
    terminal_cancel(begun.terminal_cancel()).unwrap();
    json!({"schema": "vault.batch-review-adapter-contract.v1", "public_fixture": true,
        "normalized_fields": [], "binding_proof": proof, "predecessor_review": predecessor,
        "producer": "round_api::prepare_request/finish/scan_begin/acknowledge_hidden/review",
        "input_producer": "vault_test_host::fixture::build_independent_batch_item_for_seed_and_network; public SYNTHETIC_VAULT_SEED",
        "input_pczt_sha256": requests.iter().map(|request| hex::encode(Sha256::digest(request.pczt()))).collect::<Vec<_>>(),
        "rust_semantics": {"same_operation_changed_authority_status": 3},
        "review": projected})
}

#[test]
fn actual_batch_continuation_has_two_distinct_members() {
    let capture = capture_batch_continuation();
    let members = capture["review"]["content"]["members"].as_array().unwrap();
    assert_eq!(members.len(), 2);
    assert_ne!(
        members[0]["review"]["request_digest"],
        members[1]["review"]["request_digest"]
    );
}

#[test]
fn batch_review_rejects_foreign_owner_context_and_binding_without_consumption() {
    capture_batch_with_authority_faults(true);
}

#[test]
#[ignore = "exports an actual public two-member continuation review"]
fn export_batch_continuation_capture() {
    let output =
        std::path::PathBuf::from(std::env::var_os("VAULT_BATCH_REVIEW_EXPORT_PATH").unwrap());
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    std::fs::write(
        output,
        serde_json::to_vec_pretty(&capture_batch_continuation()).unwrap(),
    )
    .unwrap();
}

fn batch_adapter_contract() -> Value {
    let mut capture = capture_batch_continuation();
    let original = capture.as_object_mut().unwrap().remove("review").unwrap();
    let mut schema = original.clone();
    schema["content"]["members"][0]["review"]["schema_version"] = json!(99);
    let mut binding = original.clone();
    let different_hex = |value: &Value| {
        let original = value.as_str().unwrap();
        format!(
            "{}{}",
            if original.starts_with('0') { "1" } else { "0" },
            &original[1..]
        )
    };
    binding["review_binding"] = json!(different_hex(&original["review_binding"]));
    let mut count = original.clone();
    count["content"]["members"].as_array_mut().unwrap().pop();
    let mut order = original.clone();
    order["content"]["members"]
        .as_array_mut()
        .unwrap()
        .swap(0, 1);
    let mut expected = original.clone();
    expected["request_digest"] = json!(different_hex(&original["request_digest"]));
    let mut projected = original.clone();
    projected["account_commitment"] = json!(different_hex(&original["account_commitment"]));
    let mut fee = original.clone();
    fee["content"]["fee_above_standard"] =
        json!(!original["content"]["fee_above_standard"].as_bool().unwrap());
    let mut geometry = original.clone();
    let platform: Value = serde_json::from_slice(include_bytes!(
        "../../../../../fixtures/mobile/response-limits.json"
    ))
    .unwrap();
    geometry["projected_response_geometry"]["fragment_count"] =
        json!(platform["platform"]["maximumFrames"].as_u64().unwrap() + 1);
    capture["cases"] = json!([
        {"id": "valid", "status": 0, "review": original},
        {"id": "wrong_member_schema", "status": 0, "review": schema},
        {"id": "wrong_binding", "status": 0, "review": binding},
        {"id": "member_count", "status": 0, "review": count},
        {"id": "member_order", "status": 0, "review": order},
        {"id": "request_digest_mismatch", "status": 0, "review": expected},
        {"id": "account_commitment_mismatch", "status": 0, "review": projected},
        {"id": "conflicting_fee_flag", "status": 0, "review": fee},
        {"id": "oversized_geometry", "status": 0, "review": geometry},
    ]);
    capture
}

#[test]
#[ignore = "exports the public batch adapter contract corpus"]
fn export_batch_adapter_contract() {
    if std::env::var("VAULT_BATCH_INPUT_EXPORT").as_deref() == Ok("1") {
        let directory = batch_input_root();
        assert!(
            !directory.exists(),
            "export public PCZT inputs once; preserve their exact bytes"
        );
        std::fs::create_dir_all(&directory).unwrap();
        for ordinal in 0..3 {
            let item = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                ordinal,
                true,
                vault_protocol::NetworkId::Mainnet,
            )
            .unwrap();
            std::fs::write(
                directory.join(format!("{ordinal:03}.pczt")),
                item.signer_pczt,
            )
            .unwrap();
        }
    }
    let output =
        std::path::PathBuf::from(std::env::var_os("VAULT_BATCH_CONTRACT_EXPORT_PATH").unwrap());
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    use std::io::Write;
    let bytes = serde_json::to_vec_pretty(&batch_adapter_contract()).unwrap();
    std::fs::File::create_new(output)
        .unwrap()
        .write_all(&bytes)
        .unwrap();
}

#[test]
fn batch_adapter_contract_matches_live_owner() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1/adapter-contracts/batch-review.json");
    let expected: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(batch_adapter_contract(), expected);
}
