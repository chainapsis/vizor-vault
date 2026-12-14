use super::*;
use fixture_tests::{
    RetainedRoundCase, current_public_request, final_one_child_round, install_base_selection,
    install_empty_hidden_selection, install_nfkd_hidden_selection, nfkd_hidden_request,
    nonfinal_first_round, retained_round_fixture,
};
use vault_protocol::{
    PoolId, RequestId, ReviewHash, SigningRequest, UrFragmentEncoder,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::SigningRoundRequestChild,
};
use vault_store::signing_round_capacity_fixture::{
    SigningRoundCapacityShape, signing_round_capacity_fixture,
};
use vault_test_host::round_tex_fixture::{
    OwnedLinkedFixtureBuild, build_owned_round_tex_fixture_for_seed_and_network,
};

#[path = "tests/batch_contract.rs"]
mod batch_contract;

#[path = "tests/voting_contract.rs"]
mod voting_contract;

#[path = "tests/qr_delivery.rs"]
mod qr_delivery;

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
}

fn age_neutral_round_metadata_past_timeout() {
    let now = Instant::now();
    let mut owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::UnifiedScan(value) = &mut owner.state else {
        panic!("neutral owner must be active")
    };
    value.opened_at = now
        .checked_sub(SESSION_TIMEOUT + Duration::from_millis(1))
        .unwrap();
}

fn with_round_zero_intake_context<T>(
    scan: VaultNativeToken,
    apply: impl FnOnce(&mut RoundIntakeContext) -> T,
) -> T {
    let mut owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &mut owner.state else {
        panic!("round owner must be active")
    };
    let RoundSession::Intake(intake) = round.as_mut() else {
        panic!("round-zero intake must be active")
    };
    let context = match &mut intake.phase {
        RoundIntakePhase::Collecting(value) => &mut value.context,
        RoundIntakePhase::AwaitingCameraStop(value)
        | RoundIntakePhase::AwaitingHiddenAcknowledgement(value) => &mut value.context,
        RoundIntakePhase::Receiving(_) => panic!("synchronous test cannot observe receiving"),
    };
    assert_eq!(context.scan, scan);
    apply(context)
}

fn adopt_unified_first(neutral: VaultNativeToken, fragment: &str) -> VaultRoundScanResult {
    // SAFETY: The owned fragment remains readable for this call.
    unsafe { crate::vault_unified_scan_adopt_round(neutral, fragment.as_ptr(), fragment.len()) }
}

fn assert_fresh_neutral_admission() {
    let fresh = crate::vault_unified_scan_begin();
    assert_eq!(fresh.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(fresh.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn ordinary_and_unified_collecting_survive_elapsed_presentation_time() {
    let _guard = crate::lock_process_owner_for_test();
    let fragments = intake_tests::abi_unified_fragments(80);
    assert!(fragments.len() > 1);

    let ordinary = crate::vault_custody_round_scan_begin();
    assert_eq!(ordinary.status, VaultNativeStatus::Ok);
    with_round_zero_intake_context(ordinary.scan.clone(), |context| {
        context.opened_at = Instant::now().checked_sub(SESSION_TIMEOUT).unwrap();
    });
    let mut ordinary_result = None;
    for fragment in &fragments {
        // SAFETY: Each owned fragment remains readable for this call.
        ordinary_result = Some(unsafe {
            crate::vault_round_scan_frame(ordinary.scan.clone(), fragment.as_ptr(), fragment.len())
        });
    }
    assert_eq!(ordinary_result.unwrap().status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_round_cancel_intake(ordinary.scan),
        VaultNativeStatus::Ok
    );

    let neutral = crate::vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);

    age_neutral_round_metadata_past_timeout();
    let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);

    for fragment in &fragments[1..] {
        // SAFETY: Each owned fragment remains readable for this call.
        let _ = unsafe {
            crate::vault_round_scan_frame(adopted.scan.clone(), fragment.as_ptr(), fragment.len())
        };
    }
    assert_eq!(
        crate::vault_round_scan_status(adopted.scan.clone()).phase,
        3,
        "unified Untimed intake must match the ordinary baseline"
    );
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_fresh_neutral_admission();
}

#[test]
fn unified_camera_and_hidden_barriers_do_not_add_a_deadline() {
    let _guard = crate::lock_process_owner_for_test();
    let fragments = intake_tests::abi_unified_fragments(80);
    let neutral = crate::vault_unified_scan_begin();
    age_neutral_round_metadata_past_timeout();
    let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    for fragment in &fragments[1..] {
        // SAFETY: Each owned fragment remains readable for this call.
        let _ = unsafe {
            crate::vault_round_scan_frame(adopted.scan.clone(), fragment.as_ptr(), fragment.len())
        };
    }
    assert_eq!(
        crate::vault_round_scan_status(adopted.scan.clone()).phase,
        3
    );
    let hidden = crate::vault_round_camera_stopped(adopted.scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let reviewed = crate::vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_fresh_neutral_admission();
}

#[test]
fn cancelled_unified_collecting_cannot_accept_another_fragment() {
    let _guard = crate::lock_process_owner_for_test();
    let fragments = intake_tests::abi_unified_fragments(80);
    assert!(fragments.len() > 1);
    let neutral = crate::vault_unified_scan_begin();

    let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);

    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan.clone()),
        VaultNativeStatus::Ok
    );
    // SAFETY: The owned fragment remains readable for this call.
    let expired = unsafe {
        crate::vault_round_scan_frame(adopted.scan, fragments[1].as_ptr(), fragments[1].len())
    };
    assert_eq!(expired.status, VaultNativeStatus::InvalidHandle);
    assert_fresh_neutral_admission();
}

#[test]
fn cancelled_unified_camera_and_hidden_barriers_reject_the_selected_owner() {
    for expire_hidden in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let fragment = intake_tests::abi_unified_single_fragment();
        let neutral = crate::vault_unified_scan_begin();
        let adopted = adopt_unified_first(neutral.lease, &fragment);
        assert_eq!(adopted.status, VaultNativeStatus::Ok);

        if expire_hidden {
            let hidden = crate::vault_round_camera_stopped(adopted.scan.clone());
            assert_eq!(hidden.status, VaultNativeStatus::Ok);
            assert_eq!(
                crate::vault_round_cancel_intake(adopted.scan),
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::vault_round_acknowledge_hidden(hidden.hidden).status,
                VaultNativeStatus::InvalidHandle
            );
        } else {
            assert_eq!(
                crate::vault_round_cancel_intake(adopted.scan.clone()),
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::vault_round_camera_stopped(adopted.scan).status,
                VaultNativeStatus::InvalidHandle
            );
        }
        assert_fresh_neutral_admission();
    }
}

struct CapturedRoundReview {
    review: Vec<u8>,
    proof: serde_json::Value,
    account: Vec<u8>,
    request: Vec<u8>,
}

fn capture_actual_schema2_round_review(
    request_override: Option<SigningRoundRequest>,
) -> CapturedRoundReview {
    capture_schema2_review_with_authority_faults(request_override, false)
}

fn capture_schema2_review_with_authority_faults(
    request_override: Option<SigningRoundRequest>,
    authority_faults: bool,
) -> CapturedRoundReview {
    let foreign_review = authority_faults.then(fixture_tests::retired_review_capability);
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = request_override
        .unwrap_or_else(|| retained_round_fixture(RetainedRoundCase::Ordinary).request);
    let account = crate::viewing_api::snapshot()
        .unwrap()
        .identity
        .account_export()
        .unwrap();
    let account_bytes = vault_protocol::Message::AccountExport(account)
        .encode()
        .unwrap();
    let request_bytes = request.encode().unwrap();
    let request_identity = RoundRequestIdentity::from_request(&request).unwrap();
    let expected_members: Vec<_> = request
        .children()
        .iter()
        .map(|child| {
            (
                child.global_ordinal(),
                child.request().request_id,
                child.request().request_digest,
            )
        })
        .collect();
    let begun = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    let parsed: serde_json::Value = serde_json::from_slice(review.review_json()).unwrap();
    assert_eq!(parsed["schema_version"].as_u64(), Some(2));
    assert_eq!(parsed["profile"].as_str(), Some("signing_round_v1"));
    assert_eq!(parsed["purpose"].as_str(), Some("payment"));
    assert_eq!(parsed["round_index"].as_u64(), Some(0));
    assert_eq!(parsed["roundCount"].as_u64(), Some(1));
    assert_eq!(parsed["final_round"].as_bool(), Some(true));
    // Assert the live owner, original request and validator-owned member hashes
    // before exporting any values. No volatile field is substituted here.
    let proof = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(active) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Reviewing(reviewing) = &active.phase else {
            panic!("reviewing round")
        };
        let RoundPrepared::Round(prepared) = &reviewing.prepared else {
            panic!("ordinary round")
        };
        assert_eq!(reviewing.binding.request, request_identity);
        assert_eq!(
            review.review_binding().as_bytes(),
            reviewing.binding.review.as_bytes()
        );
        assert_eq!(
            parsed["review_binding"],
            hex::encode(review.review_binding().as_bytes())
        );
        assert_eq!(
            parsed["operation_id"],
            hex::encode(request_identity.operation_id.as_bytes())
        );
        assert_eq!(
            parsed["manifest_digest"],
            hex::encode(request_identity.manifest_digest.as_bytes())
        );
        assert_eq!(parsed["round_index"], request_identity.round_index);
        assert_eq!(
            parsed["projected_prefix_digest"],
            hex::encode(reviewing.binding.prefix.as_bytes())
        );
        let members = parsed["content"]["members"].as_array().unwrap();
        assert_eq!(members.len(), expected_members.len());
        let commitments: Vec<_> = prepared.member_reviews_with_hashes().zip(&expected_members).zip(members).map(
            |(((ordinal, facts, review_hash), (expected_ordinal, request_id, request_digest)), projected)| {
                assert_eq!(ordinal, *expected_ordinal);
                assert_eq!(projected["global_ordinal"], ordinal);
                let payment = facts.payment().unwrap();
                assert_eq!(payment.request_id, *request_id.as_bytes());
                assert_eq!(payment.request_digest, *request_digest.as_bytes());
                assert_eq!(projected["review"]["request_id"], hex::encode(request_id.as_bytes()));
                assert_eq!(projected["review"]["request_digest"], hex::encode(request_digest.as_bytes()));
                assert_eq!(projected["review"]["review_hash"], hex::encode(review_hash.as_bytes()));
                assert_eq!(projected["review"]["account_commitment"], hex::encode(request_identity.account_commitment.as_bytes()));
                serde_json::json!({"global_ordinal": ordinal, "request_id": hex::encode(request_id.as_bytes()),
                    "request_digest": hex::encode(request_digest.as_bytes()), "review_hash": hex::encode(review_hash.as_bytes())})
            }
        ).collect();
        serde_json::json!({"review_binding": hex::encode(review.review_binding().as_bytes()),
            "operation_id": hex::encode(request_identity.operation_id.as_bytes()),
            "manifest_digest": hex::encode(request_identity.manifest_digest.as_bytes()),
            "round_index": request_identity.round_index,
            "account_commitment": hex::encode(request_identity.account_commitment.as_bytes()),
            "projected_prefix_digest": hex::encode(reviewing.binding.prefix.as_bytes()), "members": commitments})
    };
    let bytes = review.review_json().to_vec();
    let binding = *review.review_binding().as_bytes();
    drop(review);
    if let Some(foreign_review) = foreign_review {
        fixture_tests::assert_review_authority_faults(
            begun.review().clone().into_token(),
            foreign_review,
            &binding,
        );
    }
    terminal_cancel(begun.terminal_cancel()).unwrap();
    CapturedRoundReview {
        review: bytes,
        proof,
        account: account_bytes,
        request: request_bytes,
    }
}

#[test]
#[ignore = "writes an explicit public schema-2 review artifact"]
fn export_actual_schema2_round_review_artifact() {
    let output = std::env::var_os("VAULT_ROUND_REVIEW_EXPORT_PATH")
        .map(std::path::PathBuf::from)
        .expect("VAULT_ROUND_REVIEW_EXPORT_PATH");
    let request = std::env::var_os("VAULT_ROUND_REVIEW_REQUEST_PATH")
        .map(|path| SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap());
    let captured = capture_actual_schema2_round_review(request);
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    std::fs::write(&output, captured.review).unwrap();
    std::fs::write(
        output.with_extension("binding-proof.json"),
        serde_json::to_vec_pretty(&captured.proof).unwrap(),
    )
    .unwrap();
    std::fs::write(output.with_extension("account.cbor"), captured.account).unwrap();
    std::fs::write(output.with_extension("request.cbor"), captured.request).unwrap();
}

fn ordinary_send_adapter_contract() -> serde_json::Value {
    use serde_json::json;
    let captured = capture_actual_schema2_round_review(None);
    let original: serde_json::Value = serde_json::from_slice(&captured.review).unwrap();
    let mut schema = original.clone();
    schema["content"]["members"][0]["review"]["schema_version"] = json!(99);
    let mut binding = original.clone();
    let wrong = if captured.proof["review_binding"]
        .as_str()
        .unwrap()
        .starts_with('0')
    {
        "1"
    } else {
        "0"
    };
    binding["review_binding"] = json!(format!(
        "{wrong}{}",
        &captured.proof["review_binding"].as_str().unwrap()[1..]
    ));
    let mut claim = original.clone();
    let outputs = claim["content"]["members"][0]["review"]["outputs"]
        .as_array_mut()
        .unwrap();
    let change = outputs
        .iter_mut()
        .find(|output| output["role"] == "owned_internal")
        .expect("ordinary fixture contains a wallet-owned change output");
    assert!(change.as_object_mut().unwrap().remove("role").is_some());
    let mut fee = original.clone();
    fee["content"]["fee_above_standard"] =
        json!(!original["content"]["fee_above_standard"].as_bool().unwrap());
    let mut geometry = original.clone();
    let limits: serde_json::Value = serde_json::from_slice(include_bytes!(
        "../../../../fixtures/mobile/response-limits.json"
    ))
    .unwrap();
    geometry["projected_response_geometry"]["fragment_count"] =
        json!(limits["platform"]["maximumFrames"].as_u64().unwrap() + 1);
    json!({"schema": "vault.ordinary-send-adapter-contract.v1", "public_fixture": true,
    "producer": "vault_mobile::round_api::prepare_round_zero/review", "normalized_fields": [],
    "binding_proof": captured.proof, "cases": [
        {"id": "valid", "status": 0, "review": original},
        {"id": "wrong_member_schema", "status": 0, "review": schema},
        {"id": "wrong_binding", "status": 0, "review": binding},
        {"id": "missing_ownership_claim", "status": 0, "review": claim},
        {"id": "conflicting_fee_flag", "status": 0, "review": fee},
        {"id": "oversized_geometry", "status": 0, "review": geometry},
        {"id": "status_33", "status": VaultNativeStatus::PqTransparentNotOwned as u32,
            "review": serde_json::from_slice::<serde_json::Value>(&captured.review).unwrap()}
    ]})
}

#[test]
#[ignore = "writes the public ordinary-send adapter contract corpus"]
fn export_ordinary_send_adapter_contract() {
    let output = std::env::var_os("VAULT_ORDINARY_SEND_CONTRACT_EXPORT_PATH")
        .map(std::path::PathBuf::from)
        .expect("VAULT_ORDINARY_SEND_CONTRACT_EXPORT_PATH");
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    std::fs::write(
        output,
        serde_json::to_vec_pretty(&ordinary_send_adapter_contract()).unwrap(),
    )
    .unwrap();
}

#[test]
fn ordinary_send_adapter_contract_matches_the_live_rust_owner() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/adapter-contracts/ordinary-send-review.json");
    let expected: serde_json::Value =
        serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(ordinary_send_adapter_contract(), expected);
}

#[test]
fn ordinary_review_rejects_foreign_owner_context_and_binding_without_consumption() {
    capture_schema2_review_with_authority_faults(None, true);
}

#[test]
fn self_only_sapling_round_projects_strict_native_review_before_approval() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    let request = SigningRoundRequest::decode(include_bytes!(
        "../../../../fixtures/sapling-self-only/ironwood/round-request.cbor"
    ))
    .unwrap();
    let begun = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(value["content"]["fee_zat"], 20_000);
    assert_eq!(value["content"]["total_leaving_zat"], 20_000);
    assert_eq!(value["content"]["pools"].as_array().unwrap().len(), 4);
    let member = &value["content"]["members"][0]["review"];
    assert_eq!(member["required_signatures"].as_array().unwrap().len(), 2);
    assert!(
        member["required_signatures"]
            .as_array()
            .unwrap()
            .iter()
            .all(|s| s["pool"] == "sapling")
    );
    assert_eq!(value["projected_response_geometry"]["canonical_bytes"], 494);
    assert_eq!(value["projected_response_geometry"]["fragment_count"], 1);
    assert!(!value.to_string().contains("sapling_proof_keys"));
    if let Some(path) = std::env::var_os("VAULT_SAPLING_NATIVE_REVIEW_EXPORT_PATH") {
        std::fs::write(path, snapshot.review_json()).unwrap();
    }
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn sapling_consolidation_projects_owned_nonzero_outputs() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    let request = SigningRoundRequest::decode(include_bytes!(
        "../../../../fixtures/sapling-self-only/sapling/round-request.cbor"
    ))
    .unwrap();
    let begun = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(value["content"]["fee_zat"], 10_000);
    assert_eq!(value["content"]["total_leaving_zat"], 10_000);
    let member = &value["content"]["members"][0]["review"];
    let outputs = member["outputs"].as_array().unwrap();
    let moved: u64 = outputs
        .iter()
        .filter(|output| output["amount_zat"].as_u64().unwrap_or(0) > 0)
        .map(|output| {
            assert_eq!(output["pool"], "sapling");
            assert_ne!(output["role"], "external_payment");
            output["amount_zat"].as_u64().unwrap()
        })
        .sum();
    assert_eq!(moved, 1_990_000);
    if let Some(path) = std::env::var_os("VAULT_SAPLING_CONSOLIDATION_REVIEW_EXPORT_PATH") {
        std::fs::write(path, snapshot.review_json()).unwrap();
    }
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn sapling_payments_project_native_destination_and_debit() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    for (case, bytes) in [
        (
            "external-ironwood",
            include_bytes!(
                "../../../../fixtures/sapling-payments/external-ironwood/round-request.cbor"
            )
            .as_slice(),
        ),
        (
            "transparent",
            include_bytes!("../../../../fixtures/sapling-payments/transparent/round-request.cbor")
                .as_slice(),
        ),
        (
            "owned-transparent",
            include_bytes!(
                "../../../../fixtures/sapling-payments/owned-transparent/round-request.cbor"
            )
            .as_slice(),
        ),
        (
            "transparent-script-hash",
            include_bytes!(
                "../../../../fixtures/sapling-payments/transparent-script-hash/round-request.cbor"
            )
            .as_slice(),
        ),
    ] {
        let request = SigningRoundRequest::decode(bytes).unwrap();
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional_exact(
                crate::selected_network(),
                vault_core::SupportedConsensusBranch::Nu7,
            ),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        let member = &value["content"]["members"][0]["review"];
        let output = member["outputs"]
            .as_array()
            .unwrap()
            .iter()
            .find(|output| {
                matches!(
                    output["role"].as_str(),
                    Some("external_payment" | "owned_external_payment")
                ) && output["amount_zat"].as_u64().unwrap() > 0
            })
            .unwrap();
        let owned = case == "owned-transparent";
        assert_eq!(
            output["role"],
            if owned {
                "owned_external_payment"
            } else {
                "external_payment"
            }
        );
        assert_eq!(
            output["pool"],
            if case == "external-ironwood" {
                "ironwood"
            } else {
                "transparent"
            }
        );
        let gross = output["amount_zat"].as_u64().unwrap();
        let fee = member["fee_zat"].as_u64().unwrap();
        assert_eq!(member["external_payment_zat"], gross);
        assert_eq!(
            member["external_debit_zat"],
            if owned { fee } else { gross + fee }
        );
        assert_eq!(
            value["content"]["total_leaving_zat"],
            member["external_debit_zat"]
        );
        if let Some(directory) = std::env::var_os("VAULT_SAPLING_PAYMENT_REVIEW_EXPORT_DIR") {
            std::fs::write(
                std::path::Path::new(&directory).join(format!("{case}.json")),
                snapshot.review_json(),
            )
            .unwrap();
        }
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

#[test]
fn pre_review_projection_accepts_current_shapes_and_enforces_each_frame_cap() {
    let ordinary = display::SIGNING_ROUND_RESPONSE_LIMIT;
    let pq = display::PQ_TRANSPARENT_RESPONSE_LIMIT;
    for (shape, expected_count) in [
        (SigningRoundCapacityShape::LowIndices, 12),
        (SigningRoundCapacityShape::HighIndices, 12),
        (SigningRoundCapacityShape::WiderIndices, 13),
    ] {
        let fixture = signing_round_capacity_fixture(shape);
        let count = UrFragmentEncoder::for_signing_round_response(
            &fixture.response,
            display::SPEND_RESPONSE_FRAGMENT_BYTES,
        )
        .unwrap()
        .fragment_count();
        assert_eq!(count, expected_count);
        assert_eq!(
            validate_projected_response_fragment_count(count, ordinary),
            Ok(())
        );
    }
    for (limit, frames) in [(ordinary, 32), (pq, 40)] {
        assert_eq!(
            validate_projected_response_fragment_count(frames, limit),
            Ok(())
        );
        assert_eq!(
            validate_projected_response_fragment_count(frames + 1, limit),
            Err(VaultNativeStatus::ResponseLimit)
        );
    }
}

#[test]
fn direct_body_one_byte_boundary_is_enforced_before_approval() {
    let ordinary = display::SIGNING_ROUND_RESPONSE_LIMIT;
    let pq = display::PQ_TRANSPARENT_RESPONSE_LIMIT;
    for (limit, bytes, frames) in [(ordinary, 12_800, 22), (pq, 24_000, 40)] {
        assert_eq!(
            validate_projected_response_geometry(bytes, frames, limit),
            Ok(())
        );
        assert_eq!(
            validate_projected_response_geometry(bytes, frames - 1, limit),
            Err(VaultNativeStatus::ResponseLimit)
        );
        assert_eq!(
            validate_projected_response_geometry(bytes + 1, (bytes + 1).div_ceil(600), limit),
            Err(VaultNativeStatus::ResponseLimit)
        );
        assert_eq!(
            validate_projected_response_geometry(0, 0, limit),
            Err(VaultNativeStatus::ResponseLimit)
        );
    }
}

#[test]
fn direct_pre_review_response_limit_retires_before_a_fresh_prepare() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    // Raw geometry override exercises the refusal path; this is not an
    // encoded current-schema fixture or an authorization-valid response.
    let over_limit_geometry = (24_001, 41);

    PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some(over_limit_geometry)));
    assert!(matches!(
        prepare_round_zero(
            request.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        ),
        Err(VaultNativeStatus::ResponseLimit)
    ));
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_count(), 0);
    drop(viewing);

    let fresh = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(fresh.terminal_cancel()).unwrap();
}

#[test]
fn an_ordinary_round_keeps_its_12_800_byte_response_limit() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    // Raw geometry overrides; 12,801 bytes is 22 frames, inside the post-quantum limit.
    PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some((12_801, 22))));
    assert!(matches!(
        prepare_round_zero(
            request.clone(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        ),
        Err(VaultNativeStatus::ResponseLimit)
    ));
    PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some((12_800, 22))));
    let admitted = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(admitted.terminal_cancel()).unwrap();
}

#[test]
fn accepted_current_capacity_responses_cross_finish_and_indexed_owner_fences() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();

    for (shape, expected_bytes, expected_count) in [
        (SigningRoundCapacityShape::LowIndices, 6_882, 12),
        (SigningRoundCapacityShape::HighIndices, 6_978, 12),
        (SigningRoundCapacityShape::WiderIndices, 7_266, 13),
    ] {
        let capacity = signing_round_capacity_fixture(shape);
        assert_eq!(capacity.response.encode().unwrap().len(), expected_bytes);
        let actual_count = UrFragmentEncoder::for_signing_round_response(
            &capacity.response,
            display::SPEND_RESPONSE_FRAGMENT_BYTES,
        )
        .unwrap()
        .fragment_count();
        assert_eq!(actual_count, expected_count);
        assert!(actual_count <= display::SIGNING_ROUND_RESPONSE_LIMIT.frames);
        PROJECTED_RESPONSE_GEOMETRY_OVERRIDE
            .with(|value| value.replace(Some((expected_bytes, expected_count))));

        let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let review = review(begun.review()).unwrap();
        let review_json: serde_json::Value = serde_json::from_slice(review.review_json()).unwrap();
        assert_eq!(
            review_json["projected_response_geometry"]["canonical_bytes"].as_u64(),
            Some(expected_bytes as u64)
        );
        assert_eq!(
            review_json["projected_response_geometry"]["fragment_count"].as_u64(),
            Some(expected_count as u64)
        );
        let binding = review.review_binding();
        drop(review);
        let lease = approve(begun.review(), binding).unwrap().lease;
        COMPLETED_RESPONSE_OVERRIDE.with(|value| {
            assert!(value.replace(Some(capacity.response)).is_none());
        });
        let response = finish(lease, selection.payload.as_slice())
            .unwrap()
            .response;

        let metadata_snapshot = redisplay(&response).unwrap();
        let metadata: serde_json::Value =
            serde_json::from_slice(metadata_snapshot.metadata()).unwrap();
        drop(metadata_snapshot);
        assert_eq!(
            metadata["canonicalBytes"].as_u64(),
            Some(expected_bytes as u64)
        );
        assert_eq!(metadata["frameCount"].as_u64(), Some(expected_count as u64));
        assert!(metadata.get("frames").is_none());
        drop(metadata);

        for index in [0, expected_count - 1] {
            let first = response_frame(&response, index).unwrap();
            assert_eq!(first.index(), index);
            assert_eq!(first.frame_count(), expected_count);
            assert!(first.side() <= 117);
            assert_eq!(first.modules().len(), first.side() * first.side());
            assert!(
                first
                    .modules()
                    .iter()
                    .all(|byte| matches!(byte, b'0' | b'1'))
            );
            let modules = first.modules().to_vec();
            drop(first);
            let repeated = response_frame(&response, index).unwrap();
            assert_eq!(repeated.modules(), modules);
            drop(repeated);
        }
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

struct IndependentRoundPair {
    round_zero: SigningRoundRequest,
    operation_id: vault_protocol::logical_manifest::LogicalOperationId,
    network: NetworkId,
    account: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    second: SigningRequest,
}

struct IndependentRoundSequence {
    round_zero: SigningRoundRequest,
    operation_id: LogicalOperationId,
    network: NetworkId,
    account: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    later: [SigningRequest; 2],
}

struct OwnedDependentRounds {
    round_zero: SigningRoundRequest,
    operation_id: LogicalOperationId,
    network: NetworkId,
    account: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    funding: SigningRequest,
    child: SigningRequest,
    fixture: OwnedLinkedFixtureBuild,
}

impl OwnedDependentRounds {
    fn later(&self, prefix: AcceptedPrefixDigest) -> SigningRoundRequest {
        self.later_with(prefix, self.child.clone())
    }

    fn later_with(
        &self,
        prefix: AcceptedPrefixDigest,
        child: SigningRequest,
    ) -> SigningRoundRequest {
        SigningRoundRequest::later(
            self.operation_id,
            self.network,
            self.account,
            self.manifest_digest,
            1,
            prefix,
            vec![SigningRoundRequestChild::new(1, child)],
        )
        .unwrap()
    }
}

fn nfkd_seed() -> Vec<u8> {
    hex::decode(concat!(
        "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
        "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
    ))
    .unwrap()
}

fn owned_dependent_rounds(
    fixture: OwnedLinkedFixtureBuild,
    account: AccountCommitment,
    committed_child: &[u8],
    operation_tag: u8,
) -> OwnedDependentRounds {
    let funding = SigningRequest::new(
        RequestId::new([operation_tag; 32]),
        crate::selected_network(),
        account,
        fixture.funding_pczt.clone(),
    )
    .unwrap();
    let child = SigningRequest::new(
        RequestId::new([operation_tag.wrapping_add(1); 32]),
        crate::selected_network(),
        account,
        committed_child.to_vec(),
    )
    .unwrap();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([operation_tag; 32]),
        crate::selected_network(),
        account,
        vec![
            LogicalManifestChild::new(0, funding.request_id, funding.request_digest),
            LogicalManifestChild::new(1, child.request_id, child.request_digest),
        ],
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ],
        vec![LogicalManifestEdge::new(
            0,
            PoolId::Transparent,
            fixture.ephemeral_output_index,
            1,
            PoolId::Transparent,
            fixture.payment_input_index,
        )],
    )
    .unwrap();
    let operation_id = manifest.operation_id();
    let network = manifest.network();
    let account = manifest.account_commitment();
    let manifest_digest = manifest.digest();
    let round_zero = SigningRoundRequest::round_zero(
        manifest,
        vec![SigningRoundRequestChild::new(0, funding.clone())],
    )
    .unwrap();
    OwnedDependentRounds {
        round_zero,
        operation_id,
        network,
        account,
        manifest_digest,
        funding,
        child,
        fixture,
    }
}

impl IndependentRoundSequence {
    fn later(&self, round_index: u32, prefix: AcceptedPrefixDigest) -> SigningRoundRequest {
        let index = usize::try_from(round_index - 1).unwrap();
        SigningRoundRequest::later(
            self.operation_id,
            self.network,
            self.account,
            self.manifest_digest,
            round_index,
            prefix,
            vec![SigningRoundRequestChild::new(
                round_index,
                self.later[index].clone(),
            )],
        )
        .unwrap()
    }
}

impl IndependentRoundPair {
    fn later(&self, expected_prefix: AcceptedPrefixDigest) -> SigningRoundRequest {
        self.later_at(1, expected_prefix)
    }

    fn later_at(
        &self,
        round_index: u32,
        expected_prefix: AcceptedPrefixDigest,
    ) -> SigningRoundRequest {
        SigningRoundRequest::later(
            self.operation_id,
            self.network,
            self.account,
            self.manifest_digest,
            round_index,
            expected_prefix,
            vec![SigningRoundRequestChild::new(1, self.second.clone())],
        )
        .unwrap()
    }
}

fn independent_two_round_requests() -> IndependentRoundPair {
    let account = retained_round_fixture(RetainedRoundCase::Ordinary)
        .account
        .account_commitment;
    let requests = [0_usize, 1].map(|ordinal| {
        let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            ordinal,
            true,
            crate::selected_network(),
        )
        .unwrap();
        SigningRequest::new(
            RequestId::new([0xe0 + u8::try_from(ordinal).unwrap(); 32]),
            crate::selected_network(),
            account,
            fixture.signer_pczt,
        )
        .unwrap()
    });
    let [first, second] = requests;
    independent_round_pair(first, second)
}

fn independent_three_round_requests() -> IndependentRoundSequence {
    let account = retained_round_fixture(RetainedRoundCase::Ordinary)
        .account
        .account_commitment;
    let requests = [0_usize, 1, 2].map(|ordinal| {
        let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            ordinal,
            true,
            crate::selected_network(),
        )
        .unwrap();
        SigningRequest::new(
            RequestId::new([0xd0 + u8::try_from(ordinal).unwrap(); 32]),
            crate::selected_network(),
            account,
            fixture.signer_pczt,
        )
        .unwrap()
    });
    let [first, second, third] = requests;
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(*first.request_id.as_bytes()),
        first.network,
        first.account_commitment,
        vec![
            vault_protocol::logical_manifest::LogicalManifestChild::new(
                0,
                first.request_id,
                first.request_digest,
            ),
            vault_protocol::logical_manifest::LogicalManifestChild::new(
                1,
                second.request_id,
                second.request_digest,
            ),
            vault_protocol::logical_manifest::LogicalManifestChild::new(
                2,
                third.request_id,
                third.request_digest,
            ),
        ],
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
            LogicalManifestRound::new(2, 2, 3),
        ],
        vec![],
    )
    .unwrap();
    let operation_id = manifest.operation_id();
    let network = manifest.network();
    let account = manifest.account_commitment();
    let manifest_digest = manifest.digest();
    let round_zero =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, first)])
            .unwrap();
    IndependentRoundSequence {
        round_zero,
        operation_id,
        network,
        account,
        manifest_digest,
        later: [second, third],
    }
}

fn independent_round_pair(first: SigningRequest, second: SigningRequest) -> IndependentRoundPair {
    assert_eq!(first.network, second.network);
    assert_eq!(first.account_commitment, second.account_commitment);
    let manifest = LogicalSigningManifest::new(
        vault_protocol::logical_manifest::LogicalOperationId::new(*first.request_id.as_bytes()),
        first.network,
        first.account_commitment,
        vec![
            vault_protocol::logical_manifest::LogicalManifestChild::new(
                0,
                first.request_id,
                first.request_digest,
            ),
            vault_protocol::logical_manifest::LogicalManifestChild::new(
                1,
                second.request_id,
                second.request_digest,
            ),
        ],
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ],
        vec![],
    )
    .unwrap();
    let operation_id = manifest.operation_id();
    let network = manifest.network();
    let account = manifest.account_commitment();
    let digest = manifest.digest();
    let round_zero =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, first)])
            .unwrap();
    IndependentRoundPair {
        round_zero,
        operation_id,
        network,
        account,
        manifest_digest: digest,
        second,
    }
}

fn nfkd_hidden_two_round_requests(
    selection: &fixture_tests::InstalledSelection,
) -> IndependentRoundPair {
    let first = nfkd_hidden_request(selection);
    let seed = nfkd_seed();
    let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
        &seed,
        1,
        true,
        crate::selected_network(),
    )
    .unwrap();
    let second = SigningRequest::new(
        RequestId::new([0xc9; 32]),
        crate::selected_network(),
        selection.account_commitment,
        fixture.signer_pczt,
    )
    .unwrap();
    independent_round_pair(first, second)
}

fn linked_transparent_parent_split() -> SigningRoundRequest {
    let fixture = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent);
    let original = fixture.request;
    let manifest = original.manifest().unwrap();
    let manifest = LogicalSigningManifest::new(
        manifest.operation_id(),
        manifest.network(),
        manifest.account_commitment(),
        manifest.children().to_vec(),
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ],
        manifest.edges().to_vec(),
    )
    .unwrap();
    SigningRoundRequest::round_zero(
        manifest,
        vec![SigningRoundRequestChild::new(
            0,
            original.children()[0].request().clone(),
        )],
    )
    .unwrap()
}

fn arm_signing_pause() {
    let (state, _) = SIGNING_PAUSE
        .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    *state.lock().unwrap() = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
}

fn protocol_signature_locations(
    locations: &[vault_core::spend::SignatureLocation],
) -> Vec<(PoolId, u32)> {
    locations
        .iter()
        .map(|location| {
            let pool = match location.pool {
                vault_core::spend::ReviewPool::Transparent => PoolId::Transparent,
                vault_core::spend::ReviewPool::Sapling => PoolId::Sapling,
                vault_core::spend::ReviewPool::Orchard => PoolId::Orchard,
                vault_core::spend::ReviewPool::Ironwood => PoolId::Ironwood,
            };
            (pool, location.action_index)
        })
        .collect()
}

fn reviewing_owner_binding(handle: &RoundReviewHandle) -> RoundOwnerBinding {
    let session = crate::OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &session.state else {
        panic!("round owner")
    };
    let RoundSession::Active(active) = round.as_ref() else {
        panic!("active round")
    };
    let ActiveRoundPhase::Reviewing(reviewing) = &active.phase else {
        panic!("reviewing phase")
    };
    assert_eq!(reviewing.handle, handle.0);
    reviewing.binding
}

fn assert_response_locations(
    round_request: &SigningRoundRequest,
    approved: RoundOwnerBinding,
    global_ordinal: u32,
    child_request: &SigningRequest,
    expected: &[vault_core::spend::SignatureLocation],
) {
    let session = crate::OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &session.state else {
        panic!("round owner")
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!("responded phase")
    };
    let [child] = responded.value.response.response.response().children() else {
        panic!("one response child")
    };
    assert_eq!(responded.value.binding, approved);
    responded
        .value
        .response
        .response
        .response()
        .verify_binding(
            round_request,
            ReviewHash::new(*approved.review.as_bytes()),
            approved.prefix,
        )
        .unwrap();
    let [original] = round_request.children() else {
        panic!("one original child")
    };
    assert_eq!(original.global_ordinal(), global_ordinal);
    assert_eq!(original.request(), child_request);
    let actual = child
        .signatures()
        .iter()
        .map(|signature| (signature.pool, signature.action_index))
        .collect::<Vec<_>>();
    assert_eq!(actual, protocol_signature_locations(expected));
    assert!(
        child
            .signatures()
            .iter()
            .all(|signature| signature.signature != [0; 64])
    );
}

fn run_owned_dependent_positive(
    selection: &fixture_tests::InstalledSelection,
    seed: &[u8],
    operation_tag: u8,
) {
    let generated =
        build_owned_round_tex_fixture_for_seed_and_network(seed, crate::selected_network())
            .unwrap();
    let committed_child = generated.payment_pczt.clone();
    let requests = owned_dependent_rounds(
        generated,
        selection.account_commitment,
        &committed_child,
        operation_tag,
    );
    let first_request = requests.round_zero.clone();
    let first = prepare_round_zero(
        first_request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first_review = review(first.review()).unwrap();
    assert!(first_review.verified_intermediates().is_empty());
    let first_binding = first_review.review_binding();
    let first_approved = reviewing_owner_binding(first.review());
    drop(first_review);
    let first_response = finish(
        approve(first.review(), first_binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    assert_response_locations(
        &first_request,
        first_approved,
        0,
        &requests.funding,
        &requests.fixture.funding_signature_locations,
    );
    let expected_prefix = {
        let viewing = viewing_api::owner().lock().unwrap();
        AcceptedPrefixDigest::new(
            viewing
                .round
                .accepted
                .as_ref()
                .unwrap()
                .accepted
                .prefix
                .digest(),
        )
    };
    let second_request = requests.later(expected_prefix);
    let second = prepare_next_request_through_intake(&second_request);
    assert_eq!(second.terminal_cancel(), first.terminal_cancel());
    assert!(redisplay(&first_response).is_err());
    let second_review = review(second.review()).unwrap();
    let [intermediate] = second_review.verified_intermediates() else {
        panic!("one owned dependency")
    };
    assert_eq!(intermediate.parent_ordinal(), 0);
    assert_eq!(intermediate.pool(), PoolId::Transparent);
    assert_eq!(
        intermediate.action_index(),
        requests.fixture.ephemeral_output_index
    );
    assert_eq!(
        intermediate.value_zat(),
        requests.fixture.ephemeral_value_zat
    );
    if let Some(path) = std::env::var_os("VAULT_OWNED_TRANSPARENT_ROUND_REVIEW_EXPORT_PATH") {
        let path = std::path::PathBuf::from(path);
        std::fs::write(&path, second_review.review_json()).unwrap();
        std::fs::write(
            path.with_extension("request.cbor"),
            second_request.encode().unwrap(),
        )
        .unwrap();
        let account = viewing_api::snapshot()
            .unwrap()
            .identity
            .account_export()
            .unwrap();
        std::fs::write(
            path.with_extension("account.cbor"),
            vault_protocol::Message::AccountExport(account)
                .encode()
                .unwrap(),
        )
        .unwrap();
    }
    let second_binding = second_review.review_binding();
    let second_approved = reviewing_owner_binding(second.review());
    drop(second_review);
    let second_lease = approve(second.review(), second_binding).unwrap().lease;
    let second_response = finish(second_lease, selection.payload.as_slice())
        .unwrap()
        .response;
    assert_response_locations(
        &second_request,
        second_approved,
        1,
        &requests.child,
        &requests.fixture.payment_signature_locations,
    );
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let successor = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(successor.accepted.binding.request.round_index, 1);
        assert_eq!(successor.generation, selection.generation);
        assert_eq!(successor.terminal_cancel, first.terminal_cancel().0);
    }
    assert!(redisplay(&second_response).is_ok());
    terminal_cancel(second.terminal_cancel()).unwrap();
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    assert!(viewing.round.closing.is_none());
}

fn wait_for_signing_pause() {
    let (state, wake) = SIGNING_PAUSE.get().unwrap();
    let mut state = state.lock().unwrap();
    while !state.reached {
        state = wake.wait(state).unwrap();
    }
}

fn release_signing_pause() {
    let (state, wake) = SIGNING_PAUSE.get().unwrap();
    state.lock().unwrap().released = true;
    wake.notify_all();
}

fn prepare_next_request_through_intake(request: &SigningRoundRequest) -> RoundBegin {
    let scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    intake_tests::complete_intake(scan.scan, request)
}

struct ExactPredecessorSnapshot {
    accepted: Arc<AcceptedLogicalPrefix>,
    response: Arc<RoundResponsePayload>,
    selected_identity: Arc<VaultProcessViewingIdentity>,
    request_retire: VaultNativeToken,
    terminal_cancel: VaultNativeToken,
    acknowledgement: VaultNativeToken,
    generation: u64,
    origin: viewing_api::SelectedOrigin,
    delivery: RoundDeliveryState,
    binding: RoundOwnerBinding,
}

fn exact_predecessor_snapshot() -> ExactPredecessorSnapshot {
    let viewing = viewing_api::owner().lock().unwrap();
    let accepted = viewing.round.accepted.as_ref().unwrap();
    let selected_identity = accepted.selected_identity.as_ref().unwrap();
    let session = crate::OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &session.state else {
        panic!("round predecessor")
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!("responded predecessor")
    };
    assert!(Arc::ptr_eq(&accepted.accepted, &responded.published));
    ExactPredecessorSnapshot {
        accepted: Arc::clone(&accepted.accepted),
        response: Arc::clone(&responded.value.response),
        selected_identity: Arc::clone(selected_identity),
        request_retire: responded.value.request_retire.clone(),
        terminal_cancel: responded.value.terminal_cancel.clone(),
        acknowledgement: responded.value.acknowledgement.clone(),
        generation: accepted.generation,
        origin: accepted.origin,
        delivery: accepted.delivery,
        binding: responded.value.binding,
    }
}

fn assert_exact_accepted_owner(snapshot: &ExactPredecessorSnapshot) {
    let viewing = viewing_api::owner().lock().unwrap();
    let accepted = viewing.round.accepted.as_ref().unwrap();
    assert!(Arc::ptr_eq(&accepted.accepted, &snapshot.accepted));
    assert!(
        accepted
            .selected_identity
            .as_ref()
            .is_some_and(|identity| Arc::ptr_eq(identity, &snapshot.selected_identity))
    );
    assert_eq!(accepted.request_retire, snapshot.request_retire);
    assert_eq!(accepted.terminal_cancel, snapshot.terminal_cancel);
    assert_eq!(accepted.generation, snapshot.generation);
    assert_eq!(accepted.origin, snapshot.origin);
    assert_eq!(accepted.delivery, snapshot.delivery);
    assert!(viewing.round.closing.is_none());
}

fn assert_exact_predecessor(snapshot: &ExactPredecessorSnapshot) {
    assert_exact_accepted_owner(snapshot);
    let session = crate::OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &session.state else {
        panic!("round predecessor")
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!("responded predecessor")
    };
    assert!(Arc::ptr_eq(&responded.published, &snapshot.accepted));
    assert!(Arc::ptr_eq(&responded.value.response, &snapshot.response));
    assert_eq!(responded.value.request_retire, snapshot.request_retire);
    assert_eq!(responded.value.terminal_cancel, snapshot.terminal_cancel);
    assert_eq!(responded.value.acknowledgement, snapshot.acknowledgement);
    assert_eq!(responded.value.generation, snapshot.generation);
    assert_eq!(responded.value.binding, snapshot.binding);
}

fn try_next_request_through_intake(
    request: &SigningRoundRequest,
) -> Result<RoundHiddenOutcome, VaultNativeStatus> {
    let scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    intake_tests::feed(&scan.scan, request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    acknowledge_hidden(&hidden)
}

fn publish_round_zero_predecessor(
    selection: &fixture_tests::InstalledSelection,
    request: SigningRoundRequest,
) -> (RoundBegin, RoundResponseHandle) {
    let begun = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    (begun, response)
}

fn arm_redisplay_pause() {
    let (state, _) = REDISPLAY_PAUSE
        .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    *state.lock().unwrap() = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
}

fn wait_for_redisplay_pause() {
    let (state, wake) = REDISPLAY_PAUSE.get().unwrap();
    let mut state = state.lock().unwrap();
    while !state.reached {
        state = wake.wait(state).unwrap();
    }
}

fn release_redisplay_pause() {
    let (state, wake) = REDISPLAY_PAUSE.get().unwrap();
    state.lock().unwrap().released = true;
    wake.notify_all();
}

fn arm_cleanup_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, _) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    *state.lock().unwrap() = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
}

fn wait_for_cleanup_pause(
    pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
) {
    let (state, wake) = pause.get().unwrap();
    let mut state = state.lock().unwrap();
    while !state.reached {
        state = wake.wait(state).unwrap();
    }
}

fn release_cleanup_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, wake) = pause.get().unwrap();
    state.lock().unwrap().released = true;
    wake.notify_all();
}

fn reset_worker_drain_probe() {
    WORKER_PAYLOAD_PROBES.with(|count| assert_eq!(count.replace(0), 0));
    WORKER_DRAIN_VIOLATIONS.with(|count| count.set(0));
}

fn assert_worker_payloads_drained_before_claim() {
    WORKER_PAYLOAD_PROBES.with(|count| assert_eq!(count.get(), 0));
    WORKER_DRAIN_VIOLATIONS.with(|count| assert_eq!(count.get(), 0));
}

fn publish_base_response(
    final_round: bool,
) -> (
    RoundBegin,
    RoundResponseHandle,
    std::sync::Weak<RoundResponsePayload>,
) {
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let request = if final_round {
        fixture.request
    } else {
        let child = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xd0; 32]),
            child.network,
            child.account_commitment,
            child.pczt().to_vec(),
        )
        .unwrap();
        nonfinal_first_round(child, &future)
    };
    let begun = prepare_round_zero(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let weak = {
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round owner")
        };
        let RoundSession::Responded(value) = round.as_ref() else {
            panic!("responded phase")
        };
        Arc::downgrade(&value.value.response)
    };
    (begun, response, weak)
}

#[test]
fn next_request_final_response_is_retained_until_terminal_cancel() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    assert_eq!(review.fee_zat(), fixture.fee_zat);
    assert_eq!(review.total_leaving_zat(), fixture.total_leaving_zat);
    assert!(!review.review_payload().is_empty());
    let binding = review.review_binding();
    drop(review);
    let lease = approve(begun.review(), binding).unwrap().lease;
    let response = finish(lease, &selection.payload).unwrap().response;
    assert!(!redisplay(&response).unwrap().metadata().is_empty());
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    drop(viewing);
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
}

#[test]
fn response_frames_are_indexed_deterministic_and_not_retained_as_a_list() {
    let _guard = crate::lock_process_owner_for_test();
    let (begun, response, _) = publish_base_response(true);
    let metadata = redisplay(&response).unwrap();
    let value: serde_json::Value = serde_json::from_slice(metadata.metadata()).unwrap();
    assert!(value.get("frames").is_none());
    let count = value["frameCount"].as_u64().unwrap() as usize;
    let max_side = value["maxSide"].as_u64().unwrap() as usize;
    assert!((1..=12).contains(&count));
    drop(metadata);

    let first = response_frame(&response, 0).unwrap();
    assert_eq!(first.index(), 0);
    assert_eq!(first.frame_count(), count);
    assert!(first.side() <= max_side);
    assert_eq!(first.modules().len(), first.side() * first.side());
    assert!(
        first
            .modules()
            .iter()
            .all(|value| *value == b'0' || *value == b'1')
    );
    let first_modules = first.modules().to_vec();
    drop(first);
    assert_eq!(
        response_frame(&response, 0).unwrap().modules(),
        first_modules
    );

    let last = response_frame(&response, count - 1).unwrap();
    assert_eq!(last.index(), count - 1);
    assert_eq!(last.frame_count(), count);
    assert!(last.side() <= max_side);
    drop(last);
    // Every slot of the schedule Rust sends: the coarser cycles, then the primary
    // cycle's repair tail. The slot after it is refused.
    let coarser: Vec<usize> = value["coarserFrameCounts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|count| count.as_u64().unwrap() as usize)
        .collect();
    let repair = value["repairFrameCount"].as_u64().unwrap() as usize;
    let cycles = coarser
        .iter()
        .flat_map(|&cycle| std::iter::repeat_n(cycle, cycle));
    let mut index = count;
    for cycle_count in cycles.chain(std::iter::repeat_n(count, repair)) {
        let shown = response_frame(&response, index).unwrap();
        assert_eq!(shown.index(), index);
        assert_eq!(shown.frame_count(), cycle_count);
        index += 1;
    }
    assert!(index > count);
    assert!(matches!(
        response_frame(&response, index),
        Err(VaultNativeStatus::InvalidInput)
    ));
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn authorization_rollback_restores_round_review_with_a_fresh_lease() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let first = approve(begun.review(), binding).unwrap().lease;
    let stale = RoundLease(first.0.clone());

    rollback_authorization(first).unwrap();
    let second = approve(begun.review(), binding).unwrap().lease;
    assert_ne!(second.0, stale.0);
    assert_eq!(
        rollback_authorization(stale),
        Err(VaultNativeStatus::InvalidLease)
    );
    rollback_authorization(second).unwrap();
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
}

#[test]
fn delivery_loss_counts_detached_response_until_public_terminal_retry() {
    let _guard = crate::lock_process_owner_for_test();
    let (begun, response, weak) = publish_base_response(false);
    arm_cleanup_pause(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
    let lost = std::thread::spawn(move || mark_delivery_lost(&response));
    wait_for_cleanup_pause(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
    assert!(weak.upgrade().is_some());
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Pending)
    );
    release_cleanup_pause(&DELIVERY_LOSS_RETIREMENT_DROP_PAUSE);
    assert_eq!(
        lost.join().unwrap().unwrap(),
        RoundDeliveryState::DeliveryLost
    );
    assert!(weak.upgrade().is_none());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn delivery_loss_fault_precedes_pending_or_detached_owner_mutation() {
    let _guard = crate::lock_process_owner_for_test();
    for worker_pending in [true, false] {
        let (begun, response, weak) = publish_base_response(false);
        let snapshot = worker_pending.then(|| redisplay(&response).unwrap());
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.round.set_worker_fault_for_test(true);
        }
        let mut wrong = response.clone();
        wrong.acknowledgement.bytes[0] ^= 1;
        assert_eq!(
            mark_delivery_lost(&wrong),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            mark_delivery_lost(&response),
            Err(VaultNativeStatus::Internal)
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert_eq!(
                viewing.round.accepted.as_ref().unwrap().delivery,
                RoundDeliveryState::AwaitingExplicitAcknowledgement
            );
            viewing.round.set_worker_fault_for_test(false);
        }
        if worker_pending {
            assert_eq!(
                mark_delivery_lost(&response),
                Err(VaultNativeStatus::Pending)
            );
            assert_eq!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .delivery,
                RoundDeliveryState::DeliveryLost
            );
            drop(snapshot);
        }
        assert_eq!(
            mark_delivery_lost(&response).unwrap(),
            RoundDeliveryState::DeliveryLost
        );
        assert!(weak.upgrade().is_none());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

#[test]
fn delivery_loss_is_not_repairable_by_late_acknowledgement() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::SelfPayment);
    let child = fixture.request.children()[0].request().clone();
    let future = SigningRequest::new(
        RequestId::new([0xca; 32]),
        child.network,
        child.account_commitment,
        child.pczt().to_vec(),
    )
    .unwrap();
    let begun = prepare_round_zero(
        nonfinal_first_round(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        &selection.payload,
    )
    .unwrap()
    .response;
    assert_eq!(
        mark_delivery_lost(&response).unwrap(),
        RoundDeliveryState::DeliveryLost
    );
    assert!(redisplay(&response).is_err());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn redisplay_snapshot_must_drain_before_delivery_loss_completes() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    let binding = review.review_binding();
    drop(review);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let snapshot = redisplay(&response).unwrap();
    assert!(!snapshot.metadata().is_empty());
    assert_eq!(
        mark_delivery_lost(&response),
        Err(VaultNativeStatus::Pending)
    );
    drop(snapshot);
    assert_eq!(
        mark_delivery_lost(&response).unwrap(),
        RoundDeliveryState::DeliveryLost
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn revoked_redisplay_drops_its_response_reference_before_worker_drain() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    let binding = review.review_binding();
    drop(review);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    arm_redisplay_pause();
    let worker = std::thread::spawn(move || {
        reset_worker_drain_probe();
        let result = redisplay(&response);
        assert_worker_payloads_drained_before_claim();
        result
    });
    wait_for_redisplay_pause();
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    release_redisplay_pause();
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    conceal_request(begun.request_retire()).unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn revoked_indexed_frame_erases_before_worker_drain_and_cannot_publish() {
    let _guard = crate::lock_process_owner_for_test();
    let (begun, response, _) = publish_base_response(true);
    arm_redisplay_pause();
    let worker = std::thread::spawn(move || {
        reset_worker_drain_probe();
        let result = response_frame(&response, 0);
        assert_worker_payloads_drained_before_claim();
        result
    });
    wait_for_redisplay_pause();
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    release_redisplay_pause();
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    conceal_request(begun.request_retire()).unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn terminal_cancel_escalates_request_retirement_after_response_snapshot_drains() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let child = fixture.request.children()[0].request().clone();
    let future = SigningRequest::new(
        RequestId::new([0xcf; 32]),
        child.network,
        child.account_commitment,
        child.pczt().to_vec(),
    )
    .unwrap();
    let begun = prepare_round_zero(
        nonfinal_first_round(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(begun.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let display_snapshot = redisplay(&response).unwrap();
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    let address = crate::vault_address_scan_begin();
    assert_eq!(address.status, VaultNativeStatus::Ok);
    let mut wrong = begun.terminal_cancel().clone();
    wrong.0.bytes[0] ^= 1;
    assert_eq!(
        terminal_cancel(&wrong),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_some()
    );
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Pending)
    );
    drop(display_snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert!(viewing.round.closing.is_none());
    }
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Address(_)
    ));
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(
        crate::vault_native_cancel_handle(address.lease),
        VaultNativeStatus::Ok
    );
    let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
    let retry = prepare_round_zero(
        retry.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(retry.terminal_cancel()).unwrap();
}

#[test]
fn pending_hidden_selection_cannot_cross_round_admission() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let pending = crate::vault_passphrase_context_begin();
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    assert_eq!(
        unsafe {
            crate::vault_passphrase_context_submit(
                pending.context.clone(),
                std::ptr::null(),
                0,
                std::ptr::null(),
                0,
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        unsafe {
            crate::vault_custody_passphrase_context_prepare(
                pending.context.clone(),
                selection.payload.as_ptr(),
                selection.payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    assert!(matches!(
        prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        ),
        Err(VaultNativeStatus::Pending)
    ));
    assert_eq!(
        crate::vault_passphrase_context_cancel(pending.context),
        VaultNativeStatus::Ok
    );
}

#[test]
fn narrowed_sapling_refusals_preserve_their_native_causes() {
    assert_eq!(
        map_prepare(
            vault_core::signing_round_verification::SigningRoundPrepareError::ExternalSaplingRecipient
        ),
        VaultNativeStatus::ExternalSaplingRecipient
    );
    assert_eq!(
        map_prepare(
            vault_core::signing_round_verification::SigningRoundPrepareError::SaplingNewFunds
        ),
        VaultNativeStatus::SaplingNewFunds
    );
}

#[test]
fn orchard_inflow_preserves_its_native_refusal_before_approval() {
    assert_eq!(
        map_prepare(
            vault_core::signing_round_verification::SigningRoundPrepareError::OrchardInflow
        ),
        VaultNativeStatus::OrchardInflow
    );
    assert_ne!(
        VaultNativeStatus::OrchardInflow,
        VaultNativeStatus::InvalidInput
    );
}

#[test]
fn round_zero_refusal_checks_identity_before_closed_continuation() {
    assert_eq!(VaultNativeStatus::RoundContinuationUnavailable as u32, 26);
    assert_eq!(
        map_prepare(vault_core::signing_round_verification::SigningRoundPrepareError::NotRoundZero),
        VaultNativeStatus::RoundContinuationUnavailable
    );
    assert_eq!(
        map_prepare(vault_core::signing_round_verification::SigningRoundPrepareError::Binding),
        VaultNativeStatus::BindingMismatch
    );
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let requests = independent_two_round_requests();
    let foreign_network = match crate::selected_network() {
        NetworkId::Mainnet => NetworkId::Testnet,
        NetworkId::Testnet => NetworkId::Mainnet,
    };
    let foreign_child = SigningRequest::new(
        requests.second.request_id,
        foreign_network,
        requests.account,
        requests.second.pczt().to_vec(),
    )
    .unwrap();
    let foreign_network_next = SigningRoundRequest::later(
        requests.operation_id,
        foreign_network,
        requests.account,
        requests.manifest_digest,
        1,
        AcceptedPrefixDigest::new([0x90; 32]),
        vec![SigningRoundRequestChild::new(1, foreign_child)],
    )
    .unwrap();
    assert!(matches!(
        prepare_round_zero(
            foreign_network_next,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        ),
        Err(VaultNativeStatus::NetworkMismatch)
    ));

    let requests = independent_two_round_requests();
    let foreign_account = AccountCommitment([0x42; 32]);
    assert_ne!(foreign_account, requests.account);
    let foreign_child = SigningRequest::new(
        requests.second.request_id,
        requests.network,
        foreign_account,
        requests.second.pczt().to_vec(),
    )
    .unwrap();
    let foreign_account_next = SigningRoundRequest::later(
        requests.operation_id,
        requests.network,
        foreign_account,
        requests.manifest_digest,
        1,
        AcceptedPrefixDigest::new([0x90; 32]),
        vec![SigningRoundRequestChild::new(1, foreign_child)],
    )
    .unwrap();
    assert!(matches!(
        prepare_round_zero(
            foreign_account_next,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        ),
        Err(VaultNativeStatus::BindingMismatch)
    ));

    let requests = independent_two_round_requests();
    let next = requests.later(AcceptedPrefixDigest::new([0x91; 32]));
    assert!(matches!(
        prepare_round_zero(
            next,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        ),
        Err(VaultNativeStatus::RoundContinuationUnavailable)
    ));
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
}

#[test]
fn prepare_resource_limit_is_typed_and_releases_its_exact_owner() {
    reset_worker_drain_probe();
    assert_eq!(
        map_finish(vault_store::native_operation::SigningRoundFinishError::ResourceLimit),
        VaultNativeStatus::ResourceLimit
    );
    assert_eq!(
        map_projection(
            vault_core::signing_round_verification::SigningRoundProjectionError::ResourceLimit
        ),
        VaultNativeStatus::ResourceLimit
    );
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let tiny_review = SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 1, 64).unwrap();
    assert!(matches!(
        prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            tiny_review,
        ),
        Err(VaultNativeStatus::ResourceLimit)
    ));
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_count(), 0);
    drop(viewing);
    assert_worker_payloads_drained_before_claim();

    let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        retry.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert_worker_payloads_drained_before_claim();
}

#[test]
fn conceal_and_terminal_cancel_tokens_are_not_interchangeable() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(
        conceal_request(&RoundRequestRetireToken(begun.terminal_cancel().0.clone())),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(
        terminal_cancel(&RoundTerminalCancelToken(begun.request_retire().0.clone())),
        Err(VaultNativeStatus::InvalidHandle)
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn final_helper_remains_a_real_round_zero_request() {
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let child = fixture.request.children()[0].request().clone();
    assert_eq!(final_one_child_round(child).round_index(), 0);
}

pub(super) fn install_one_time_testnet_selection() -> fixture_tests::InstalledSelection {
    let selection = install_base_selection();
    let generation = [1; 32];
    // SAFETY: Public fixture generation and payload buffers remain readable
    // for each synchronous native call; activation uses the production flow.
    let switch =
        crate::network_api::begin_with_verified_fixture(NetworkId::Testnet as u32, &generation);
    assert_eq!(switch.status, VaultNativeStatus::Ok);
    assert_eq!(
        unsafe {
            crate::vault_network_switch_prepare(
                switch.token.clone(),
                selection.payload.as_ptr(),
                selection.payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_network_switch_commit(switch.token),
        VaultNativeStatus::Ok
    );
    selection
}

#[test]
fn one_time_policy_off_rejects_receive_refund_and_mixed_before_round_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    for bytes in [
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.cbor").as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.receive.cbor")
            .as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.refund.cbor").as_slice(),
    ] {
        let vault_protocol::Message::SigningRoundRequest(round) =
            vault_protocol::Message::decode_for_ur_type(
                vault_protocol::UrMessageType::RoundRequest.as_str(),
                bytes,
            )
            .unwrap()
        else {
            panic!("public payment")
        };
        let child = current_public_request(round.children()[0].request());
        let result = prepare_round_zero(
            final_one_child_round(child),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        );
        assert!(matches!(
            result,
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        ));
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
    }
}

#[test]
fn one_time_typed_round_hidden_ack_preserves_disabled_status_without_review_or_qr() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    let standard = retained_round_fixture(RetainedRoundCase::Ordinary)
        .request
        .children()[0]
        .request()
        .clone();
    for bytes in [
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.cbor").as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.receive.cbor")
            .as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.refund.cbor").as_slice(),
    ] {
        let vault_protocol::Message::SigningRoundRequest(round) =
            vault_protocol::Message::decode_for_ur_type(
                vault_protocol::UrMessageType::RoundRequest.as_str(),
                bytes,
            )
            .unwrap()
        else {
            panic!("public one-time child")
        };
        let child = current_public_request(round.children()[0].request());
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([0x71; 32]),
            child.network,
            child.account_commitment,
            vec![
                LogicalManifestChild::new(0, standard.request_id, standard.request_digest),
                LogicalManifestChild::new(1, child.request_id, child.request_digest),
            ],
            vec![LogicalManifestRound::new(0, 0, 2)],
            vec![],
        )
        .unwrap();
        let batch = SigningRoundRequest::round_zero(
            manifest,
            vec![
                SigningRoundRequestChild::new(0, standard.clone()),
                SigningRoundRequestChild::new(1, child.clone()),
            ],
        )
        .unwrap();
        for request in [final_one_child_round(child), batch] {
            let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, 200).unwrap();
            let fragments = (0..encoder.fragment_count())
                .map(|_| encoder.next_fragment().unwrap())
                .collect::<Vec<_>>();
            let neutral = crate::vault_unified_scan_begin();
            assert_eq!(neutral.status, VaultNativeStatus::Ok);
            let adopted = adopt_unified_first(neutral.lease, &fragments[0]);
            assert_eq!(adopted.status, VaultNativeStatus::Pending);
            for fragment in &fragments[1..] {
                // SAFETY: Each public fragment remains readable for this synchronous call.
                let result = unsafe {
                    crate::vault_round_scan_frame(
                        adopted.scan.clone(),
                        fragment.as_ptr(),
                        fragment.len(),
                    )
                };
                assert!(matches!(
                    result.status,
                    VaultNativeStatus::Pending | VaultNativeStatus::Ok
                ));
            }
            assert_eq!(
                crate::vault_round_scan_status(adopted.scan.clone()).phase,
                3
            );
            let hidden = crate::vault_round_camera_stopped(adopted.scan);
            assert_eq!(hidden.status, VaultNativeStatus::Ok);
            let denied = crate::vault_round_acknowledge_hidden(hidden.hidden.clone());
            assert_eq!(denied.status as u32, 21);
            assert_eq!(
                denied.status,
                VaultNativeStatus::OneTimeAddressVerificationDisabled
            );
            assert_eq!(denied.outcome, 0);
            assert_eq!(denied.review.bytes, [0; 32]);
            assert_eq!(denied.request_retire.bytes, [0; 32]);
            assert_eq!(denied.terminal_cancel.bytes, [0; 32]);
            assert_eq!(denied.response.display.bytes, [0; 32]);
            assert_eq!(denied.response.acknowledgement.bytes, [0; 32]);

            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Idle
            ));
            let review = crate::vault_custody_round_review(denied.review.clone());
            assert_eq!(review.status, VaultNativeStatus::InvalidHandle);
            assert!(review.review_json.data.is_null());
            assert_eq!(review.review_json.len, 0);
            let observed = [0; 32];
            // SAFETY: The test-owned binding remains readable for this synchronous call.
            let approval = unsafe {
                crate::vault_round_approve(denied.review, observed.as_ptr(), observed.len())
            };
            assert_eq!(approval.status, VaultNativeStatus::InvalidHandle);
            assert_eq!(approval.lease.bytes, [0; 32]);
            let frame = crate::vault_round_response_frame(denied.response, 0);
            assert_eq!(frame.status, VaultNativeStatus::ViewingStale);
            assert!(frame.modules.data.is_null());
            assert_eq!(
                (frame.modules.len, frame.frame_count, frame.side),
                (0, 0, 0)
            );
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.accepted.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
            drop(viewing);
            for enabled in [1, 0] {
                assert_eq!(
                    crate::vault_one_time_address_verification_policy_set(enabled),
                    VaultNativeStatus::Ok
                );
                let stale = crate::vault_round_acknowledge_hidden(hidden.hidden.clone());
                assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
                assert_eq!(stale.outcome, 0);
                assert_eq!(stale.review.bytes, [0; 32]);
                assert_eq!(stale.response.display.bytes, [0; 32]);
            }
            assert_fresh_neutral_admission();
        }
    }
}

#[test]
fn one_time_policy_off_rejects_later_member_after_standard_member() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    let standard = retained_round_fixture(RetainedRoundCase::Ordinary)
        .request
        .children()[0]
        .request()
        .clone();
    let vault_protocol::Message::SigningRoundRequest(round) =
        vault_protocol::Message::decode_for_ur_type(
            vault_protocol::UrMessageType::RoundRequest.as_str(),
            include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.cbor"),
        )
        .unwrap()
    else {
        panic!("public later child")
    };
    let later = current_public_request(round.children()[0].request());
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0x71; 32]),
        later.network,
        later.account_commitment,
        vec![
            LogicalManifestChild::new(0, standard.request_id, standard.request_digest),
            LogicalManifestChild::new(1, later.request_id, later.request_digest),
        ],
        vec![LogicalManifestRound::new(0, 0, 2)],
        vec![],
    )
    .unwrap();
    let request = SigningRoundRequest::round_zero(
        manifest,
        vec![
            SigningRoundRequestChild::new(0, standard),
            SigningRoundRequestChild::new(1, later),
        ],
    )
    .unwrap();
    assert!(matches!(
        prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
    ));
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
}

#[test]
fn one_time_policy_mutation_rejected_during_first_round_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    assert_eq!(
        crate::vault_one_time_address_verification_policy_set(1),
        VaultNativeStatus::Ok
    );
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
    }
    assert_eq!(
        crate::vault_one_time_address_verification_policy_set(0),
        VaultNativeStatus::Pending
    );
    assert!(crate::one_time_policy::POLICY.enabled());
    assert!(review(begun.review()).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert_eq!(
        crate::vault_one_time_address_verification_policy_set(0),
        VaultNativeStatus::Ok
    );
}

#[test]
fn one_time_mixed_round_projects_sources_and_verifies_the_native_response() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(
        crate::vault_one_time_address_verification_policy_set(1),
        VaultNativeStatus::Ok
    );
    let selection = install_one_time_testnet_selection();
    let selected = crate::viewing_api::snapshot().unwrap();
    let vault_protocol::Message::SigningRoundRequest(round) =
        vault_protocol::Message::decode_for_ur_type(
            vault_protocol::UrMessageType::RoundRequest.as_str(),
            include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.cbor"),
        )
        .unwrap()
    else {
        panic!("public one-time request");
    };
    let child = current_public_request(round.children()[0].request());
    assert_eq!(child.network, crate::selected_network());
    assert_eq!(
        child.account_commitment,
        selected
            .identity
            .signing_account()
            .account_context()
            .account_commitment()
    );
    let request = final_one_child_round(child);
    let identity = &selected.identity;
    let peer = vault_core::signing_round_verification::prepare_round_zero(
        identity.signing_account(),
        SpendPolicy::provisional(crate::selected_network()),
        request.clone(),
        limits(),
    )
    .unwrap();
    let begun = prepare_round_zero(
        request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let json: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    let inputs = json["content"]["members"][0]["review"]["inputs"]
        .as_array()
        .unwrap();
    assert_eq!(
        inputs
            .iter()
            .map(|i| i["address_source"].as_str().unwrap())
            .collect::<Vec<_>>(),
        ["refund", "one_time", "standard"]
    );
    if let Some(path) = std::env::var_os("VAULT_OTIVK_ROUND_REVIEW_EXPORT_PATH") {
        let path = std::path::PathBuf::from(path);
        std::fs::write(&path, snapshot.review_json()).unwrap();
        std::fs::write(
            path.with_extension("account.cbor"),
            vault_protocol::Message::AccountExport(identity.account_export().unwrap())
                .encode()
                .unwrap(),
        )
        .unwrap();
        std::fs::write(
            path.with_extension("request.cbor"),
            request.encode().unwrap(),
        )
        .unwrap();
    }
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let canonical = {
        let owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner");
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("response");
        };
        assert_eq!(
            responded.value.response.response.response().children()[0]
                .signatures()
                .len(),
            3
        );
        responded
            .value
            .response
            .response
            .canonical_response()
            .to_vec()
    };
    peer.verify_response(&canonical).unwrap();
    assert!(redisplay(&response).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert!(redisplay(&response).is_err());
}

#[test]
fn retained_base_fixtures_complete_with_exact_native_review_facts() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let mut cases = vec![
            RetainedRoundCase::Ordinary,
            RetainedRoundCase::SelfPayment,
            RetainedRoundCase::MaximumNoChange,
            RetainedRoundCase::OrdinaryTransparentInput,
            RetainedRoundCase::EphemeralRefundShielding,
            RetainedRoundCase::LinkedTransparentParent,
        ];
        if network == NetworkId::Testnet {
            cases.push(RetainedRoundCase::LinkedShieldedParent);
        }
        for case in cases {
            let _guard = crate::lock_process_owner_for_test();
            // Choose the fixture network only after the shared owner was reset.
            let selection = if network == NetworkId::Testnet {
                install_one_time_testnet_selection()
            } else {
                install_base_selection()
            };
            assert_eq!(crate::selected_network(), network);
            let selected = crate::viewing_api::snapshot().unwrap();
            let account_commitment = selected
                .identity
                .signing_account()
                .account_context()
                .account_commitment();
            let fixture = retained_round_fixture(case);
            assert!(!fixture.label.is_empty());
            assert_eq!(fixture.network, crate::selected_network());
            assert_eq!(fixture.account.account_commitment, account_commitment);
            assert_eq!(
                selection.material.protected_payload().unwrap().as_slice(),
                selection.payload.as_slice()
            );
            let begun = prepare_round_zero(
                fixture.request,
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            assert_eq!(snapshot.fee_zat(), fixture.fee_zat);
            assert_eq!(snapshot.total_leaving_zat(), fixture.total_leaving_zat);
            if let Some(expected) = fixture.pools {
                assert_eq!(snapshot.pools().len(), expected.len());
                for (actual, expected) in snapshot.pools().iter().zip(expected) {
                    assert_eq!(actual.pool(), expected.pool);
                    assert_eq!(actual.input_zat(), expected.input_zat);
                    assert_eq!(actual.owned_output_zat(), expected.owned_output_zat);
                    assert_eq!(actual.external_output_zat(), expected.external_output_zat);
                    assert_eq!(actual.net_zat(), expected.net_zat);
                }
            }
            if let Some(expected) = fixture.intermediate {
                assert_eq!(snapshot.verified_intermediates().len(), 1);
                let actual = snapshot.verified_intermediates()[0];
                assert_eq!(actual.parent_ordinal(), expected.parent_ordinal);
                assert_eq!(actual.pool(), expected.pool);
                assert_eq!(actual.action_index(), expected.action_index);
                assert_eq!(actual.value_zat(), expected.value_zat);
            } else {
                assert!(snapshot.verified_intermediates().is_empty());
            }
            let binding = snapshot.review_binding();
            drop(snapshot);
            let response = finish(
                approve(begun.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            assert!(!redisplay(&response).unwrap().metadata().is_empty());
            terminal_cancel(begun.terminal_cancel()).unwrap();
        }
    }
}

#[test]
fn empty_and_nfkd_hidden_selections_finish_through_the_selected_context() {
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_empty_hidden_selection();
        assert!(selection.hidden_context.is_some());
        let child = retained_round_fixture(RetainedRoundCase::Ordinary)
            .request
            .children()[0]
            .request()
            .clone();
        let begun = prepare_round_zero(
            final_one_child_round(child),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert!(redisplay(&response).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        assert!(selection.hidden_context.is_some());
        let request = final_one_child_round(nfkd_hidden_request(&selection));
        let begun = prepare_round_zero(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert!(redisplay(&response).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

#[test]
fn terminal_cancel_revokes_before_review_worker_drains() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Pending)
    );
    assert!(matches!(
        review(begun.review()),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert!(viewing_api::owner().lock().unwrap().round.closing.is_some());
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert!(viewing_api::owner().lock().unwrap().round.closing.is_none());
}

#[test]
fn detached_retirement_blocks_other_cleanup_until_its_payload_drops() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    reset_worker_drain_probe();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    drop(review(begun.review()).unwrap());
    let detached = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let mut session = OWNER.get().unwrap().lock().unwrap();
        retire_for_request_loss(&mut viewing, &mut session).unwrap()
    };
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    let mut wrong = begun.request_retire().clone();
    wrong.0.bytes[0] ^= 1;
    assert_eq!(
        conceal_request(&wrong),
        Err(VaultNativeStatus::InvalidHandle)
    );
    drop(detached);
    conceal_request(begun.request_retire()).unwrap();
    assert_worker_payloads_drained_before_claim();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    drop(review(begun.review()).unwrap());
    let detached = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let mut session = OWNER.get().unwrap().lock().unwrap();
        retire_for_lifecycle(&mut viewing, &mut session).unwrap()
    };
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    drop(detached);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_worker_payloads_drained_before_claim();
}

#[test]
fn public_cleanup_waits_for_detached_payload_and_cannot_clear_replacement_marker() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    drop(review(begun.review()).unwrap());
    let request_retire = begun.request_retire().clone();
    arm_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    let cleanup = std::thread::spawn(move || conceal_request(&request_retire));
    wait_for_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    let mut wrong = begun.request_retire().clone();
    wrong.0.bytes[0] ^= 1;
    assert_eq!(
        conceal_request(&wrong),
        Err(VaultNativeStatus::InvalidHandle)
    );
    release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    cleanup.join().unwrap().unwrap();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let old = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    drop(review(old.review()).unwrap());
    let old_request_retire = old.request_retire().clone();
    arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    let stale = std::thread::spawn(move || conceal_request(&old_request_retire));
    wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    conceal_request(old.request_retire()).unwrap();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let replacement = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    drop(review(replacement.review()).unwrap());
    let replacement_retirement = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let mut session = OWNER.get().unwrap().lock().unwrap();
        retire_for_request_loss(&mut viewing, &mut session).unwrap()
    };
    release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    assert_eq!(stale.join().unwrap(), Err(VaultNativeStatus::InvalidHandle));
    assert_eq!(
        conceal_request(replacement.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    drop(replacement_retirement);
    conceal_request(replacement.request_retire()).unwrap();
}

#[test]
fn finish_reports_viewing_stale_when_invalidation_retires_the_selected_authorization() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding).unwrap().lease;
    let payload = selection.payload;
    arm_cleanup_pause(&FINISH_AUTHORIZATION_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload));
    wait_for_cleanup_pause(&FINISH_AUTHORIZATION_PAUSE);
    let invalidation = crate::vault_viewing_invalidate();
    release_cleanup_pause(&FINISH_AUTHORIZATION_PAUSE);
    let result = worker.join().unwrap();

    assert_eq!(invalidation, VaultNativeStatus::Pending);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_eq!(result.err(), Some(VaultNativeStatus::ViewingStale));
}

#[test]
fn failed_finish_drops_operation_before_worker_claim_and_allows_retry() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding).unwrap().lease;
    reset_worker_drain_probe();
    assert_eq!(
        finish(lease, &[]).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert_worker_payloads_drained_before_claim();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let retry = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(retry.terminal_cancel()).unwrap();
}

#[test]
fn conceal_revokes_inflight_review_and_preserves_published_prefix_as_lost() {
    {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        assert_eq!(
            conceal_request(begun.request_retire()),
            Err(VaultNativeStatus::Pending)
        );
        drop(snapshot);
        conceal_request(begun.request_retire()).unwrap();
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let child = fixture.request.children()[0].request().clone();
        let future = SigningRequest::new(
            RequestId::new([0xcb; 32]),
            child.network,
            child.account_commitment,
            child.pczt().to_vec(),
        )
        .unwrap();
        let begun = prepare_round_zero(
            nonfinal_first_round(child, &future),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        conceal_request(begun.request_retire()).unwrap();
        assert!(matches!(
            redisplay(&response),
            Err(VaultNativeStatus::ViewingStale)
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(accepted.delivery, RoundDeliveryState::DeliveryLost);
        assert!(accepted.selected_identity.is_none());
        drop(viewing);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

#[test]
fn cancelled_review_is_retired_and_cannot_be_reused() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();

    assert!(matches!(
        review(begun.review()),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::InvalidHandle)
    );
}

#[test]
fn signing_cancel_wins_before_publication_and_duplicate_lease_cannot_publish() {
    for invalidate in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
        let begun = prepare_round_zero(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding).unwrap().lease;
        let duplicate = RoundLease(lease.0.clone());
        let payload = selection.payload.to_vec();
        arm_signing_pause();
        let worker = std::thread::spawn(move || {
            reset_worker_drain_probe();
            let result = finish(lease, &payload);
            assert_worker_payloads_drained_before_claim();
            result
        });
        wait_for_signing_pause();
        assert!(matches!(
            finish(duplicate, selection.payload.as_slice()),
            Err(VaultNativeStatus::InvalidLease)
        ));
        if invalidate {
            assert_eq!(
                crate::vault_viewing_invalidate(),
                VaultNativeStatus::Pending
            );
        } else {
            assert_eq!(
                conceal_request(begun.request_retire()),
                Err(VaultNativeStatus::Pending)
            );
        }
        release_signing_pause();
        assert!(matches!(
            worker.join().unwrap(),
            Err(VaultNativeStatus::ViewingStale)
        ));
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .is_none()
        );
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        if invalidate {
            assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        } else {
            conceal_request(begun.request_retire()).unwrap();
        }
    }
}

#[test]
fn next_request_hidden_close_drains_the_retained_response_and_prefix() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_empty_hidden_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let child = fixture.request.children()[0].request().clone();
    let future = SigningRequest::new(
        RequestId::new([0xcc; 32]),
        child.network,
        child.account_commitment,
        child.pczt().to_vec(),
    )
    .unwrap();
    let begun = prepare_round_zero(
        nonfinal_first_round(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    assert!(redisplay(&response).is_ok());
    let (prefix, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    let context = selection.hidden_context.unwrap();
    arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    let close_worker = std::thread::spawn(crate::vault_passphrase_context_close_begin);
    wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    assert!(prefix.upgrade().is_some());
    assert!(identity.upgrade().is_some());
    assert_eq!(
        crate::vault_passphrase_context_close_commit(context),
        VaultNativeStatus::Pending
    );
    release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    let close = close_worker.join().unwrap();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
    assert!(prefix.upgrade().is_none());
    assert!(identity.upgrade().is_none());
    let reopened = install_empty_hidden_selection();
    assert_ne!(reopened.generation, selection.generation);
}

#[test]
fn next_request_hidden_close_retires_promoted_continuation_and_anchors() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_empty_hidden_selection();
    let requests = independent_two_round_requests();
    let first = prepare_round_zero(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(first.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(first.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let (expected_prefix, prefix, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        (
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    let next = requests.later(expected_prefix);
    let _active = prepare_next_request_through_intake(&next);
    assert!(redisplay(&response).is_err());
    let context = selection.hidden_context.unwrap();
    arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    let close_worker = std::thread::spawn(crate::vault_passphrase_context_close_begin);
    wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    assert!(prefix.upgrade().is_some());
    assert!(identity.upgrade().is_some());
    assert_eq!(
        crate::vault_passphrase_context_close_commit(context),
        VaultNativeStatus::Pending
    );
    release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    let close = close_worker.join().unwrap();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert!(prefix.upgrade().is_none());
    assert!(identity.upgrade().is_none());
    let reopened = install_empty_hidden_selection();
    assert_ne!(reopened.generation, selection.generation);
}

#[test]
fn next_request_full_invalidation_drains_retained_response_and_prefix() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_empty_hidden_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let child = fixture.request.children()[0].request().clone();
    let future = SigningRequest::new(
        RequestId::new([0xcd; 32]),
        child.network,
        child.account_commitment,
        child.pczt().to_vec(),
    )
    .unwrap();
    let begun = prepare_round_zero(
        nonfinal_first_round(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    assert!(redisplay(&response).is_ok());
    let (prefix, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    arm_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    let invalidation = std::thread::spawn(|| crate::vault_viewing_invalidate());
    wait_for_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    assert!(prefix.upgrade().is_some());
    assert!(identity.upgrade().is_some());
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    release_cleanup_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    assert_eq!(invalidation.join().unwrap(), VaultNativeStatus::Pending);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    assert!(viewing.round.closing.is_none());
    drop(viewing);
    assert!(prefix.upgrade().is_none());
    assert!(identity.upgrade().is_none());
}

#[test]
fn failed_lock_retires_a_published_prefix_without_a_later_poll() {
    assert_failed_lock_retires_published_prefix(false, || {
        fail_managed_lock(120_000, VaultNativeStatus::Expired)
    });
}

#[test]
fn faulted_lock_retires_a_published_prefix_without_a_later_poll() {
    assert_failed_lock_retires_published_prefix(true, || {
        fail_managed_lock(1, VaultNativeStatus::Internal)
    });
}

#[test]
fn faulted_one_shot_lock_retires_a_published_prefix_without_a_later_poll() {
    assert_failed_lock_retires_published_prefix(true, || {
        assert_eq!(
            viewing_api::wallet_selection::lock(),
            VaultNativeStatus::Internal
        );
    });
}

fn fail_managed_lock(now: u64, expected: VaultNativeStatus) {
    // Public ABI event values are pinned in vault_mobile.h.
    let lock = crate::vault_session_transition(2, 0, 0);
    assert_eq!(lock.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_session_transition(3, now, lock.ticket).status,
        expected
    );
    assert_eq!(
        crate::vault_session_transition(12, 0, lock.ticket).status,
        VaultNativeStatus::ViewingStale
    );
}

fn assert_failed_lock_retires_published_prefix(faulted: bool, fail_lock: impl FnOnce()) {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_empty_hidden_selection();
    let requests = independent_two_round_requests();
    let begun = prepare_round_zero(
        requests.round_zero,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    assert!(redisplay(&response).is_ok());
    let (prefix, identity) = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        let roots = (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        );
        viewing.round.set_worker_fault_for_test(faulted);
        roots
    };
    fail_lock();
    assert!(prefix.upgrade().is_none());
    assert!(identity.upgrade().is_none());
    assert!(redisplay(&response).is_err());
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    assert!(viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_faulted(), faulted);
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
}

#[test]
fn lifecycle_fault_preflight_preserves_base_and_hidden_selection() {
    let _guard = crate::lock_process_owner_for_test();
    let base = install_base_selection();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.generation, base.generation);
        viewing.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Internal
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.generation, base.generation);
        assert_eq!(
            viewing_api::selected_origin(&viewing),
            Some(viewing_api::SelectedOrigin::Base)
        );
        assert!(!viewing_api::selection_mutation_pending(&viewing));
        assert!(viewing.round.closing.is_none());
        viewing.round.set_worker_fault_for_test(false);
    }
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);

    let hidden = install_empty_hidden_selection();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.generation, hidden.generation);
        viewing.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        crate::vault_passphrase_context_close_begin().status,
        VaultNativeStatus::Internal
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.generation, hidden.generation);
        assert_eq!(
            viewing_api::selected_origin(&viewing),
            Some(viewing_api::SelectedOrigin::Passphrase)
        );
        assert!(!viewing_api::selection_mutation_pending(&viewing));
        assert!(viewing.round.closing.is_none());
        viewing.round.set_worker_fault_for_test(false);
    }
    let close = crate::vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
}

#[test]
fn full_invalidation_cannot_clear_a_marker_installed_after_payload_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    let cleanup = std::thread::spawn(|| crate::vault_viewing_invalidate());
    wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    let replacement = ClosingRoundIdentity {
        request_retire: VaultNativeToken {
            bytes: [0x31; HANDLE_BYTES],
        },
        terminal_cancel: VaultNativeToken {
            bytes: [0x32; HANDLE_BYTES],
        },
        generation: viewing_api::owner().lock().unwrap().generation,
        owner: ClosingRoundOwner::Operation(
            vault_protocol::logical_manifest::LogicalOperationId::new([0x33; 32]),
        ),
        intent: ClosingIntent::Terminal,
    };
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.round.closing = Some(ClosingRoundMarker {
            request_retire: replacement.request_retire.clone(),
            terminal_cancel: replacement.terminal_cancel.clone(),
            generation: replacement.generation,
            owner: replacement.owner.clone(),
            intent: replacement.intent,
        });
    }
    release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    assert_eq!(cleanup.join().unwrap(), VaultNativeStatus::Pending);
    assert_eq!(
        closing_identity(&viewing_api::owner().lock().unwrap()),
        Some(replacement)
    );
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(viewing_api::owner().lock().unwrap().round.closing.is_none());
}

#[test]
fn external_transparent_parent_cannot_be_deferred_to_a_later_round() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    assert_eq!(
        prepare_round_zero(
            linked_transparent_parent_split(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    assert!(viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_count(), 0);
}

#[test]
fn owned_transparent_dependency_completes_two_base_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    run_owned_dependent_positive(
        &selection,
        &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        0x91,
    );
}

#[test]
fn owned_transparent_dependency_completes_two_nfkd_hidden_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    run_owned_dependent_positive(&selection, &nfkd_seed(), 0x93);
}

#[test]
fn owned_dependency_rejects_foreign_selection_and_stripped_parent() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let base_seed = vault_test_host::fixture::SYNTHETIC_VAULT_SEED;

    let foreign_fixture =
        build_owned_round_tex_fixture_for_seed_and_network(&base_seed, crate::selected_network())
            .unwrap();
    let foreign_child = foreign_fixture.payment_pczt.clone();
    let foreign = owned_dependent_rounds(
        foreign_fixture,
        selection.account_commitment,
        &foreign_child,
        0x95,
    );
    assert_eq!(
        prepare_round_zero(
            foreign.round_zero,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.accepted.is_none());
        assert!(viewing.round.closing.is_none());
    }

    let mut stripped_parent =
        build_owned_round_tex_fixture_for_seed_and_network(&nfkd_seed(), crate::selected_network())
            .unwrap();
    stripped_parent.funding_pczt = stripped_parent.stripped_parent_pczt.clone();
    let child = stripped_parent.payment_pczt.clone();
    let stripped =
        owned_dependent_rounds(stripped_parent, selection.account_commitment, &child, 0x97);
    assert_eq!(
        prepare_round_zero(
            stripped.round_zero,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none());
    assert!(viewing.round.closing.is_none());
}

#[test]
fn next_request_committed_dependent_child_substitution_preserves_predecessor() {
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = build_owned_round_tex_fixture_for_seed_and_network(
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            crate::selected_network(),
        )
        .unwrap();
        let stripped_child = fixture.stripped_child_pczt.clone();
        let correct_child = fixture.payment_pczt.clone();
        let requests =
            owned_dependent_rounds(fixture, selection.account_commitment, &stripped_child, 0x99);
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let prior = exact_predecessor_snapshot();
        let digest = AcceptedPrefixDigest::new(prior.accepted.prefix.digest());

        assert_eq!(
            try_next_request_through_intake(&requests.later(digest)).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_exact_predecessor(&prior);

        let substituted = SigningRequest::new(
            requests.child.request_id,
            crate::selected_network(),
            selection.account_commitment,
            correct_child,
        )
        .unwrap();
        assert_eq!(
            try_next_request_through_intake(&requests.later_with(digest, substituted)).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_exact_predecessor(&prior);

        let accepted = Arc::downgrade(&prior.accepted);
        let response = Arc::downgrade(&prior.response);
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(prior);
        assert!(accepted.upgrade().is_none());
        assert!(response.upgrade().is_none());
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = build_owned_round_tex_fixture_for_seed_and_network(
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            crate::selected_network(),
        )
        .unwrap();
        let correct_child = fixture.payment_pczt.clone();
        let alternate_child = fixture.stripped_child_pczt.clone();
        let requests =
            owned_dependent_rounds(fixture, selection.account_commitment, &correct_child, 0x9b);
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let prior = exact_predecessor_snapshot();
        let digest = AcceptedPrefixDigest::new(prior.accepted.prefix.digest());
        let alternate = SigningRequest::new(
            requests.child.request_id,
            crate::selected_network(),
            selection.account_commitment,
            alternate_child,
        )
        .unwrap();
        assert_eq!(
            try_next_request_through_intake(&requests.later_with(digest, alternate)).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_exact_predecessor(&prior);

        let second_request = requests.later(digest);
        let RoundHiddenOutcome::Reviewed(second) =
            try_next_request_through_intake(&second_request).unwrap()
        else {
            panic!("committed child must prepare a successor")
        };
        let snapshot = review(second.review()).unwrap();
        let [intermediate] = snapshot.verified_intermediates() else {
            panic!("one owned transparent parent")
        };
        assert_eq!(intermediate.parent_ordinal(), 0);
        assert_eq!(intermediate.pool(), PoolId::Transparent);
        assert_eq!(
            intermediate.action_index(),
            requests.fixture.ephemeral_output_index
        );
        assert_eq!(
            intermediate.value_zat(),
            requests.fixture.ephemeral_value_zat
        );
        let binding = snapshot.review_binding();
        let approved = reviewing_owner_binding(second.review());
        drop(snapshot);
        let response = finish(
            approve(second.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        assert_response_locations(
            &second_request,
            approved,
            1,
            &requests.child,
            &requests.fixture.payment_signature_locations,
        );
        assert!(redisplay(&response).is_ok());
        drop(prior);
        terminal_cancel(first.terminal_cancel()).unwrap();
    }
}

#[test]
fn next_request_promoted_continuation_phase_fences_reject_stale_authority() {
    for action in 0..2 {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let (old_wrapper, old_response) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round predecessor")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("responded predecessor")
            };
            (
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(&responded.value.response),
            )
        };
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let (request_retire, replacement, identity, generation, origin, terminal, delivery) = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("staged predecessor")
            };
            let RoundSession::Staging(staging) = round.as_ref() else {
                panic!("staged predecessor")
            };
            let request_retire = stage_phase_request_retire(&staging.phase);
            let accepted = viewing.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(AcceptedLogicalPrefix {
                prefix: Arc::clone(&accepted.accepted.prefix),
                binding: accepted.accepted.binding,
            });
            accepted.accepted = Arc::clone(&replacement);
            (
                RoundRequestRetireToken(request_retire.clone()),
                replacement,
                Arc::clone(accepted.selected_identity.as_ref().unwrap()),
                accepted.generation,
                accepted.origin,
                accepted.terminal_cancel.clone(),
                accepted.delivery,
            )
        };
        match action {
            0 => {
                arm_cleanup_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                let worker = std::thread::spawn(move || cancel_intake(&scan.scan));
                wait_for_cleanup_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                assert!(old_wrapper.upgrade().is_some());
                assert!(old_response.upgrade().is_some());
                assert!(viewing_api::owner().lock().unwrap().round.worker_count() > 0);
                assert_eq!(
                    scan_begin(
                        SpendPolicy::provisional(crate::selected_network()),
                        limits(),
                    )
                    .err(),
                    Some(VaultNativeStatus::ViewingStale)
                );
                release_cleanup_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
                worker.join().unwrap().unwrap();
            }
            1 => conceal_request(&request_retire).unwrap(),
            _ => unreachable!(),
        }
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
            assert!(
                accepted
                    .selected_identity
                    .as_ref()
                    .is_some_and(|selected| Arc::ptr_eq(selected, &identity))
            );
            assert_eq!(accepted.generation, generation);
            assert_eq!(accepted.origin, origin);
            assert_eq!(accepted.request_retire, first.request_retire().0);
            assert_eq!(accepted.terminal_cancel, terminal);
            assert_eq!(accepted.delivery, delivery);
            assert!(viewing.round.closing.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(replacement);
        drop(identity);
    }

    for preparing in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let (old_wrapper, old_response) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round predecessor")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("responded predecessor")
            };
            (
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(&responded.value.response),
            )
        };
        let request = requests.later(AcceptedPrefixDigest::new(
            old_wrapper.upgrade().unwrap().prefix.digest(),
        ));
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let (worker, pause, request_retire) = if preparing {
            intake_tests::feed(&scan.scan, &request);
            let hidden = camera_stopped(&scan.scan).unwrap().hidden;
            arm_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            let worker = std::thread::spawn(move || acknowledge_hidden(&hidden).map(|_| ()));
            wait_for_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
            let request_retire = {
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("preparing successor")
                };
                let RoundSession::Staging(staging) = round.as_ref() else {
                    panic!("preparing successor")
                };
                RoundRequestRetireToken(stage_phase_request_retire(&staging.phase).clone())
            };
            (worker, &PREPARE_FINAL_FENCE_PAUSE, request_retire)
        } else {
            let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, 80).unwrap();
            let fragment = encoder.next_fragment().unwrap();
            arm_cleanup_pause(&INTAKE_RECEIVE_PAUSE);
            let scan_handle = scan.scan.clone();
            let worker =
                std::thread::spawn(move || scan_frame(&scan_handle, &fragment).map(|_| ()));
            wait_for_cleanup_pause(&INTAKE_RECEIVE_PAUSE);
            let request_retire = {
                let session = crate::OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &session.state else {
                    panic!("receiving successor")
                };
                let RoundSession::Staging(staging) = round.as_ref() else {
                    panic!("receiving successor")
                };
                RoundRequestRetireToken(stage_phase_request_retire(&staging.phase).clone())
            };
            (worker, &INTAKE_RECEIVE_PAUSE, request_retire)
        };
        let (replacement, identity, generation, origin, terminal, delivery) = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(AcceptedLogicalPrefix {
                prefix: Arc::clone(&accepted.accepted.prefix),
                binding: accepted.accepted.binding,
            });
            accepted.accepted = Arc::clone(&replacement);
            (
                replacement,
                Arc::clone(accepted.selected_identity.as_ref().unwrap()),
                accepted.generation,
                accepted.origin,
                accepted.terminal_cancel.clone(),
                accepted.delivery,
            )
        };
        assert!(viewing_api::owner().lock().unwrap().round.worker_count() > 0);
        assert_eq!(
            if preparing {
                conceal_request(&request_retire)
            } else {
                cancel_intake(&scan.scan)
            },
            Err(VaultNativeStatus::Pending)
        );
        assert!(old_wrapper.upgrade().is_some());
        if preparing {
            assert!(old_response.upgrade().is_some());
        } else {
            assert!(old_response.upgrade().is_none());
        }
        assert!(viewing_api::owner().lock().unwrap().round.worker_count() > 0);
        release_cleanup_pause(pause);
        assert_eq!(worker.join().unwrap(), Err(VaultNativeStatus::ViewingStale));
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
            assert!(
                accepted
                    .selected_identity
                    .as_ref()
                    .is_some_and(|selected| Arc::ptr_eq(selected, &identity))
            );
            assert_eq!(accepted.generation, generation);
            assert_eq!(accepted.origin, origin);
            assert_eq!(accepted.request_retire, first.request_retire().0);
            assert_eq!(accepted.terminal_cancel, terminal);
            assert_eq!(accepted.delivery, delivery);
            assert!(viewing.round.closing.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        terminal_cancel(first.terminal_cancel()).unwrap();
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let (digest, old_wrapper, old_response, delivery) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round predecessor")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("responded predecessor")
            };
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(&responded.value.response),
                accepted.delivery,
            )
        };
        let request = requests.later(digest);
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        intake_tests::feed(&scan.scan, &request);
        let hidden = camera_stopped(&scan.scan).unwrap().hidden;
        arm_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
        let worker = std::thread::spawn(move || acknowledge_hidden(&hidden));
        wait_for_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
        let replacement = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(AcceptedLogicalPrefix {
                prefix: Arc::clone(&accepted.accepted.prefix),
                binding: accepted.accepted.binding,
            });
            assert_eq!(
                replacement.prefix.digest(),
                accepted.accepted.prefix.digest()
            );
            assert_eq!(replacement.binding, accepted.accepted.binding);
            accepted.accepted = Arc::clone(&replacement);
            replacement
        };
        let replacement_weak = Arc::downgrade(&replacement);
        drop(replacement);
        release_cleanup_pause(&PREPARE_FINAL_FENCE_PAUSE);
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert!(Arc::ptr_eq(
                &accepted.accepted,
                &replacement_weak.upgrade().unwrap()
            ));
            assert_eq!(accepted.delivery, delivery);
            assert!(viewing.round.closing.is_none());
        }
        terminal_cancel(first.terminal_cancel()).unwrap();
        assert!(replacement_weak.upgrade().is_none());
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = build_owned_round_tex_fixture_for_seed_and_network(
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            crate::selected_network(),
        )
        .unwrap();
        let stripped_child = fixture.stripped_child_pczt.clone();
        let requests =
            owned_dependent_rounds(fixture, selection.account_commitment, &stripped_child, 0x9d);
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let (digest, old_wrapper, old_response) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            let session = crate::OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &session.state else {
                panic!("round predecessor")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("responded predecessor")
            };
            (
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
                Arc::downgrade(&accepted.accepted),
                Arc::downgrade(&responded.value.response),
            )
        };
        let request = requests.later(digest);
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        intake_tests::feed(&scan.scan, &request);
        let hidden = camera_stopped(&scan.scan).unwrap().hidden;
        arm_cleanup_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
        let worker = std::thread::spawn(move || acknowledge_hidden(&hidden));
        wait_for_cleanup_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(ref round)
                if matches!(round.as_ref(), RoundSession::Staging(staging)
                    if matches!(staging.phase, RoundStagePhase::Closing(_)))
        ));
        let (
            replacement,
            replacement_identity,
            replacement_generation,
            replacement_origin,
            replacement_request_retire,
            replacement_terminal_cancel,
            replacement_delivery,
        ) = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(AcceptedLogicalPrefix {
                prefix: Arc::clone(&accepted.accepted.prefix),
                binding: accepted.accepted.binding,
            });
            accepted.accepted = Arc::clone(&replacement);
            (
                replacement,
                Arc::clone(accepted.selected_identity.as_ref().unwrap()),
                accepted.generation,
                accepted.origin,
                accepted.request_retire.clone(),
                accepted.terminal_cancel.clone(),
                accepted.delivery,
            )
        };
        release_cleanup_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            assert!(Arc::ptr_eq(&accepted.accepted, &replacement));
            assert!(
                accepted
                    .selected_identity
                    .as_ref()
                    .is_some_and(|identity| { Arc::ptr_eq(identity, &replacement_identity) })
            );
            assert_eq!(accepted.generation, replacement_generation);
            assert_eq!(accepted.origin, replacement_origin);
            assert_eq!(accepted.request_retire, replacement_request_retire);
            assert_eq!(accepted.terminal_cancel, replacement_terminal_cancel);
            assert_eq!(accepted.delivery, replacement_delivery);
            assert!(viewing.round.closing.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(replacement);
        drop(replacement_identity);
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let mut prior = exact_predecessor_snapshot();
        let request = requests.later(AcceptedPrefixDigest::new(prior.accepted.prefix.digest()));
        let second = prepare_next_request_through_intake(&request);
        assert_eq!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .as_ref()
                .unwrap()
                .delivery,
            RoundDeliveryState::ContinuationEligible
        );
        prior.delivery = RoundDeliveryState::ContinuationEligible;
        let snapshot = review(second.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let review_handle = second.review().clone();
        let request_retire = second.request_retire();
        arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let worker = std::thread::spawn(move || approve(&review_handle, binding));
        wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.round.accepted.as_mut().unwrap().origin =
                viewing_api::SelectedOrigin::Passphrase;
        }
        release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .as_mut()
            .unwrap()
            .origin = prior.origin;
        assert_exact_accepted_owner(&prior);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            conceal_request(request_retire),
            Err(VaultNativeStatus::InvalidHandle)
        );
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(prior);
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let mut prior = exact_predecessor_snapshot();
        let request = requests.later(AcceptedPrefixDigest::new(prior.accepted.prefix.digest()));
        let second = prepare_next_request_through_intake(&request);
        assert_eq!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .as_ref()
                .unwrap()
                .delivery,
            RoundDeliveryState::ContinuationEligible
        );
        prior.delivery = RoundDeliveryState::ContinuationEligible;
        let selected = viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .as_mut()
            .unwrap()
            .selected_identity
            .take();
        assert_eq!(
            review(second.review()).err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .as_mut()
            .unwrap()
            .selected_identity = selected;
        assert_exact_accepted_owner(&prior);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(ref round)
                if matches!(round.as_ref(), RoundSession::Active(ActiveRoundSession {
                    phase: ActiveRoundPhase::Reviewing(_),
                    ..
                }))
        ));
        conceal_request(second.request_retire()).unwrap();
        assert_exact_accepted_owner(&prior);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            conceal_request(second.request_retire()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(prior);
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let mut prior = exact_predecessor_snapshot();
        let request = requests.later(AcceptedPrefixDigest::new(prior.accepted.prefix.digest()));
        let second = prepare_next_request_through_intake(&request);
        assert_eq!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .round
                .accepted
                .as_ref()
                .unwrap()
                .delivery,
            RoundDeliveryState::ContinuationEligible
        );
        prior.delivery = RoundDeliveryState::ContinuationEligible;
        let snapshot = review(second.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let approved = approve(second.review(), binding).unwrap();
        arm_signing_pause();
        let payload = selection.payload.to_vec();
        let worker = std::thread::spawn(move || finish(approved.lease, &payload));
        wait_for_signing_pause();
        let generation = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let generation = viewing.generation;
            viewing.generation = generation.wrapping_add(1);
            generation
        };
        release_signing_pause();
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        viewing_api::owner().lock().unwrap().generation = generation;
        assert_exact_accepted_owner(&prior);
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            conceal_request(second.request_retire()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(prior);
    }
}

#[test]
fn next_request_independent_requests_complete_as_two_native_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let first = prepare_round_zero(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first_review = review(first.review()).unwrap();
    let first_binding = first_review.review_binding();
    drop(first_review);
    let first_response = finish(
        approve(first.review(), first_binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let expected_prefix = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(accepted.accepted.binding.request.round_index, 0);
        AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
    };
    let second_request = requests.later(expected_prefix);
    let second = prepare_next_request_through_intake(&second_request);
    assert!(redisplay(&first_response).is_err());
    assert_eq!(second.terminal_cancel(), first.terminal_cancel());
    assert_ne!(second.review(), first.review());
    assert_ne!(second.request_retire(), first.request_retire());
    let second_review = review(second.review()).unwrap();
    assert!(second_review.verified_intermediates().is_empty());
    let second_binding = second_review.review_binding();
    drop(second_review);
    let second_response = finish(
        approve(second.review(), second_binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    {
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round owner")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("responded phase")
        };
        let [child] = responded.value.response.response.response().children() else {
            panic!("one second-round child")
        };
        let compact = responded.value.response.response.response();
        assert_eq!(compact.round_index(), second_request.round_index());
        assert_eq!(compact.round_digest(), second_request.round_digest());
        assert!(!child.signatures().is_empty());
    }
    assert!(redisplay(&second_response).is_ok());
    terminal_cancel(second.terminal_cancel()).unwrap();
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
}

#[test]
fn next_request_three_distinct_requests_advance_through_two_continuations() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_three_round_requests();
    let mut next = Some(requests.round_zero.clone());
    for round_index in 0_u32..3 {
        let request = next.take().expect("each round installs its successor");
        let begun = if round_index == 0 {
            prepare_round_zero(
                request.clone(),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
        } else {
            Ok(prepare_next_request_through_intake(&request))
        }
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding).unwrap().lease,
            selection.payload.as_slice(),
        )
        .unwrap()
        .response;
        if round_index == 2 {
            terminal_cancel(begun.terminal_cancel()).unwrap();
            assert!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .is_none()
            );
        } else {
            let prefix = {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.round.accepted.as_ref().unwrap();
                assert_eq!(accepted.accepted.binding.request.round_index, round_index);
                AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
            };
            next = Some(requests.later(round_index + 1, prefix));
            assert!(redisplay(&response).is_ok());
        }
    }
}

#[test]
fn next_request_nfkd_hidden_selection_completes_distinct_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let requests = nfkd_hidden_two_round_requests(&selection);
    let first = prepare_round_zero(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first_review = review(first.review()).unwrap();
    let first_binding = first_review.review_binding();
    drop(first_review);
    let first_response = finish(
        approve(first.review(), first_binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let expected_prefix = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(accepted.origin, viewing_api::SelectedOrigin::Passphrase);
        assert_eq!(accepted.generation, selection.generation);
        AcceptedPrefixDigest::new(accepted.accepted.prefix.digest())
    };
    let second_request = requests.later(expected_prefix);
    let second = prepare_next_request_through_intake(&second_request);
    assert!(redisplay(&first_response).is_err());
    assert_eq!(second.terminal_cancel(), first.terminal_cancel());
    let second_review = review(second.review()).unwrap();
    let second_binding = second_review.review_binding();
    drop(second_review);
    let second_response = finish(
        approve(second.review(), second_binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    assert!(redisplay(&second_response).is_ok());
    terminal_cancel(second.terminal_cancel()).unwrap();
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
}

#[test]
fn published_successor_remains_counted_until_finish_releases_its_worker() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let begun = prepare_round_zero(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(begun.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let lease = approve(begun.review(), binding).unwrap().lease;
    let payload = selection.payload.to_vec();
    arm_cleanup_pause(&FINISH_PUBLICATION_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload));
    wait_for_cleanup_pause(&FINISH_PUBLICATION_PAUSE);

    let prefix = {
        let viewing = viewing_api::owner().lock().unwrap();
        Arc::downgrade(&viewing.round.accepted.as_ref().unwrap().accepted)
    };
    assert!(prefix.upgrade().is_some());
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Pending)
    );
    assert!(prefix.upgrade().is_none());
    release_cleanup_pause(&FINISH_PUBLICATION_PAUSE);
    let _response = worker.join().unwrap().unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn next_request_successor_swap_counts_old_anchor_until_off_lock_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let first = prepare_round_zero(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(first.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let first_response = finish(
        approve(first.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let (expected_prefix, old_prefix, selected_identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        (
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    let next = requests.later(expected_prefix);
    let second = prepare_next_request_through_intake(&next);
    assert!(redisplay(&first_response).is_err());
    let review_snapshot = review(second.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let lease = approve(second.review(), binding).unwrap().lease;
    let payload = selection.payload.to_vec();
    arm_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload));
    wait_for_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);

    assert!(old_prefix.upgrade().is_some());
    assert!(selected_identity.upgrade().is_some());
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    assert!(old_prefix.upgrade().is_some());
    release_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let _response = worker.join().unwrap().unwrap();
    assert!(old_prefix.upgrade().is_none());
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(selected_identity.upgrade().is_none());
}

#[test]
fn stale_request_loss_finalizer_cannot_clear_zero_count_terminal_escalation() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let begun = prepare_round_zero(
        requests.round_zero,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(begun.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let _response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;

    arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    let request_token = begun.request_retire().clone();
    let stale = std::thread::spawn(move || conceal_request(&request_token));
    wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    assert_eq!(viewing_api::owner().lock().unwrap().round.worker_count(), 0);

    arm_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    let terminal_token = begun.terminal_cancel().clone();
    let terminal = std::thread::spawn(move || terminal_cancel(&terminal_token));
    wait_for_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    assert_eq!(
        closing_identity(&viewing_api::owner().lock().unwrap())
            .unwrap()
            .intent,
        ClosingIntent::Terminal
    );
    release_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    assert_eq!(stale.join().unwrap(), Err(VaultNativeStatus::Pending));
    release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    terminal.join().unwrap().unwrap();
}

#[test]
fn next_request_failed_successor_guard_preserves_prior_and_escalation() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let first = prepare_round_zero(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(first.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(first.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    let (expected_prefix, prior, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        (
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    let next = requests.later(expected_prefix);
    let second = prepare_next_request_through_intake(&next);
    assert!(redisplay(&response).is_err());
    let snapshot = review(second.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(second.review(), binding).unwrap().lease;
    arm_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
    let failed = std::thread::spawn(move || finish(lease, &[]));
    wait_for_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
        assert!(Arc::ptr_eq(&accepted.accepted, &prior.upgrade().unwrap()));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &identity.upgrade().unwrap()
        ));
        assert_eq!(
            viewing.round.closing.as_ref().unwrap().intent,
            ClosingIntent::RequestLoss
        );
    }
    arm_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    let token = second.terminal_cancel().clone();
    let terminal = std::thread::spawn(move || terminal_cancel(&token));
    wait_for_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    release_cleanup_pause(&EXACT_GUARD_FINAL_FENCE_PAUSE);
    assert_eq!(
        failed.join().unwrap().err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert_eq!(
        closing_identity(&viewing_api::owner().lock().unwrap())
            .unwrap()
            .intent,
        ClosingIntent::Terminal
    );
    release_cleanup_pause(&RETIREMENT_DROP_PAUSE);
    terminal.join().unwrap().unwrap();
    assert!(prior.upgrade().is_none());
    assert!(identity.upgrade().is_some());
}

#[test]
fn cleanup_preflight_failures_leave_exact_owner_and_intent_unchanged() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Internal)
    );
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Internal)
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.closing.is_none());
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(_)
        ));
        viewing.round.set_worker_fault_for_test(false);
        viewing.round.set_worker_count_for_test(usize::MAX);
    }
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::ResourceLimit)
    );
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::ResourceLimit)
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.closing.is_none());
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(_)
        ));
        viewing.round.set_worker_count_for_test(0);
    }

    let detached = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let mut session = OWNER.get().unwrap().lock().unwrap();
        retire_for_request_loss(&mut viewing, &mut session)
            .unwrap()
            .unwrap()
    };
    drop(detached);
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(
            viewing.round.closing.as_ref().unwrap().intent,
            ClosingIntent::RequestLoss
        );
        viewing.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Internal)
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(
            viewing.round.closing.as_ref().unwrap().intent,
            ClosingIntent::RequestLoss
        );
        viewing.round.set_worker_fault_for_test(false);
    }
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn publication_preflight_faults_leave_the_signing_owner_unpublished() {
    for fault in [true, false] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let begun = prepare_round_zero(
            requests.round_zero,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding).unwrap().lease;
        let payload = selection.payload.to_vec();
        arm_signing_pause();
        let worker = std::thread::spawn(move || finish(lease, &payload));
        wait_for_signing_pause();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            if fault {
                viewing.round.set_worker_fault_for_test(true);
            } else {
                viewing.round.set_worker_count_for_test(usize::MAX);
            }
        }
        release_signing_pause();
        assert_eq!(
            worker.join().unwrap().err(),
            Some(if fault {
                VaultNativeStatus::Internal
            } else {
                VaultNativeStatus::ResourceLimit
            })
        );
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            assert!(viewing.round.accepted.is_none());
            assert!(viewing.round.closing.is_none());
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(ref round)
                    if matches!(round.as_ref(), RoundSession::Active(ActiveRoundSession {
                        phase: ActiveRoundPhase::Signing(_),
                        ..
                    }))
            ));
            viewing.round.set_worker_fault_for_test(false);
            viewing.round.set_worker_count_for_test(0);
        }
        conceal_request(begun.request_retire()).unwrap();
    }
}

#[test]
fn untimed_round_uses_one_finite_deadline_for_the_signing_action() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    let review = begun.review().clone();
    let approving = std::thread::spawn(move || approve(&review, binding));
    wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    let action_deadline = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(round) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Approving(value) = &round.phase else {
            panic!("approving phase")
        };
        let now = Instant::now();
        assert!(value.deadline > now);
        assert!(value.deadline <= now + SESSION_TIMEOUT);
        value.deadline
    };
    release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    let approved = approving.join().unwrap().unwrap();
    let approve_remaining = approved.action_remaining_ms;
    {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(round) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Authorizing(value) = &round.phase else {
            panic!("authorizing phase")
        };
        assert_eq!(value.deadline, action_deadline);
    }
    arm_signing_pause();
    let payload = selection.payload.to_vec();
    let signing = std::thread::spawn(move || finish(approved.lease, &payload));
    wait_for_signing_pause();
    {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(round) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Signing(value) = &round.phase else {
            panic!("signing phase")
        };
        assert_eq!(value.deadline, action_deadline);
    }
    release_signing_pause();
    let finished = signing.join().unwrap().unwrap();

    let display = redisplay(&finished.response).unwrap();

    assert!(approve_remaining > 0);
    assert!(approve_remaining <= 120_000);
    assert_eq!(remaining_ms(Instant::now()), 0);
    assert_eq!(
        positive_remaining_ms(Instant::now()),
        Err(VaultNativeStatus::Expired)
    );
    drop(display);
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
}

#[test]
fn atomic_time_approval_expiry_exports_no_lease() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    PROTECTED_ACTION_TIMEOUT_MS.store(1_000, std::sync::atomic::Ordering::SeqCst);

    arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    let review = begun.review().clone();
    let erased = super::carrier::APPROVAL_LEASES_ERASED.load(std::sync::atomic::Ordering::SeqCst);
    let worker = std::thread::spawn(move || approve(&review, binding));
    wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    let short_deadline = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(round) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Approving(value) = &round.phase else {
            panic!("approving phase")
        };
        assert!(value.deadline <= Instant::now() + Duration::from_secs(1));
        value.deadline
    };
    std::thread::sleep(
        short_deadline.saturating_duration_since(Instant::now()) + Duration::from_millis(10),
    );
    release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    assert_eq!(
        worker.join().unwrap().err(),
        Some(VaultNativeStatus::Expired)
    );
    // The lease generated before the refusal is erased, not left in a plain local.
    assert_eq!(
        super::carrier::APPROVAL_LEASES_ERASED.load(std::sync::atomic::Ordering::SeqCst),
        erased + 1
    );
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::InvalidHandle)
    );
}

#[test]
fn atomic_time_finish_expiry_exports_no_response() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding).unwrap().lease;
    let short_deadline = Instant::now() + Duration::from_secs(1);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(round) = round.as_mut() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Authorizing(value) = &mut round.phase else {
            panic!("authorizing phase")
        };
        value.deadline = short_deadline;
    }
    let payload = selection.payload.to_vec();
    arm_signing_pause();
    let worker = std::thread::spawn(move || finish(lease, &payload));
    wait_for_signing_pause();
    {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(round) = round.as_ref() else {
            panic!("active round")
        };
        let ActiveRoundPhase::Signing(value) = &round.phase else {
            panic!("signing phase")
        };
        assert_eq!(value.deadline, short_deadline);
    }
    std::thread::sleep(
        short_deadline.saturating_duration_since(Instant::now()) + Duration::from_millis(10),
    );
    release_signing_pause();
    assert_eq!(
        worker.join().unwrap().err(),
        Some(VaultNativeStatus::Expired)
    );
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .round
            .accepted
            .is_none()
    );
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::InvalidHandle)
    );
}

#[test]
fn cancelled_redisplay_exports_no_display() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let finished = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap();
    arm_redisplay_pause();
    let response = finished.response;
    let worker = std::thread::spawn(move || redisplay(&response));
    wait_for_redisplay_pause();
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Pending)
    );

    release_redisplay_pause();
    assert_eq!(
        worker.join().unwrap().err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
}
#[test]
fn reset_cannot_destroy_live_round_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::MaximumNoChange);
    let begun = prepare_round_zero(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let reply: serde_json::Value =
        serde_json::from_slice(&crate::reset_bytes(br#"{"op":"reset"}"#)).unwrap();
    assert_eq!(reply["error"], "session_pending");
    assert!(review(begun.review()).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}
#[test]
fn mixed_purpose_preparation_has_its_own_status_and_preserves_binding_mismatch() {
    use vault_core::signing_round_verification::SigningRoundPrepareError;
    assert_eq!(
        map_prepare(SigningRoundPrepareError::Binding),
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(
        map_prepare(SigningRoundPrepareError::MixedPurpose),
        VaultNativeStatus::MixedPurpose
    );
    assert_eq!(VaultNativeStatus::MixedPurpose as u32, 30);
}
