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
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(*requests[0].request_id.as_bytes()),
        crate::selected_network(),
        selection.account_commitment,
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
            LogicalManifestRound::new(1, 1, 3),
        ],
        vec![],
    )
    .unwrap();
    let zero_request = SigningRoundRequest::round_zero(
        manifest.clone(),
        vec![SigningRoundRequestChild::new(0, requests[0].clone())],
    )
    .unwrap();
    let zero = prepare_round_zero(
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
    let prior_prefix = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(accepted.accepted.binding.request.round_index, 0);
        assert_eq!(
            accepted.accepted.binding.review.as_bytes(),
            zero_binding.as_bytes()
        );
        AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
    };
    assert_eq!(
        predecessor["projected_prefix_digest"],
        hex::encode(prior_prefix.as_bytes())
    );
    let request = SigningRoundRequest::later(
        manifest.operation_id(),
        manifest.network(),
        manifest.account_commitment(),
        manifest.digest(),
        1,
        prior_prefix,
        vec![
            SigningRoundRequestChild::new(1, requests[1].clone()),
            SigningRoundRequestChild::new(2, requests[2].clone()),
        ],
    )
    .unwrap();
    let identity = RoundRequestIdentity::from_request(&request).unwrap();
    let mut wrong_prefix = *prior_prefix.as_bytes();
    wrong_prefix[0] ^= 1;
    let wrong_request = SigningRoundRequest::later(
        manifest.operation_id(),
        manifest.network(),
        manifest.account_commitment(),
        manifest.digest(),
        1,
        AcceptedPrefixDigest::new(wrong_prefix),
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
    // Actual QR continuation handoff promotes the retained native predecessor.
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
        let prefix = prepared.projected_prefix_digest();
        spend_api::assert_continuation_projection_prefix_contract(
            snapshot.review_json(),
            &spend_api::RoundReviewProjectionFacts {
                voting: None,
                operation_id: identity.operation_id.as_bytes(),
                manifest_digest: identity.manifest_digest.as_bytes(),
                round_index: identity.round_index,
                round_count: prepared.round_count(),
                first_ordinal: identity.first_ordinal,
                end_ordinal: identity.end_ordinal,
                expected_prefix_digest: Some(prior_prefix.as_bytes()),
                projected_prefix_digest: &prefix,
                final_round: prepared.final_round(),
                review_binding: reviewing.binding.review.as_bytes(),
                fee_zat: prepared.review().fee_zat(),
                change_index_unusual: prepared.review().change_index_unusual(),
                member_change_index_reviews: prepared.review().member_change_index_reviews(),
                total_leaving_zat: prepared.review().total_leaving_zat(),
                projected_response_canonical_bytes: geometry.canonical_bytes,
                projected_response_fragment_count: geometry.fragment_count,
                pools: prepared.review().pools(),
                verified_intermediates: prepared.review().verified_intermediates(),
            },
        );
        assert_eq!(reviewing.binding.request, identity);
        assert_eq!(identity.expected_prefix, Some(prior_prefix));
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
            projected["manifest_digest"],
            hex::encode(identity.manifest_digest.as_bytes())
        );
        assert_eq!(projected["round_index"], 1);
        assert_eq!(projected["roundCount"], 2);
        assert_eq!(projected["first_ordinal"], 1);
        assert_eq!(projected["end_ordinal"], 3);
        assert_eq!(
            projected["expected_prefix_digest"],
            hex::encode(prior_prefix.as_bytes())
        );
        assert_eq!(
            projected["projected_prefix_digest"],
            hex::encode(reviewing.binding.prefix.as_bytes())
        );
        assert_eq!(
            prepared.projected_prefix_digest().as_slice(),
            reviewing.binding.prefix.as_bytes()
        );
        let members = projected["content"]["members"].as_array().unwrap();
        assert_eq!(members.len(), 2);
        let commitments: Vec<_> = prepared.member_reviews_with_hashes().zip(request.children()).zip(members)
            .map(|(((ordinal, facts, hash), child), member)| {
                let payment = facts.payment().unwrap();
                assert_eq!(ordinal, child.global_ordinal());
                assert_eq!(payment.request_id, *child.request().request_id.as_bytes());
                assert_eq!(payment.request_digest, *child.request().request_digest.as_bytes());
                assert_eq!(member["global_ordinal"], ordinal);
                assert_eq!(member["review"]["request_id"], hex::encode(payment.request_id));
                assert_eq!(member["review"]["request_digest"], hex::encode(payment.request_digest));
                assert_eq!(member["review"]["review_hash"], hex::encode(hash.as_bytes()));
                assert_eq!(member["review"]["account_commitment"], hex::encode(identity.account_commitment.as_bytes()));
                json!({"global_ordinal": ordinal, "request_id": hex::encode(payment.request_id),
                    "request_digest": hex::encode(payment.request_digest), "review_hash": hex::encode(hash.as_bytes())})
            }).collect();
        json!({"review_binding": hex::encode(snapshot.review_binding().as_bytes()),
            "operation_id": hex::encode(identity.operation_id.as_bytes()),
            "manifest_digest": hex::encode(identity.manifest_digest.as_bytes()),
            "round_index": identity.round_index, "first_ordinal": identity.first_ordinal,
            "end_ordinal": identity.end_ordinal,
            "expected_prefix_digest": hex::encode(prior_prefix.as_bytes()),
            "projected_prefix_digest": hex::encode(reviewing.binding.prefix.as_bytes()),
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
        "producer": "round_api::prepare_round_zero/finish/scan_begin/acknowledge_hidden/review",
        "input_producer": "vault_test_host::fixture::build_independent_batch_item_for_seed_and_network; public SYNTHETIC_VAULT_SEED",
        "input_pczt_sha256": requests.iter().map(|request| hex::encode(Sha256::digest(request.pczt()))).collect::<Vec<_>>(),
        "rust_semantics": {"expected_prefix_request_status": 3, "projected_prefix_projection_status": 3},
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
    expected["expected_prefix_digest"] = json!(different_hex(&original["expected_prefix_digest"]));
    let mut projected = original.clone();
    projected["projected_prefix_digest"] =
        json!(different_hex(&original["projected_prefix_digest"]));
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
        {"id": "expected_prefix_mismatch", "status": 0, "review": expected},
        {"id": "projected_prefix_mismatch", "status": 0, "review": projected},
        {"id": "conflicting_fee_flag", "status": 0, "review": fee},
        {"id": "oversized_geometry", "status": 0, "review": geometry},
        {"id": "status_26", "status": VaultNativeStatus::RoundContinuationUnavailable as u32,
            "review": original}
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
    std::fs::write(
        output,
        serde_json::to_vec_pretty(&batch_adapter_contract()).unwrap(),
    )
    .unwrap();
}

#[test]
fn batch_adapter_contract_matches_live_owner() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/adapter-contracts/batch-review.json");
    let expected: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(batch_adapter_contract(), expected);
}
