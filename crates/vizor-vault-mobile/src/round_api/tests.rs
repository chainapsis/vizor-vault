use super::*;
use fixture_tests::{
    RetainedRoundCase, current_public_request, final_one_child_round, independent_first_request,
    install_base_selection, install_empty_hidden_selection, install_nfkd_hidden_selection,
    nfkd_hidden_request, retained_round_fixture,
};
use vizor_vault_protocol::{
    PoolId, QrFrameEncoder, RequestId, ReviewHash, SigningRequest,
    logical_manifest::LogicalOperationId, signing_round::SigningRoundRequestChild,
};
use vizor_vault_store::signing_round_capacity_fixture::{
    SigningRoundCapacityShape, signing_round_capacity_fixture,
};
use vizor_vault_test_host::round_tex_fixture::{
    OwnedLinkedFixtureBuild, build_separate_round_fixture,
};

#[path = "tests/batch_contract.rs"]
mod batch_contract;

#[path = "tests/independent_native_reviews.rs"]
mod independent_native_reviews;

#[path = "tests/review_keys.rs"]
mod review_keys;

#[path = "tests/review_display.rs"]
mod review_display;

#[path = "tests/voting_contract.rs"]
mod voting_contract;

#[path = "tests/support_matrix.rs"]
mod support_matrix;

#[path = "tests/qr_delivery.rs"]
mod qr_delivery;

#[cfg(unix)]
#[path = "tests/relaunch.rs"]
mod relaunch;

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap()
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

fn adopt_unified_first(fragment: &[u8]) -> VaultRoundScanResult {
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(fragment));
    crate::viewing_api::unified_flow::test_adopt_round(ticket)
}

fn assert_fresh_neutral_admission() {
    crate::viewing_api::unified_flow::test_fresh_flow_available();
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

    let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(&fragments[0]));
    age_neutral_round_metadata_past_timeout();
    let adopted = crate::viewing_api::unified_flow::test_adopt_round(ticket);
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
    let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(&fragments[0]));
    age_neutral_round_metadata_past_timeout();
    let adopted = crate::viewing_api::unified_flow::test_adopt_round(ticket);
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
    let hidden = crate::round_camera_stopped_test(adopted.scan);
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
    let adopted = adopt_unified_first(&fragments[0]);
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
        let adopted = adopt_unified_first(&fragment);
        assert_eq!(adopted.status, VaultNativeStatus::Ok);

        if expire_hidden {
            let hidden = crate::round_camera_stopped_test(adopted.scan.clone());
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
                crate::round_camera_stopped_test(adopted.scan).status,
                VaultNativeStatus::InvalidHandle
            );
        }
        assert_fresh_neutral_admission();
    }
}

struct CapturedRoundReview {
    parsed: serde_json::Value,
    review: Vec<u8>,
    /// Presented values projected from the typed review, not from `parsed`.
    display: serde_json::Value,
    proof: serde_json::Value,
    account: Zeroizing<Vec<u8>>,
    request: Vec<u8>,
}

fn capture_actual_round_review(
    request_override: Option<SigningRoundRequest>,
) -> CapturedRoundReview {
    capture_review_with_authority_faults(request_override, false)
}

fn capture_review_with_authority_faults(
    request_override: Option<SigningRoundRequest>,
    authority_faults: bool,
) -> CapturedRoundReview {
    let foreign_review = authority_faults.then(fixture_tests::retired_review_capability);
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = request_override
        .unwrap_or_else(|| retained_round_fixture(RetainedRoundCase::Ordinary).request);
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    let captured = capture_live_payment(&request, &review);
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
    captured
}

// Use the active snapshot under the caller's owner guard. The native strict
// readback already checks ordered pools, inputs, outputs, memos, receivers
// and signature locations against the validator before publishing this Arc.
fn capture_live_payment(
    request: &SigningRoundRequest,
    review: &RoundReviewSnapshot,
) -> CapturedRoundReview {
    let selected = viewing_api::snapshot().unwrap();
    assert!(Arc::ptr_eq(
        review.claim.as_ref().unwrap().identity(),
        &selected.identity
    ));
    let account = selected.identity.account_export().unwrap();
    let request_identity = RoundRequestIdentity::from_request(request).unwrap();
    assert_eq!(account.network, crate::selected_network());
    assert_eq!(account.network, request.network());
    assert!(account.account_commitment == request.account_commitment());
    let network = match account.network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    };
    let parsed: serde_json::Value = serde_json::from_slice(review.review_json()).unwrap();
    assert_eq!(parsed["schema_version"].as_u64(), Some(1));
    assert_eq!(parsed["profile"].as_str(), Some("signing_request"));
    assert_eq!(parsed["purpose"].as_str(), Some("payment"));
    assert_eq!(parsed["network"], network);
    assert_eq!(parsed["member_count"], request_identity.member_count);
    let geometry = review.projected_response_geometry();
    let projected = &parsed["projected_response_geometry"];
    assert_eq!(projected["canonical_bytes"], geometry.canonical_bytes);
    assert_eq!(projected["fragment_count"], geometry.fragment_count);
    assert!(geometry.canonical_bytes > 0 && geometry.fragment_count > 0);
    assert!(geometry.max_qr_side.is_none() && geometry.qr_payload_bytes.is_none());
    assert!(projected["max_qr_side"].is_null() && projected["qr_payload_bytes"].is_null());
    // Assert the live owner, original request and validator-owned member hashes
    // before exporting any values. No volatile field is substituted here.
    let (proof, display) = {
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
        let RoundPrepared::Pczt(prepared) = &reviewing.prepared else {
            panic!("expected PCZT")
        };
        assert_eq!(reviewing.generation, selected.generation);
        assert!(Arc::ptr_eq(
            review.data.as_ref().unwrap(),
            &reviewing.review
        ));
        assert_eq!(reviewing.binding.request, request_identity);
        let aggregate = prepared.review();
        assert!(review.review_binding().as_bytes() == aggregate.binding().as_bytes());
        assert_eq!(review.fee_zat(), aggregate.fee_zat());
        assert_eq!(review.total_leaving_zat(), aggregate.total_leaving_zat());
        assert_eq!(review.pools(), aggregate.pools());
        assert_eq!(
            review.verified_intermediates(),
            aggregate.verified_intermediates()
        );
        let content = &parsed["content"];
        assert_eq!(content["fee_zat"], aggregate.fee_zat());
        assert_eq!(
            content["fee_above_standard"],
            aggregate.fee_above_standard()
        );
        assert_eq!(
            content["change_index_unusual"],
            aggregate.change_index_unusual()
        );
        assert_eq!(content["total_leaving_zat"], aggregate.total_leaving_zat());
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
            parsed["request_digest"],
            hex::encode(request_identity.request_digest.as_bytes())
        );
        assert_eq!(
            parsed["account_commitment"],
            hex::encode(request_identity.account_commitment.as_bytes())
        );
        let members = content["members"].as_array().unwrap();
        let terminal = aggregate.member_change_index_reviews();
        assert_eq!(members.len(), request.children().len());
        assert_eq!(terminal.len(), members.len());
        let validated = prepared.member_reviews_with_hashes();
        assert_eq!(validated.len(), members.len());
        let mut commitments = Vec::with_capacity(members.len());
        for (index, (ordinal, facts, review_hash)) in validated.enumerate() {
            let child = &request.children()[index];
            let original = child.request();
            let envelope = &members[index];
            let projected = &envelope["review"];
            let payment = facts.payment().unwrap();
            assert_eq!(ordinal as usize, index);
            assert_eq!(ordinal, child.ordinal());
            assert_eq!(envelope["ordinal"], ordinal);
            assert_eq!(terminal[index].ordinal(), ordinal);
            assert_eq!(envelope["change_index_unusual"], terminal[index].unusual());
            assert_eq!(
                projected["change_index_unusual"],
                payment.change_index_unusual
            );
            assert_eq!(projected["schema_version"], 1);
            assert_eq!(projected["network"], network);
            assert_eq!(original.network, account.network);
            assert!(original.account_commitment == account.account_commitment);
            assert!(payment.account_commitment == *account.account_commitment.as_bytes());
            assert!(projected["account_commitment"] == parsed["account_commitment"]);
            assert!(payment.request_id == *original.request_id.as_bytes());
            assert!(payment.request_digest == *original.request_digest.as_bytes());
            let id = hex::encode(original.request_id.as_bytes());
            let digest = hex::encode(original.request_digest.as_bytes());
            let hash = hex::encode(review_hash.as_bytes());
            assert!(projected["request_id"] == id);
            assert!(projected["request_digest"] == digest);
            assert!(projected["review_hash"] == hash);
            commitments.push(serde_json::json!({
                "ordinal": ordinal, "request_id": id, "request_digest": digest, "review_hash": hash
            }));
        }
        let display = review_display::project(
            aggregate,
            prepared
                .member_reviews_with_hashes()
                .map(|(ordinal, facts, _)| (ordinal, facts)),
        );
        (
            serde_json::json!({"review_binding": hex::encode(review.review_binding().as_bytes()),
            "operation_id": hex::encode(request_identity.operation_id.as_bytes()),
            "request_digest": hex::encode(request_identity.request_digest.as_bytes()),
            "member_count": request_identity.member_count,
            "account_commitment": hex::encode(request_identity.account_commitment.as_bytes()),
            "members": commitments}),
            display,
        )
    };
    CapturedRoundReview {
        parsed,
        review: review.review_json().to_vec(),
        display,
        proof,
        account: vizor_vault_protocol::Message::AccountExport(account)
            .encode_zeroizing()
            .unwrap(),
        request: request.encode().unwrap(),
    }
}

fn write_new_artifact(path: &std::path::Path, bytes: &[u8]) {
    use std::io::Write;
    let mut file = std::fs::File::create_new(path).unwrap();
    file.write_all(bytes).unwrap();
}

impl CapturedRoundReview {
    fn write_new(&self, path: impl AsRef<std::path::Path>) {
        let path = path.as_ref();
        write_new_artifact(&path.with_extension("request.pb"), &self.request);
        write_new_artifact(&path.with_extension("account.pb"), &self.account);
        write_new_artifact(
            &path.with_extension("binding-proof.json"),
            &serde_json::to_vec_pretty(&self.proof).unwrap(),
        );
        write_new_artifact(path, &self.review);
    }

    fn single_payment(
        &self,
        network: &str,
        gross: u64,
        fee: u64,
        leaving: u64,
    ) -> &serde_json::Value {
        let content = &self.parsed["content"];
        assert_eq!(self.parsed["network"], network);
        assert_eq!(self.parsed["member_count"], 1);
        assert_eq!(content["verified_intermediates"], serde_json::json!([]));
        assert_eq!(content["fee_zat"], fee);
        assert_eq!(content["total_leaving_zat"], leaving);
        let member = &content["members"][0]["review"];
        assert_eq!(member["external_payment_zat"], gross);
        assert_eq!(member["fee_zat"], fee);
        assert_eq!(member["external_debit_zat"], leaving);
        member
    }
}

#[test]
#[ignore = "writes an explicit public signing review artifact"]
fn export_actual_round_review_artifact() {
    let output = std::env::var_os("VAULT_ROUND_REVIEW_EXPORT_PATH")
        .map(std::path::PathBuf::from)
        .expect("VAULT_ROUND_REVIEW_EXPORT_PATH");
    let request = std::env::var_os("VAULT_ROUND_REVIEW_REQUEST_PATH")
        .map(|path| SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap());
    let captured = capture_actual_round_review(request);
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    std::fs::write(&output, captured.review).unwrap();
    std::fs::write(
        output.with_extension("binding-proof.json"),
        serde_json::to_vec_pretty(&captured.proof).unwrap(),
    )
    .unwrap();
    std::fs::write(output.with_extension("account.pb"), captured.account).unwrap();
    std::fs::write(output.with_extension("request.pb"), captured.request).unwrap();
}

fn ordinary_send_adapter_contract() -> serde_json::Value {
    use serde_json::json;
    let captured = capture_actual_round_review(None);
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
    geometry["projected_response_geometry"]["fragment_count"] =
        json!(vizor_vault_protocol::signing_limits::PQ_RESPONSE.frames + 1);
    json!({"schema": "vault.ordinary-send-adapter-contract.v1", "public_fixture": true,
    "producer": "vizor_vault_mobile::round_api::prepare_request/review", "normalized_fields": [],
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
fn ordinary_send_adapter_contract_matches_the_live_rust_owner() {
    crate::adapter_contracts::check(
        "ordinary-send-review.json",
        ordinary_send_adapter_contract(),
    );
}

#[test]
fn ordinary_review_rejects_foreign_owner_context_and_binding_without_consumption() {
    capture_review_with_authority_faults(None, true);
}

fn assert_output(member: &serde_json::Value, pool: &str, role: &str, amount: u64) {
    let outputs = member["outputs"].as_array().unwrap();
    assert_eq!(
        outputs
            .iter()
            .filter(|output| {
                output["pool"] == pool && output["role"] == role && output["amount_zat"] == amount
            })
            .count(),
        1
    );
}

fn assert_sapling_sources(member: &serde_json::Value, dummies: usize, zero_outputs: usize) {
    let inputs = member["inputs"].as_array().unwrap();
    assert_eq!(inputs.len(), dummies + 2);
    assert!(
        inputs
            .iter()
            .all(|input| input["address_source"] == "standard")
    );
    assert_eq!(
        inputs
            .iter()
            .filter(|input| {
                input["pool"] == "ironwood"
                    && input["authorization"] == "preauthorized_dummy"
                    && input["value_zat"] == 0
            })
            .count(),
        dummies
    );
    assert_eq!(
        inputs
            .iter()
            .filter(|input| {
                input["pool"] == "sapling"
                    && input["authorization"] == "required"
                    && input["value_zat"] == 1_000_000
            })
            .count(),
        2
    );
    assert_eq!(
        member["required_signatures"],
        serde_json::json!([
            {"pool": "sapling", "action_index": 0},
            {"pool": "sapling", "action_index": 1}
        ])
    );
    let outputs = member["outputs"].as_array().unwrap();
    assert_eq!(outputs.len(), zero_outputs + 1);
    assert_eq!(
        outputs.iter().filter(|o| o["amount_zat"] == 0).count(),
        zero_outputs
    );
}

#[test]
fn mainnet_plain_transparent_external_payment_projects_native_review() {
    use sha2::{Digest as _, Sha256};

    let retired = fixture_tests::retired_review_capability();
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
    let fixture = retained_round_fixture(RetainedRoundCase::OrdinaryTransparentInput);
    assert_eq!(fixture.label, "ordinary-transparent-external-mainnet");
    let request = fixture.request;
    assert_eq!(request.network(), NetworkId::Mainnet);
    assert!(request.account_commitment() == selection.account_commitment);

    // The manifest pins the canonical envelope, including its operation ID.
    // Only the live owner supplies the review binding.
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/transparent-operations")
        .join(fixture.label);
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(manifest["network"], "mainnet");
    assert_eq!(manifest["synthetic_only"], true);
    assert_eq!(manifest["tex_source_restriction"], false);
    assert_eq!(manifest["producer_manifest"]["network"], "mainnet");
    assert_eq!(manifest["producer_manifest"]["transparent_inputs"], 1);
    assert_eq!(manifest["producer_manifest"]["transparent_outputs"], 1);
    assert_eq!(
        manifest["producer_manifest"]["transparent_input_scope"],
        "external"
    );
    let files = &manifest["files"];
    let canonical = request.encode().unwrap();
    assert_eq!(files["request.pb"]["bytes"], canonical.len() as u64);
    assert!(files["request.pb"]["sha256"] == hex::encode(Sha256::digest(&canonical)));
    let base = std::fs::read(root.join("base.pczt")).unwrap();
    assert_eq!(files["base.pczt"]["bytes"], base.len() as u64);
    assert!(files["base.pczt"]["sha256"] == hex::encode(Sha256::digest(&base)));
    let original = std::fs::read(root.join("review.json")).unwrap();
    assert_eq!(files["review.json"]["bytes"], original.len() as u64);
    assert!(files["review.json"]["sha256"] == hex::encode(Sha256::digest(&original)));
    let source: serde_json::Value = serde_json::from_slice(&original).unwrap();
    assert_eq!(source["network"], "mainnet");
    assert_eq!(source["recipient"]["kind"], "transparent");
    assert_eq!(source["amount_zat"], 100_000);
    assert_eq!(source["total_fee_zat"], 15_000);
    assert_eq!(source["total_debit_zat"], 115_000);
    assert_eq!(source["owned_internal_outputs"][0]["pool"], "ironwood");
    assert_eq!(source["owned_internal_outputs"][0]["amount_zat"], 135_000);

    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(NetworkId::Mainnet),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    let member = capture.single_payment("mainnet", 100_000, 15_000, 115_000);
    assert_eq!(
        member["expiry_height"],
        source["transactions"][0]["expiry_height"]
    );
    assert_eq!(member["transparent_inputs"].as_array().unwrap().len(), 1);
    assert_eq!(member["transparent_inputs"][0]["value_zat"], 250_000);
    assert_eq!(member["transparent_inputs"][0]["scope"], "external");
    assert_eq!(member["outputs"].as_array().unwrap().len(), 2);
    assert_output(member, "transparent", "external_payment", 100_000);
    assert_output(member, "ironwood", "owned_internal", 135_000);
    let payment = member["outputs"]
        .as_array()
        .unwrap()
        .iter()
        .find(|output| output["role"] == "external_payment")
        .unwrap();
    assert_eq!(payment["address_kind"], "transparent");
    assert_eq!(payment["receiver_kind"], "transparent");
    assert!(payment["address"] == source["recipient"]["address"]);
    let binding = *snapshot.review_binding().as_bytes();
    drop(snapshot);
    fixture_tests::assert_review_authority_faults(
        begun.review().clone().into_token(),
        retired,
        &binding,
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert!(matches!(
        review(begun.review()),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    independent_native_reviews::check("plain-t-mainnet.json", &capture);
}

#[test]
fn mainnet_owned_external_payment_projects_native_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
    let request = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(NetworkId::Mainnet),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    let member = capture.single_payment("mainnet", 10_000, 20_000, 20_000);
    let orchard = snapshot
        .pools()
        .iter()
        .find(|pool| pool.pool() == PoolId::Orchard)
        .unwrap();
    assert_eq!(orchard.input_zat(), 100_000);
    assert_output(member, "orchard", "owned_internal", 70_000);
    assert_output(member, "ironwood", "owned_external_payment", 10_000);
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    independent_native_reviews::check("owned-external.json", &capture);
}

#[test]
fn self_only_sapling_round_projects_strict_native_review_before_approval() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    let request = vizor_vault_test_host::round_fixture::retained_public_request(include_bytes!(
        "../../../../fixtures/sapling-self-only/ironwood/round-request.pb"
    ));
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    let value = &capture.parsed;
    assert_eq!(value["content"]["fee_zat"], 20_000);
    assert_eq!(value["content"]["total_leaving_zat"], 20_000);
    assert_eq!(value["content"]["pools"].as_array().unwrap().len(), 4);
    let member = capture.single_payment("testnet", 0, 20_000, 20_000);
    assert_sapling_sources(member, 2, 3);
    assert_output(member, "ironwood", "owned_internal", 1_980_000);
    assert_eq!(member["required_signatures"].as_array().unwrap().len(), 2);
    assert!(
        member["required_signatures"]
            .as_array()
            .unwrap()
            .iter()
            .all(|s| s["pool"] == "sapling")
    );
    assert_eq!(value["projected_response_geometry"]["canonical_bytes"], 419);
    assert_eq!(value["projected_response_geometry"]["fragment_count"], 1);
    assert!(!value.to_string().contains("sapling_proof_keys"));
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    independent_native_reviews::check("sapling-self.json", &capture);
}

#[test]
fn sapling_consolidation_projects_owned_nonzero_outputs() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    let request = vizor_vault_test_host::round_fixture::retained_public_request(include_bytes!(
        "../../../../fixtures/sapling-self-only/sapling/round-request.pb"
    ));
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    let value = &capture.parsed;
    assert_eq!(value["content"]["fee_zat"], 10_000);
    assert_eq!(value["content"]["total_leaving_zat"], 10_000);
    let member = capture.single_payment("testnet", 1_990_000, 10_000, 10_000);
    assert_sapling_sources(member, 0, 1);
    assert_output(member, "sapling", "owned_external_payment", 1_990_000);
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
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    independent_native_reviews::check("sapling-consolidation.json", &capture);
}

#[test]
fn sapling_payments_project_native_destination_and_debit() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    for (case, bytes) in [
        (
            "external-ironwood",
            include_bytes!(
                "../../../../fixtures/sapling-payments/external-ironwood/round-request.pb"
            )
            .as_slice(),
        ),
        (
            "transparent",
            include_bytes!("../../../../fixtures/sapling-payments/transparent/round-request.pb")
                .as_slice(),
        ),
        (
            "owned-transparent",
            include_bytes!(
                "../../../../fixtures/sapling-payments/owned-transparent/round-request.pb"
            )
            .as_slice(),
        ),
        (
            "transparent-script-hash",
            include_bytes!(
                "../../../../fixtures/sapling-payments/transparent-script-hash/round-request.pb"
            )
            .as_slice(),
        ),
    ] {
        let request = vizor_vault_test_host::round_fixture::retained_public_request(bytes);
        let begun = prepare_request(
            request.clone(),
            SpendPolicy::provisional_exact(
                crate::selected_network(),
                vizor_vault_core::SupportedConsensusBranch::Nu7,
            ),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let capture = capture_live_payment(&request, &snapshot);
        let value = &capture.parsed;
        let (gross_zat, fee_zat, leaving_zat, receiver) = match case {
            "external-ironwood" => (1_980_000, 20_000, 2_000_000, "orchard"),
            "owned-transparent" => (1_985_000, 15_000, 15_000, "transparent"),
            "transparent" | "transparent-script-hash" => {
                (1_985_000, 15_000, 2_000_000, "transparent")
            }
            _ => unreachable!("known public Sapling payment"),
        };
        let member = capture.single_payment("testnet", gross_zat, fee_zat, leaving_zat);
        if case == "external-ironwood" {
            assert_sapling_sources(member, 2, 3);
        } else {
            assert_sapling_sources(member, 0, 2);
        }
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
        assert_eq!(output["receiver_kind"], receiver);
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
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
        independent_native_reviews::check(&format!("payments/{case}.json"), &capture);
    }
}

#[test]
fn closed_policy_bounds_review_reservation_before_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let limits = crate::round_abi::closed_round_limits().unwrap();
    assert_eq!(limits.max_review_bytes(), 2_787_347);
    let begun = prepare_request(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits,
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let data = snapshot.data.as_ref().unwrap();
    assert!(!data.payload.is_empty());
    // SRVW v2 reserves the exact canonical envelope for this one member.
    assert_eq!(data.payload.len(), 1_999);
    assert_eq!(data.payload.capacity(), data.payload.len());
    assert!(data.payload.capacity() <= limits.max_review_bytes());
    assert_eq!(data.review_json.capacity(), data.review_json.len());
    assert!(data.review_json.len() <= crate::MAX_OUTPUT_BYTES);
    let weak = Arc::downgrade(data);
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert!(weak.upgrade().is_none());
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.closing.is_none());
    assert_eq!(viewing.scans.round.worker_count(), 0);
}

#[test]
fn pre_review_projection_accepts_current_shapes_and_enforces_each_frame_cap() {
    let ordinary = display::SIGNING_ROUND_RESPONSE_LIMIT;
    let pq = display::BONSAI_RESPONSE_LIMIT;
    for (shape, expected_count) in [
        (SigningRoundCapacityShape::LowIndices, 8),
        (SigningRoundCapacityShape::HighIndices, 8),
        (SigningRoundCapacityShape::WiderIndices, 9),
    ] {
        let fixture = signing_round_capacity_fixture(shape);
        let count = QrFrameEncoder::for_signing_round_response(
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
    for (limit, frames) in [(ordinary, 66), (pq, 149)] {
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
    let pq = display::BONSAI_RESPONSE_LIMIT;
    for (limit, bytes, frames) in [(ordinary, 57_570, 66), (pq, 131_072, 149)] {
        assert_eq!(
            validate_projected_response_geometry(bytes, frames, limit),
            Ok(())
        );
        assert_eq!(
            validate_projected_response_geometry(bytes, frames - 1, limit),
            Err(VaultNativeStatus::ResponseLimit)
        );
        assert_eq!(
            validate_projected_response_geometry(bytes + 1, (bytes + 1).div_ceil(882), limit),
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
    // The first case is one byte over the ordinary ceiling. The second mirrors
    // the synthetic Dart reply: both fields fit, but 1,765 bytes need three frames.
    for geometry in [(57_571, 66), (1_765, 2)] {
        PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some(geometry)));
        assert!(matches!(
            prepare_request(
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
        assert!(viewing.scans.round.closing.is_none());
        assert_eq!(viewing.scans.round.worker_count(), 0);
    }

    let fresh = prepare_request(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    terminal_cancel(fresh.terminal_cancel()).unwrap();
}

#[test]
fn an_ordinary_round_accepts_its_response_limit_before_approval() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some((57_570, 66))));
    let admitted = prepare_request(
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
        (SigningRoundCapacityShape::LowIndices, 6_946, 8),
        (SigningRoundCapacityShape::HighIndices, 7_042, 8),
        (SigningRoundCapacityShape::WiderIndices, 7_330, 9),
    ] {
        let capacity = signing_round_capacity_fixture(shape);
        assert_eq!(capacity.response.encode().unwrap().len(), expected_bytes);
        let actual_count = QrFrameEncoder::for_signing_round_response(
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
        let begun = prepare_request(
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
        let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
        COMPLETED_RESPONSE_OVERRIDE.with(|value| {
            assert!(value.replace(Some(capacity.response)).is_none());
        });
        let response = finish(lease, selection.payload.as_slice(), NOW_MS)
            .unwrap()
            .response;

        let metadata_snapshot = redisplay(&response, NOW_MS).unwrap();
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
            assert_eq!(
                first.modules().len(),
                (first.side() * first.side()).div_ceil(8)
            );
            assert_eq!(first.modules().last().unwrap() & 0x7f, 0);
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
    network: NetworkId,
    account: AccountCommitment,
    second: SigningRequest,
}

struct IndependentRoundSequence {
    round_zero: SigningRoundRequest,
    later: [SigningRequest; 2],
}

struct OwnedDependentRounds {
    round_zero: SigningRoundRequest,
    funding: SigningRequest,
    child: SigningRequest,
    fixture: OwnedLinkedFixtureBuild,
}

impl OwnedDependentRounds {
    fn later(&self) -> SigningRoundRequest {
        final_one_child_round(self.child.clone())
    }

    fn later_with(&self, child: SigningRequest) -> SigningRoundRequest {
        final_one_child_round(child)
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
    OwnedDependentRounds {
        round_zero: final_one_child_round(funding.clone()),
        funding,
        child,
        fixture,
    }
}

impl IndependentRoundSequence {
    fn later(&self, request_index: u32) -> SigningRoundRequest {
        final_one_child_round(self.later[usize::try_from(request_index - 1).unwrap()].clone())
    }
}

impl IndependentRoundPair {
    fn later(&self) -> SigningRoundRequest {
        final_one_child_round(self.second.clone())
    }
}

fn independent_two_round_requests() -> IndependentRoundPair {
    let account = retained_round_fixture(RetainedRoundCase::Ordinary)
        .account
        .account_commitment;
    let requests = [0_usize, 1].map(|ordinal| {
        let fixture =
            vizor_vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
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
        let fixture =
            vizor_vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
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
    IndependentRoundSequence {
        round_zero: final_one_child_round(first),
        later: [second, third],
    }
}

fn independent_round_pair(first: SigningRequest, second: SigningRequest) -> IndependentRoundPair {
    assert_eq!(first.network, second.network);
    assert_eq!(first.account_commitment, second.account_commitment);
    IndependentRoundPair {
        network: first.network,
        account: first.account_commitment,
        round_zero: final_one_child_round(first),
        second,
    }
}

fn nfkd_hidden_two_round_requests(
    selection: &fixture_tests::InstalledSelection,
) -> IndependentRoundPair {
    let first = nfkd_hidden_request(selection);
    let seed = nfkd_seed();
    let fixture =
        vizor_vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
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
    final_one_child_round(original.children()[0].request().clone())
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
    locations: &[vizor_vault_core::spend::SignatureLocation],
) -> Vec<(PoolId, u32)> {
    locations
        .iter()
        .map(|location| {
            let pool = match location.pool {
                vizor_vault_core::spend::ReviewPool::Transparent => PoolId::Transparent,
                vizor_vault_core::spend::ReviewPool::Sapling => PoolId::Sapling,
                vizor_vault_core::spend::ReviewPool::Orchard => PoolId::Orchard,
                vizor_vault_core::spend::ReviewPool::Ironwood => PoolId::Ironwood,
                vizor_vault_core::spend::ReviewPool::QuantumSafe => PoolId::QuantumSafe,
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
    ordinal: u32,
    child_request: &SigningRequest,
    expected: &[vizor_vault_core::spend::SignatureLocation],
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
        .verify_binding(round_request, ReviewHash::new(*approved.review.as_bytes()))
        .unwrap();
    let [original] = round_request.children() else {
        panic!("one original child")
    };
    assert_eq!(original.ordinal(), ordinal);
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
            .all(|signature| signature.signature.as_ref() != [0; 64])
    );
}

fn run_owned_dependent_positive(
    selection: &fixture_tests::InstalledSelection,
    seed: &[u8],
    operation_tag: u8,
    export_path: Option<std::path::PathBuf>,
) {
    let generated = build_separate_round_fixture(seed, crate::selected_network()).unwrap();
    let committed_child = generated.payment_pczt.clone();
    let requests = owned_dependent_rounds(
        generated,
        selection.account_commitment,
        &committed_child,
        operation_tag,
    );
    let first_request = requests.round_zero.clone();
    let first = prepare_request(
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
        approve(first.review(), first_binding, NOW_MS)
            .unwrap()
            .lease,
        selection.payload.as_slice(),
        NOW_MS,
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
    let second_request = requests.later();
    let second = prepare_next_request_through_intake(&second_request);
    assert_ne!(second.terminal_cancel(), first.terminal_cancel());
    assert!(redisplay(&first_response, NOW_MS).is_err());
    let second_review = review(second.review()).unwrap();
    // A previous response supplies no graph facts to this independent child.
    assert!(second_review.verified_intermediates().is_empty());
    let capture = capture_live_payment(&second_request, &second_review);
    let member = capture.single_payment("mainnet", 75_000, 10_000, 85_000);
    let fixture = &requests.fixture;
    assert!(member["effect_hash"] == hex::encode(fixture.payment_effect_hash));
    let [input] = member["transparent_inputs"].as_array().unwrap().as_slice() else {
        panic!("expected one transparent input")
    };
    assert_eq!(input["action_index"], fixture.payment_input_index);
    assert!(input["prevout_txid"] == hex::encode(fixture.funding_effect_hash));
    assert_eq!(input["prevout_index"], fixture.ephemeral_output_index);
    assert_eq!(input["value_zat"], fixture.ephemeral_value_zat);
    assert_eq!(fixture.ephemeral_value_zat, 85_000);
    assert!(input["pubkey"] == hex::encode(fixture.ephemeral_pubkey));
    assert_eq!(input["scope"], "external");
    assert_eq!(input["child_index"], fixture.ephemeral_index);
    assert_eq!(input["sighash_type"], 1);
    assert_eq!(input["sighash"].as_str().unwrap().len(), 64);
    assert_output(member, "transparent", "external_payment", 75_000);
    assert_eq!(member["outputs"][0]["address_kind"], "tex");
    let second_binding = second_review.review_binding();
    let second_approved = reviewing_owner_binding(second.review());
    drop(second_review);
    let second_lease = approve(second.review(), second_binding, NOW_MS)
        .unwrap()
        .lease;
    let second_response = finish(second_lease, selection.payload.as_slice(), NOW_MS)
        .unwrap()
        .response;
    assert_response_locations(
        &second_request,
        second_approved,
        0,
        &requests.child,
        &requests.fixture.payment_signature_locations,
    );
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let successor = viewing.scans.round.accepted.as_ref().unwrap();
        assert_eq!(
            successor.accepted.binding.request.request_digest,
            second_request.round_digest()
        );
        assert_eq!(successor.generation, selection.generation);
        assert_eq!(successor.terminal_cancel, second.terminal_cancel().0);
    }
    assert!(redisplay(&second_response, NOW_MS).is_ok());
    terminal_cancel(second.terminal_cancel()).unwrap();
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.accepted.is_none());
    assert!(viewing.scans.round.closing.is_none());
    drop(viewing);
    if let Some(path) = export_path {
        // Keep funding provenance separate from the independent payment request.
        write_new_artifact(
            &path.with_extension("funding-request.pb"),
            &first_request.encode().unwrap(),
        );
        capture.write_new(path);
    }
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
    accepted: Arc<PublishedRequest>,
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
    let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
    let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
    assert!(viewing.scans.round.closing.is_none());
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
    let begun = prepare_request(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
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

// A failed assertion must release the paused worker before the process-owner
// guard is dropped. In particular, a hidden close holds the network read lock.
type CleanupPause = &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>;

struct PausedWorker<T> {
    pause: CleanupPause,
    worker: Option<std::thread::JoinHandle<T>>,
}

impl<T: Send + 'static> PausedWorker<T> {
    fn start(pause: CleanupPause, work: impl FnOnce() -> T + Send + 'static) -> Self {
        arm_cleanup_pause(pause);
        let worker = Self {
            pause,
            worker: Some(std::thread::spawn(work)),
        };
        let (state, wake) = pause.get().unwrap();
        let (state, _) = wake
            .wait_timeout_while(
                state.lock().unwrap(),
                std::time::Duration::from_secs(10),
                |state| !state.reached,
            )
            .unwrap();
        let reached = state.reached;
        drop(state);
        assert!(reached, "cleanup worker did not reach its pause");
        worker
    }

    fn resume(mut self) -> T {
        release_cleanup_pause(self.pause);
        self.worker.take().unwrap().join().unwrap()
    }
}

impl<T> Drop for PausedWorker<T> {
    fn drop(&mut self) {
        if let Some(worker) = self.worker.take() {
            release_cleanup_pause(self.pause);
            // Preserve the triggering panic even if cleanup also fails.
            let _ = worker.join();
        }
    }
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
        independent_first_request(child, &future)
    };
    let begun = prepare_request(
        request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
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
    let begun = prepare_request(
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
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let response = finish(lease, &selection.payload, NOW_MS).unwrap().response;
    assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.accepted.is_none());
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
    let metadata = redisplay(&response, NOW_MS).unwrap();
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
    assert_eq!(
        first.modules().len(),
        (first.side() * first.side()).div_ceil(8)
    );
    assert_eq!(first.modules().last().unwrap() & 0x7f, 0);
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
    // Every slot of the schedule Rust sends: primary repairs followed by
    // each coarser cycle and its repairs. The slot after it is refused.
    let coarser: Vec<usize> = value["coarserFrameCounts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|count| count.as_u64().unwrap() as usize)
        .collect();
    let repair = value["repairFrameCount"].as_u64().unwrap() as usize;
    let cycles = coarser
        .iter()
        .flat_map(|&cycle| std::iter::repeat_n(cycle, 2 * cycle));
    let mut index = count;
    for cycle_count in std::iter::repeat_n(count, repair).chain(cycles) {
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
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let first = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let stale = RoundLease(first.0.clone());

    rollback_authorization(first).unwrap();
    let second = approve(begun.review(), binding, NOW_MS).unwrap().lease;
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
        let snapshot = worker_pending.then(|| redisplay(&response, NOW_MS).unwrap());
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            viewing.scans.round.set_worker_fault_for_test(true);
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
                viewing.scans.round.accepted.as_ref().unwrap().delivery,
                RoundDeliveryState::AwaitingExplicitAcknowledgement
            );
            viewing.scans.round.set_worker_fault_for_test(false);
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
                    .scans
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
    let begun = prepare_request(
        independent_first_request(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        &selection.payload,
        NOW_MS,
    )
    .unwrap()
    .response;
    assert_eq!(
        mark_delivery_lost(&response).unwrap(),
        RoundDeliveryState::DeliveryLost
    );
    assert!(redisplay(&response, NOW_MS).is_err());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn redisplay_snapshot_must_drain_before_delivery_loss_completes() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    let binding = review.review_binding();
    drop(review);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    let snapshot = redisplay(&response, NOW_MS).unwrap();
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
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review = review(begun.review()).unwrap();
    let binding = review.review_binding();
    drop(review);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    arm_redisplay_pause();
    let worker = std::thread::spawn(move || {
        reset_worker_drain_probe();
        let result = redisplay(&response, NOW_MS);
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
    drop(redisplay(&response, NOW_MS).unwrap());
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
    let begun = prepare_request(
        independent_first_request(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(begun.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    let display_snapshot = redisplay(&response, NOW_MS).unwrap();
    assert_eq!(
        conceal_request(begun.request_retire()),
        Err(VaultNativeStatus::Pending)
    );
    let address = crate::address_api::address_scan_begin();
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
            .scans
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
        assert!(viewing.scans.round.accepted.is_none());
        assert!(viewing.scans.round.closing.is_none());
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
    let retry = prepare_request(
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
        prepare_request(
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
fn an_unknown_consensus_branch_asks_for_a_vault_update_at_both_layers() {
    assert_eq!(
        map_prepare(
            vizor_vault_core::signing_round_verification::SigningRoundPrepareError::UnsupportedConsensusBranch
        ),
        VaultNativeStatus::UnsupportedVersion
    );
    assert_eq!(
        crate::branch_admission::failure(vizor_vault_core::Error::UnsupportedConsensusBranch),
        VaultNativeStatus::UnsupportedVersion
    );
}

#[test]
fn narrowed_sapling_refusals_preserve_their_native_causes() {
    assert_eq!(
        map_prepare(
            vizor_vault_core::signing_round_verification::SigningRoundPrepareError::ExternalSaplingRecipient
        ),
        VaultNativeStatus::ExternalSaplingRecipient
    );
    assert_eq!(
        map_prepare(
            vizor_vault_core::signing_round_verification::SigningRoundPrepareError::SaplingNewFunds
        ),
        VaultNativeStatus::SaplingNewFunds
    );
}

#[test]
fn orchard_inflow_preserves_its_native_refusal_before_approval() {
    assert_eq!(
        map_prepare(
            vizor_vault_core::signing_round_verification::SigningRoundPrepareError::OrchardInflow
        ),
        VaultNativeStatus::OrchardInflow
    );
    assert_ne!(
        VaultNativeStatus::OrchardInflow,
        VaultNativeStatus::InvalidInput
    );
}

#[test]
fn independent_preparation_checks_identity_and_needs_no_predecessor() {
    assert_eq!(
        map_prepare(
            vizor_vault_core::signing_round_verification::SigningRoundPrepareError::Binding
        ),
        VaultNativeStatus::BindingMismatch
    );
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let requests = independent_two_round_requests();
    let foreign_network = match requests.network {
        NetworkId::Mainnet => NetworkId::Testnet,
        NetworkId::Testnet => NetworkId::Mainnet,
    };
    for (network, account, expected) in [
        (
            foreign_network,
            requests.account,
            VaultNativeStatus::NetworkMismatch,
        ),
        (
            requests.network,
            AccountCommitment([0x42; 32]),
            VaultNativeStatus::BindingMismatch,
        ),
    ] {
        let child = SigningRequest::new(
            requests.second.request_id,
            network,
            account,
            requests.second.pczt().to_vec(),
        )
        .unwrap();
        assert_eq!(
            prepare_request(
                final_one_child_round(child),
                SpendPolicy::provisional(crate::selected_network()),
                limits()
            )
            .err(),
            Some(expected)
        );
    }
    let next = prepare_request(
        requests.later(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(review(next.review()).is_ok());
    terminal_cancel(next.terminal_cancel()).unwrap();
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .accepted
            .is_none()
    );
}

#[test]
fn prepare_resource_limit_is_typed_and_releases_its_exact_owner() {
    reset_worker_drain_probe();
    assert_eq!(
        map_finish(vizor_vault_store::native_operation::SigningRoundFinishError::ResourceLimit),
        VaultNativeStatus::ResourceLimit
    );
    assert_eq!(
        map_projection(
            vizor_vault_core::signing_round_verification::SigningRoundProjectionError::ResourceLimit
        ),
        VaultNativeStatus::ResourceLimit
    );
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let tiny_review = SigningRoundLimits::new(64, 4096, 64, 1, 64).unwrap();
    assert!(matches!(
        prepare_request(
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
    assert!(viewing.scans.round.closing.is_none());
    assert_eq!(viewing.scans.round.worker_count(), 0);
    drop(viewing);
    assert_worker_payloads_drained_before_claim();

    let retry = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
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
    let begun = prepare_request(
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
    assert_eq!(final_one_child_round(child).children()[0].ordinal(), 0);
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

fn retained_one_time_child(bytes: &[u8]) -> SigningRequest {
    let round = SigningRoundRequest::decode(bytes).unwrap();
    assert!(round.encode().unwrap() == bytes);
    let [child] = round.children() else {
        panic!("expected one public one-time member")
    };
    assert_eq!(child.ordinal(), 0);
    current_public_request(child.request())
}

#[test]
fn one_time_policy_off_rejects_receive_refund_and_mixed_before_round_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    for bytes in [
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.pb").as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.receive.pb").as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.refund.pb").as_slice(),
    ] {
        let child = retained_one_time_child(bytes);
        let result = prepare_request(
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
        assert!(viewing.scans.round.accepted.is_none());
        assert_eq!(viewing.scans.round.worker_count(), 0);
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
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.pb").as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.receive.pb").as_slice(),
        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.refund.pb").as_slice(),
    ] {
        let child = retained_one_time_child(bytes);
        let batch = SigningRoundRequest::new(
            LogicalOperationId::new([0x71; 32]),
            child.network,
            child.account_commitment,
            vec![
                SigningRoundRequestChild::new(0, standard.clone()),
                SigningRoundRequestChild::new(1, child.clone()),
            ],
        )
        .unwrap();
        for request in [final_one_child_round(child), batch] {
            let mut encoder = QrFrameEncoder::for_signing_round_request(&request, 200).unwrap();
            let fragments = (0..encoder.fragment_count())
                .map(|_| encoder.next_frame().unwrap())
                .collect::<Vec<_>>();
            let adopted = adopt_unified_first(&fragments[0]);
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
            let hidden = crate::round_camera_stopped_test(adopted.scan);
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
                crate::vault_round_approve(denied.review, observed.as_ptr(), observed.len(), NOW_MS)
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
            assert!(viewing.scans.round.accepted.is_none());
            assert_eq!(viewing.scans.round.worker_count(), 0);
            drop(viewing);
            for enabled in [1, 0] {
                assert_eq!(
                    crate::one_time_policy::POLICY.set(enabled),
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
    let later = retained_one_time_child(include_bytes!(
        "../../../../fixtures/mobile/one-time-mixed-request.pb"
    ));
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x71; 32]),
        later.network,
        later.account_commitment,
        vec![
            SigningRoundRequestChild::new(0, standard),
            SigningRoundRequestChild::new(1, later),
        ],
    )
    .unwrap();
    assert!(matches!(
        prepare_request(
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

fn one_time_review_request() -> SigningRoundRequest {
    final_one_child_round(retained_one_time_child(include_bytes!(
        "../../../../fixtures/mobile/one-time-mixed-request.pb"
    )))
}

#[test]
fn committed_review_rechecks_one_time_policy_before_snapshot() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    assert_eq!(crate::one_time_policy::POLICY.set(1), VaultNativeStatus::Ok);
    let begun = prepare_request(
        one_time_review_request(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(review(begun.review()).is_ok());
    // The public setter refuses changes while a round is active.
    crate::one_time_policy::POLICY.reset_for_test();
    assert!(matches!(
        review(begun.review()),
        Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
    ));
    assert_eq!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .worker_count(),
        0
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn preparation_rechecks_one_time_policy_before_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_one_time_testnet_selection();
    assert_eq!(crate::one_time_policy::POLICY.set(1), VaultNativeStatus::Ok);
    let worker = PausedWorker::start(&PREPARE_FINAL_FENCE_PAUSE, || {
        prepare_request(
            one_time_review_request(),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .map(|_| ())
    });
    crate::one_time_policy::POLICY.reset_for_test();
    assert_eq!(
        worker.resume(),
        Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
    );
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert_eq!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .worker_count(),
        0
    );
}

#[test]
fn replacement_rechecks_one_time_policy_and_preserves_previous_response() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_one_time_testnet_selection();
    assert_eq!(crate::one_time_policy::POLICY.set(1), VaultNativeStatus::Ok);
    let first = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let (begun, response) = publish_round_zero_predecessor(&selection, first);
    let worker = PausedWorker::start(&PREPARE_FINAL_FENCE_PAUSE, || {
        try_next_request_through_intake(&one_time_review_request()).map(|_| ())
    });
    crate::one_time_policy::POLICY.reset_for_test();
    assert_eq!(
        worker.resume(),
        Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
    );
    assert!(redisplay(&response, NOW_MS).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn preparation_rechecks_live_generation_before_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let worker = PausedWorker::start(&PREPARE_FINAL_FENCE_PAUSE, move || {
        prepare_request(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .map(|_| ())
    });
    viewing_api::owner().lock().unwrap().selection.generation += 1;
    assert_eq!(worker.resume(), Err(VaultNativeStatus::ViewingStale));
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    assert_eq!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .worker_count(),
        0
    );
}

#[test]
fn one_time_policy_mutation_rejected_during_first_round_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    assert_eq!(crate::one_time_policy::POLICY.set(1), VaultNativeStatus::Ok);
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.scans.round.accepted.is_none());
        assert_eq!(viewing.scans.round.worker_count(), 0);
    }
    assert_eq!(
        crate::one_time_policy::POLICY.set(0),
        VaultNativeStatus::Pending
    );
    assert!(crate::one_time_policy::POLICY.enabled());
    assert!(review(begun.review()).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert_eq!(crate::one_time_policy::POLICY.set(0), VaultNativeStatus::Ok);
}

#[test]
fn one_time_mixed_round_projects_sources_and_verifies_the_native_response() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(crate::one_time_policy::POLICY.set(1), VaultNativeStatus::Ok);
    let selection = install_one_time_testnet_selection();
    let selected = crate::viewing_api::snapshot().unwrap();
    let child = retained_one_time_child(include_bytes!(
        "../../../../fixtures/mobile/one-time-mixed-request.pb"
    ));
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
    let peer = vizor_vault_core::signing_round_verification::prepare_request(
        identity.signing_account(),
        SpendPolicy::provisional(crate::selected_network()),
        request.clone(),
        limits(),
    )
    .unwrap();
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    let member = capture.single_payment("testnet", 250_000, 15_000, 265_000);
    assert_output(member, "ironwood", "owned_internal", 65_000);
    assert_output(member, "ironwood", "external_payment", 250_000);
    assert_eq!(member["required_signatures"].as_array().unwrap().len(), 3);
    let inputs = member["inputs"].as_array().unwrap();
    assert_eq!(
        inputs
            .iter()
            .map(|i| i["address_source"].as_str().unwrap())
            .collect::<Vec<_>>(),
        ["refund", "one_time", "standard"]
    );
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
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
    assert!(redisplay(&response, NOW_MS).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert!(redisplay(&response, NOW_MS).is_err());
    independent_native_reviews::check("mixed.json", &capture);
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
            let begun = prepare_request(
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
                approve(begun.review(), binding, NOW_MS).unwrap().lease,
                selection.payload.as_slice(),
                NOW_MS,
            )
            .unwrap()
            .response;
            assert!(!redisplay(&response, NOW_MS).unwrap().metadata().is_empty());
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
        let begun = prepare_request(
            final_one_child_round(child),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding, NOW_MS).unwrap().lease,
            selection.payload.as_slice(),
            NOW_MS,
        )
        .unwrap()
        .response;
        assert!(redisplay(&response, NOW_MS).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        assert!(selection.hidden_context.is_some());
        let request = final_one_child_round(nfkd_hidden_request(&selection));
        let begun = prepare_request(
            request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding, NOW_MS).unwrap().lease,
            selection.payload.as_slice(),
            NOW_MS,
        )
        .unwrap()
        .response;
        assert!(redisplay(&response, NOW_MS).is_ok());
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

#[test]
fn terminal_cancel_revokes_before_review_worker_drains() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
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
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .closing
            .is_some()
    );
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .closing
            .is_none()
    );
}

#[test]
fn detached_retirement_blocks_other_cleanup_until_its_payload_drops() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    reset_worker_drain_probe();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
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
    let begun = prepare_request(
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
    let begun = prepare_request(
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
    let old = prepare_request(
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
    let replacement = prepare_request(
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
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let payload = selection.payload;
    arm_cleanup_pause(&FINISH_AUTHORIZATION_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload, NOW_MS));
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
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    reset_worker_drain_probe();
    assert_eq!(
        finish(lease, &[], NOW_MS).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert_worker_payloads_drained_before_claim();

    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let retry = prepare_request(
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
        let begun = prepare_request(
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
        let begun = prepare_request(
            independent_first_request(child, &future),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let response = finish(
            approve(begun.review(), binding, NOW_MS).unwrap().lease,
            selection.payload.as_slice(),
            NOW_MS,
        )
        .unwrap()
        .response;
        conceal_request(begun.request_retire()).unwrap();
        assert!(matches!(
            redisplay(&response, NOW_MS),
            Err(VaultNativeStatus::ViewingStale)
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
    let begun = prepare_request(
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
        let begun = prepare_request(
            fixture.request,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
        let duplicate = RoundLease(lease.0.clone());
        let payload = selection.payload.to_vec();
        arm_signing_pause();
        let worker = std::thread::spawn(move || {
            reset_worker_drain_probe();
            let result = finish(lease, &payload, NOW_MS);
            assert_worker_payloads_drained_before_claim();
            result
        });
        wait_for_signing_pause();
        assert!(matches!(
            finish(duplicate, selection.payload.as_slice(), NOW_MS),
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
                .scans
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
    let begun = prepare_request(
        independent_first_request(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    assert!(redisplay(&response, NOW_MS).is_ok());
    let (prefix, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
            .scans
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
fn next_request_hidden_close_retires_replacement_after_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_empty_hidden_selection();
    let requests = independent_two_round_requests();
    let first = prepare_request(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(first.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(first.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    let (prefix, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    let next = requests.later();
    let publication = PausedWorker::start(&PUBLICATION_RETIREMENT_DROP_PAUSE, move || {
        prepare_next_request_through_intake(&next)
    });
    assert!(prefix.upgrade().is_some());
    assert!(identity.upgrade().is_some());
    let active = publication.resume();
    assert!(prefix.upgrade().is_none());
    assert_eq!(
        redisplay(&response, NOW_MS).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert!(review(active.review()).is_ok());
    let context = selection.hidden_context.unwrap();
    let close_worker = PausedWorker::start(
        &LIFECYCLE_RETIREMENT_DROP_PAUSE,
        crate::vault_passphrase_context_close_begin,
    );
    assert!(prefix.upgrade().is_none());
    assert!(identity.upgrade().is_some());
    assert_eq!(
        crate::vault_passphrase_context_close_commit(context),
        VaultNativeStatus::Pending
    );
    let close = close_worker.resume();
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
    let begun = prepare_request(
        independent_first_request(child, &future),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    assert!(redisplay(&response, NOW_MS).is_ok());
    let (prefix, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
    assert!(viewing.scans.round.accepted.is_none());
    assert!(viewing.scans.round.closing.is_none());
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
    let lock = crate::viewing_api::session::test_commands::session_command(2, 0, 0);
    assert_eq!(lock.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::viewing_api::session::test_commands::session_command(3, now, lock.ticket).status,
        expected
    );
    assert_eq!(
        crate::viewing_api::session::test_commands::session_command(12, 0, lock.ticket).status,
        VaultNativeStatus::ViewingStale
    );
}

fn assert_failed_lock_retires_published_prefix(faulted: bool, fail_lock: impl FnOnce()) {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_empty_hidden_selection();
    let requests = independent_two_round_requests();
    let begun = prepare_request(
        requests.round_zero,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    assert!(redisplay(&response, NOW_MS).is_ok());
    let (prefix, identity) = {
        let mut viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        let roots = (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        );
        viewing.scans.round.set_worker_fault_for_test(faulted);
        roots
    };
    fail_lock();
    assert!(prefix.upgrade().is_none());
    assert!(identity.upgrade().is_none());
    assert!(redisplay(&response, NOW_MS).is_err());
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.accepted.is_none());
    assert!(viewing.scans.round.closing.is_none());
    assert_eq!(viewing.scans.round.worker_faulted(), faulted);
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
        assert_eq!(viewing.selection.generation, base.generation);
        viewing.scans.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Internal
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.selection.generation, base.generation);
        assert_eq!(
            viewing_api::selected_origin(&viewing),
            Some(viewing_api::SelectedOrigin::Base)
        );
        assert!(!viewing_api::selection_mutation_pending(&viewing));
        assert!(viewing.scans.round.closing.is_none());
        viewing.scans.round.set_worker_fault_for_test(false);
    }
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);

    let hidden = install_empty_hidden_selection();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.selection.generation, hidden.generation);
        viewing.scans.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        crate::vault_passphrase_context_close_begin().status,
        VaultNativeStatus::Internal
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.selection.generation, hidden.generation);
        assert_eq!(
            viewing_api::selected_origin(&viewing),
            Some(viewing_api::SelectedOrigin::Passphrase)
        );
        assert!(!viewing_api::selection_mutation_pending(&viewing));
        assert!(viewing.scans.round.closing.is_none());
        viewing.scans.round.set_worker_fault_for_test(false);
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
        generation: viewing_api::owner().lock().unwrap().selection.generation,
        owner: ClosingRoundOwner::Operation(
            vizor_vault_protocol::logical_manifest::LogicalOperationId::new([0x33; 32]),
        ),
        intent: ClosingIntent::Terminal,
    };
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.scans.round.closing = Some(ClosingRoundMarker {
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
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .closing
            .is_none()
    );
}

#[test]
fn external_transparent_parent_is_independent_but_must_precede_a_local_child() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let policy = || SpendPolicy::provisional(crate::selected_network());
    let request = linked_transparent_parent_split();
    let parent = prepare_request(request.clone(), policy(), limits()).unwrap();
    let snapshot = review(parent.review()).unwrap();
    capture_live_payment(&request, &snapshot);
    assert!(snapshot.verified_intermediates().is_empty());
    drop(snapshot);
    terminal_cancel(parent.terminal_cancel()).unwrap();

    // Within one request a child cannot precede the parent it spends.
    let linked = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent).request;
    let reversed = SigningRoundRequest::new(
        linked.operation_id(),
        linked.network(),
        linked.account_commitment(),
        linked
            .children()
            .iter()
            .rev()
            .enumerate()
            .map(|(index, child)| {
                SigningRoundRequestChild::new(index as u32, child.request().clone())
            })
            .collect(),
    )
    .unwrap();
    assert_eq!(
        prepare_request(reversed, policy(), limits()).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert!(matches!(
        crate::OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.accepted.is_none());
    assert!(viewing.scans.round.closing.is_none());
    assert_eq!(viewing.scans.round.worker_count(), 0);
}

#[test]
fn owned_transparent_dependency_completes_two_base_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    run_owned_dependent_positive(
        &selection,
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        0x91,
        std::env::var_os("VAULT_OWNED_TRANSPARENT_ROUND_REVIEW_EXPORT_PATH").map(Into::into),
    );
}

#[test]
fn owned_transparent_dependency_completes_two_nfkd_hidden_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    run_owned_dependent_positive(&selection, &nfkd_seed(), 0x93, None);
}

#[test]
fn owned_requests_reject_foreign_selection_and_review_stripped_parent_independently() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let base_seed = vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED;

    let foreign_fixture =
        build_separate_round_fixture(&base_seed, crate::selected_network()).unwrap();
    let foreign_child = foreign_fixture.payment_pczt.clone();
    let foreign = owned_dependent_rounds(
        foreign_fixture,
        selection.account_commitment,
        &foreign_child,
        0x95,
    );
    assert_eq!(
        prepare_request(
            foreign.round_zero,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.scans.round.accepted.is_none());
        assert!(viewing.scans.round.closing.is_none());
    }

    let mut stripped_parent =
        build_separate_round_fixture(&nfkd_seed(), crate::selected_network()).unwrap();
    stripped_parent.funding_pczt = stripped_parent.stripped_parent_pczt.clone();
    let child = stripped_parent.payment_pczt.clone();
    let stripped =
        owned_dependent_rounds(stripped_parent, selection.account_commitment, &child, 0x97);
    let independent = prepare_request(
        stripped.round_zero,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(independent.review()).unwrap();
    assert!(snapshot.verified_intermediates().is_empty());
    drop(snapshot);
    terminal_cancel(independent.terminal_cancel()).unwrap();
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.scans.round.accepted.is_none());
    assert!(viewing.scans.round.closing.is_none());
}

#[test]
fn next_independent_child_revalidates_source_and_keeps_predecessor_until_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = build_separate_round_fixture(
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        crate::selected_network(),
    )
    .unwrap();
    let stripped_child = fixture.stripped_child_pczt.clone();
    let correct_child = fixture.payment_pczt.clone();
    let requests =
        owned_dependent_rounds(fixture, selection.account_commitment, &stripped_child, 0x99);
    let (first, response) = publish_round_zero_predecessor(&selection, requests.round_zero.clone());
    let prior = exact_predecessor_snapshot();
    let activity = test_activity::counts();
    assert_eq!(
        try_next_request_through_intake(&requests.later()).err(),
        // The request leaves out a key path. Its funds are this account's.
        Some(VaultNativeStatus::UnsupportedRequest)
    );
    assert_exact_predecessor(&prior);
    let corrected = SigningRequest::new(
        requests.child.request_id,
        crate::selected_network(),
        selection.account_commitment,
        correct_child,
    )
    .unwrap();
    let second_request = requests.later_with(corrected.clone());
    let scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    intake_tests::feed(&scan.scan, &second_request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let RoundPreparationOutcome::Prepared(candidate) = prepare_hidden(&hidden).unwrap() else {
        panic!("fresh independent candidate")
    };
    assert!(candidate.replacement);
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    let value: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert!(
        value["content"]["verified_intermediates"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    let binding = snapshot.review_binding();
    drop(snapshot);
    assert_exact_accepted_owner(&prior);
    {
        let session = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("round")
        };
        let RoundSession::Staging(stage) = round.as_ref() else {
            panic!("prepared stage")
        };
        assert!(matches!(stage.phase, RoundStagePhase::Preparing(_)));
        assert!(Arc::ptr_eq(&stage.predecessor.published, &prior.accepted));
        assert!(Arc::ptr_eq(
            &stage.predecessor.value.response,
            &prior.response
        ));
        assert_eq!(stage.predecessor.value.binding, prior.binding);
        assert_eq!(
            stage.predecessor.value.acknowledgement,
            prior.acknowledgement
        );
    }
    assert!(redisplay(&response, NOW_MS).is_ok());
    assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
    assert_exact_predecessor(&prior);
    assert_eq!(test_activity::counts(), activity);
    // The prior request never committed the bytes of an independent future
    // child. The corrected, independently verified child is admissible.
    let second = prepare_next_request_through_intake(&second_request);
    assert_ne!(second.terminal_cancel(), first.terminal_cancel());
    let snapshot = review(second.review()).unwrap();
    assert!(snapshot.verified_intermediates().is_empty());
    assert_eq!(snapshot.review_binding(), binding);
    let approved = reviewing_owner_binding(second.review());
    drop(snapshot);
    let response = finish(
        approve(second.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    assert_response_locations(
        &second_request,
        approved,
        0,
        &corrected,
        &requests.fixture.payment_signature_locations,
    );
    assert!(redisplay(&response, NOW_MS).is_ok());
    assert_eq!(
        terminal_cancel(first.terminal_cancel()),
        Err(VaultNativeStatus::InvalidHandle)
    );
    drop(prior);
    terminal_cancel(second.terminal_cancel()).unwrap();
}

#[test]
fn next_request_replacement_phase_fences_reject_stale_authority() {
    for action in 0..2 {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let (old_wrapper, old_response) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
            let accepted = viewing.scans.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(PublishedRequest {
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
                let worker = PausedWorker::start(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE, move || {
                    cancel_intake(&scan.scan)
                });
                assert!(old_wrapper.upgrade().is_some());
                assert!(old_response.upgrade().is_some());
                assert!(
                    viewing_api::owner()
                        .lock()
                        .unwrap()
                        .scans
                        .round
                        .worker_count()
                        > 0
                );
                assert!(
                    viewing_api::owner()
                        .lock()
                        .unwrap()
                        .scans
                        .round
                        .closing
                        .is_none()
                );
                assert!(matches!(
                    crate::OWNER.get().unwrap().lock().unwrap().state,
                    SessionState::Idle
                ));
                assert_eq!(
                    redisplay(&response, NOW_MS).err(),
                    Some(VaultNativeStatus::InvalidHandle)
                );
                assert_eq!(
                    scan_begin(
                        SpendPolicy::provisional(crate::selected_network()),
                        limits(),
                    )
                    .err(),
                    Some(VaultNativeStatus::Pending)
                );
                worker.resume().unwrap();
            }
            1 => conceal_request(&request_retire).unwrap(),
            _ => unreachable!(),
        }
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
            assert!(viewing.scans.round.closing.is_none());
            assert_eq!(viewing.scans.round.worker_count(), 0);
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            redisplay(&response, NOW_MS).err(),
            Some(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            scan_begin(
                SpendPolicy::provisional(crate::selected_network()),
                limits()
            )
            .err(),
            Some(VaultNativeStatus::Pending)
        );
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
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
        let request = requests.later();
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let (worker, request_retire) = if preparing {
            intake_tests::feed(&scan.scan, &request);
            let hidden = camera_stopped(&scan.scan).unwrap().hidden;
            let worker = PausedWorker::start(&PREPARE_FINAL_FENCE_PAUSE, move || {
                acknowledge_hidden(&hidden).map(|_| ())
            });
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
            (worker, request_retire)
        } else {
            let mut encoder = QrFrameEncoder::for_signing_round_request(&request, 80).unwrap();
            let fragment = encoder.next_frame().unwrap();
            let scan_handle = scan.scan.clone();
            let worker = PausedWorker::start(&INTAKE_RECEIVE_PAUSE, move || {
                scan_frame(&scan_handle, &fragment).map(|_| ())
            });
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
            (worker, request_retire)
        };
        let (replacement, identity, generation, origin, terminal, delivery) = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(PublishedRequest {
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
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .worker_count()
                > 0
        );
        assert!(old_wrapper.upgrade().is_some());
        assert!(old_response.upgrade().is_some());
        assert_eq!(
            if preparing {
                conceal_request(&request_retire)
            } else {
                cancel_intake(&scan.scan)
            },
            Err(VaultNativeStatus::Pending)
        );
        // Only preparation holds an ExactStageGuard over both predecessor objects.
        assert_eq!(old_wrapper.upgrade().is_some(), preparing);
        assert_eq!(old_response.upgrade().is_some(), preparing);
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .worker_count()
                > 0
        );
        assert_eq!(worker.resume(), Err(VaultNativeStatus::ViewingStale));
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
            assert!(viewing.scans.round.closing.is_none());
            assert_eq!(viewing.scans.round.worker_count(), 0);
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
        let (old_wrapper, old_response, delivery) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
                accepted.delivery,
            )
        };
        let request = requests.later();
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
            let accepted = viewing.scans.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(PublishedRequest {
                binding: accepted.accepted.binding,
            });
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
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
            assert!(Arc::ptr_eq(
                &accepted.accepted,
                &replacement_weak.upgrade().unwrap()
            ));
            assert_eq!(accepted.delivery, delivery);
            assert!(viewing.scans.round.closing.is_none());
        }
        terminal_cancel(first.terminal_cancel()).unwrap();
        assert!(replacement_weak.upgrade().is_none());
    }

    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let fixture = build_separate_round_fixture(
            &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            crate::selected_network(),
        )
        .unwrap();
        let stripped_child = fixture.stripped_child_pczt.clone();
        let requests =
            owned_dependent_rounds(fixture, selection.account_commitment, &stripped_child, 0x9d);
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let (old_wrapper, old_response) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
        let request = requests.later();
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
            let accepted = viewing.scans.round.accepted.as_mut().unwrap();
            let replacement = Arc::new(PublishedRequest {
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
            Some(VaultNativeStatus::UnsupportedRequest)
        );
        assert!(old_wrapper.upgrade().is_none());
        assert!(old_response.upgrade().is_none());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.scans.round.accepted.as_ref().unwrap();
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
            assert!(viewing.scans.round.closing.is_none());
            assert_eq!(viewing.scans.round.worker_count(), 0);
        }
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        terminal_cancel(first.terminal_cancel()).unwrap();
        drop(replacement);
        drop(replacement_identity);
    }

    // After confirmed replacement there is no accepted predecessor. Currentness
    // checks belong to the new active request and selected generation.
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let second = prepare_next_request_through_intake(&requests.later());
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .accepted
                .is_none()
        );
        assert_eq!(
            terminal_cancel(first.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        let snapshot = review(second.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let review_handle = second.review().clone();
        arm_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let worker = std::thread::spawn(move || approve(&review_handle, binding, NOW_MS));
        wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        let generation = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let generation = viewing.selection.generation;
            viewing.selection.generation = generation.wrapping_add(1);
            generation
        };
        release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        viewing_api::owner().lock().unwrap().selection.generation = generation;
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .accepted
                .is_none()
        );
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            conceal_request(second.request_retire()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            terminal_cancel(second.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let second = prepare_next_request_through_intake(&requests.later());
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .accepted
                .is_none()
        );
        assert_eq!(
            terminal_cancel(first.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        let generation = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let generation = viewing.selection.generation;
            viewing.selection.generation = generation.wrapping_add(1);
            generation
        };
        assert_eq!(
            review(second.review()).err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        viewing_api::owner().lock().unwrap().selection.generation = generation;
        assert!(review(second.review()).is_ok());
        conceal_request(second.request_retire()).unwrap();
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .accepted
                .is_none()
        );
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            terminal_cancel(second.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let (first, _response) =
            publish_round_zero_predecessor(&selection, requests.round_zero.clone());
        let second = prepare_next_request_through_intake(&requests.later());
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .accepted
                .is_none()
        );
        assert_eq!(
            terminal_cancel(first.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        let snapshot = review(second.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let approved = approve(second.review(), binding, NOW_MS).unwrap();
        arm_signing_pause();
        let payload = selection.payload.to_vec();
        let worker = std::thread::spawn(move || finish(approved.lease, &payload, NOW_MS));
        wait_for_signing_pause();
        let generation = {
            let mut viewing = viewing_api::owner().lock().unwrap();
            let generation = viewing.selection.generation;
            viewing.selection.generation = generation.wrapping_add(1);
            generation
        };
        release_signing_pause();
        assert_eq!(
            worker.join().unwrap().err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        viewing_api::owner().lock().unwrap().selection.generation = generation;
        assert!(
            viewing_api::owner()
                .lock()
                .unwrap()
                .scans
                .round
                .accepted
                .is_none()
        );
        assert!(matches!(
            crate::OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        assert_eq!(
            terminal_cancel(second.terminal_cancel()),
            Err(VaultNativeStatus::InvalidHandle)
        );
    }
}

#[test]
fn next_request_independent_requests_complete_as_two_native_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let first = prepare_request(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first_review = review(first.review()).unwrap();
    let first_binding = first_review.review_binding();
    drop(first_review);
    let first_response = finish(
        approve(first.review(), first_binding, NOW_MS)
            .unwrap()
            .lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        assert_eq!(
            accepted.accepted.binding.request.request_digest,
            requests.round_zero.round_digest()
        );
    }
    let second_request = requests.later();
    let second = prepare_next_request_through_intake(&second_request);
    assert!(redisplay(&first_response, NOW_MS).is_err());
    assert_ne!(second.terminal_cancel(), first.terminal_cancel());
    assert_ne!(second.review(), first.review());
    assert_ne!(second.request_retire(), first.request_retire());
    let second_review = review(second.review()).unwrap();
    assert!(second_review.verified_intermediates().is_empty());
    let second_binding = second_review.review_binding();
    drop(second_review);
    let second_response = finish(
        approve(second.review(), second_binding, NOW_MS)
            .unwrap()
            .lease,
        selection.payload.as_slice(),
        NOW_MS,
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
        assert_eq!(compact.round_digest(), second_request.round_digest());
        assert!(!child.signatures().is_empty());
    }
    assert!(redisplay(&second_response, NOW_MS).is_ok());
    terminal_cancel(second.terminal_cancel()).unwrap();
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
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
            prepare_request(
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
            approve(begun.review(), binding, NOW_MS).unwrap().lease,
            selection.payload.as_slice(),
            NOW_MS,
        )
        .unwrap()
        .response;
        if round_index == 2 {
            terminal_cancel(begun.terminal_cancel()).unwrap();
            assert!(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .scans
                    .round
                    .accepted
                    .is_none()
            );
        } else {
            {
                let viewing = viewing_api::owner().lock().unwrap();
                let accepted = viewing.scans.round.accepted.as_ref().unwrap();
                assert_eq!(
                    accepted.accepted.binding.request.request_digest,
                    request.round_digest()
                );
            }
            next = Some(requests.later(round_index + 1));
            assert!(redisplay(&response, NOW_MS).is_ok());
        }
    }
}

#[test]
fn next_request_nfkd_hidden_selection_completes_distinct_rounds() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let requests = nfkd_hidden_two_round_requests(&selection);
    let first = prepare_request(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first_review = review(first.review()).unwrap();
    let first_binding = first_review.review_binding();
    drop(first_review);
    let first_response = finish(
        approve(first.review(), first_binding, NOW_MS)
            .unwrap()
            .lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        assert_eq!(accepted.origin, viewing_api::SelectedOrigin::Passphrase);
        assert_eq!(accepted.generation, selection.generation);
    }
    let second_request = requests.later();
    let second = prepare_next_request_through_intake(&second_request);
    assert!(redisplay(&first_response, NOW_MS).is_err());
    assert_ne!(second.terminal_cancel(), first.terminal_cancel());
    let second_review = review(second.review()).unwrap();
    let second_binding = second_review.review_binding();
    drop(second_review);
    let second_response = finish(
        approve(second.review(), second_binding, NOW_MS)
            .unwrap()
            .lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    assert!(redisplay(&second_response, NOW_MS).is_ok());
    terminal_cancel(second.terminal_cancel()).unwrap();
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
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
    let begun = prepare_request(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(begun.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let payload = selection.payload.to_vec();
    arm_cleanup_pause(&FINISH_PUBLICATION_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload, NOW_MS));
    wait_for_cleanup_pause(&FINISH_PUBLICATION_PAUSE);

    let prefix = {
        let viewing = viewing_api::owner().lock().unwrap();
        Arc::downgrade(&viewing.scans.round.accepted.as_ref().unwrap().accepted)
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
fn response_publication_counts_active_identity_after_predecessor_retirement() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let first = prepare_request(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(first.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let first_response = finish(
        approve(first.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    let (old_prefix, selected_identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    let next = requests.later();
    let second = prepare_next_request_through_intake(&next);
    assert!(redisplay(&first_response, NOW_MS).is_err());
    assert!(old_prefix.upgrade().is_none());
    let review_snapshot = review(second.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let lease = approve(second.review(), binding, NOW_MS).unwrap().lease;
    let payload = selection.payload.to_vec();
    arm_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let worker = std::thread::spawn(move || finish(lease, &payload, NOW_MS));
    wait_for_cleanup_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);

    assert!(old_prefix.upgrade().is_none());
    assert!(selected_identity.upgrade().is_some());
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    assert!(old_prefix.upgrade().is_none());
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
    let begun = prepare_request(
        requests.round_zero,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let review_snapshot = review(begun.review()).unwrap();
    let binding = review_snapshot.review_binding();
    drop(review_snapshot);
    let _response = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;

    arm_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    let request_token = begun.request_retire().clone();
    let stale = std::thread::spawn(move || conceal_request(&request_token));
    wait_for_cleanup_pause(&RETIREMENT_FINAL_FENCE_PAUSE);
    assert_eq!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
            .round
            .worker_count(),
        0
    );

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
fn next_request_failed_successor_guard_preserves_selection_and_escalation() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let requests = independent_two_round_requests();
    let first = prepare_request(
        requests.round_zero.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(first.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(first.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response;
    let (prior, identity) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
        )
    };
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.scans.round.accepted.as_ref().unwrap();
        assert_eq!(
            accepted.delivery,
            RoundDeliveryState::AwaitingExplicitAcknowledgement
        );
        assert!(Arc::ptr_eq(&accepted.accepted, &prior.upgrade().unwrap()));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &identity.upgrade().unwrap()
        ));
    }
    let next = requests.later();
    let second = prepare_next_request_through_intake(&next);
    assert_eq!(
        redisplay(&response, NOW_MS).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(
        terminal_cancel(first.terminal_cancel()),
        Err(VaultNativeStatus::InvalidHandle)
    );
    let snapshot = review(second.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(second.review(), binding, NOW_MS).unwrap().lease;
    let failed = PausedWorker::start(&EXACT_GUARD_FINAL_FENCE_PAUSE, move || {
        finish(lease, &[], NOW_MS)
    });
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.scans.round.accepted.is_none());
        assert!(prior.upgrade().is_none());
        assert!(Arc::ptr_eq(
            &viewing_api::selected_identity(&viewing).unwrap(),
            &identity.upgrade().unwrap()
        ));
        assert_eq!(
            viewing.scans.round.closing.as_ref().unwrap().intent,
            ClosingIntent::RequestLoss
        );
    }
    let token = second.terminal_cancel().clone();
    let terminal = PausedWorker::start(&RETIREMENT_DROP_PAUSE, move || terminal_cancel(&token));

    assert_eq!(failed.resume().err(), Some(VaultNativeStatus::InvalidInput));
    assert_eq!(
        closing_identity(&viewing_api::owner().lock().unwrap())
            .unwrap()
            .intent,
        ClosingIntent::Terminal
    );
    terminal.resume().unwrap();
    assert!(prior.upgrade().is_none());
    assert!(identity.upgrade().is_some());
}

#[test]
fn faulted_worker_ledger_rejects_direct_scan_before_installing_an_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.scans.round.set_worker_fault_for_test(true);
    }

    let result = crate::vault_custody_round_scan_begin();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.scans.round.worker_faulted());
        viewing.scans.round.set_worker_fault_for_test(false);
    }
    assert_eq!(result.status, VaultNativeStatus::Internal);
    assert!(result.scan.bytes.iter().all(|byte| *byte == 0));
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
}

#[test]
fn faulted_worker_ledger_rejects_direct_scan_without_replacing_response() {
    let _guard = crate::lock_process_owner_for_test();
    let (begun, response, _) = publish_base_response(false);
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.scans.round.set_worker_fault_for_test(true);
    }

    let result = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.scans.round.worker_faulted());
        viewing.scans.round.set_worker_fault_for_test(false);
    }
    assert!(matches!(result, Err(VaultNativeStatus::Internal)));
    assert!(redisplay(&response, NOW_MS).is_ok());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn cleanup_preflight_failures_leave_exact_owner_and_intent_unchanged() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        viewing.scans.round.set_worker_fault_for_test(true);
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
        assert!(viewing.scans.round.closing.is_none());
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(_)
        ));
        viewing.scans.round.set_worker_fault_for_test(false);
        viewing.scans.round.set_worker_count_for_test(usize::MAX);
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
        assert!(viewing.scans.round.closing.is_none());
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Round(_)
        ));
        viewing.scans.round.set_worker_count_for_test(0);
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
            viewing.scans.round.closing.as_ref().unwrap().intent,
            ClosingIntent::RequestLoss
        );
        viewing.scans.round.set_worker_fault_for_test(true);
    }
    assert_eq!(
        terminal_cancel(begun.terminal_cancel()),
        Err(VaultNativeStatus::Internal)
    );
    {
        let mut viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(
            viewing.scans.round.closing.as_ref().unwrap().intent,
            ClosingIntent::RequestLoss
        );
        viewing.scans.round.set_worker_fault_for_test(false);
    }
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn publication_preflight_faults_leave_the_signing_owner_unpublished() {
    for fault in [true, false] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let requests = independent_two_round_requests();
        let begun = prepare_request(
            requests.round_zero,
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let snapshot = review(begun.review()).unwrap();
        let binding = snapshot.review_binding();
        drop(snapshot);
        let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
        let payload = selection.payload.to_vec();
        arm_signing_pause();
        let worker = std::thread::spawn(move || finish(lease, &payload, NOW_MS));
        wait_for_signing_pause();
        {
            let mut viewing = viewing_api::owner().lock().unwrap();
            if fault {
                viewing.scans.round.set_worker_fault_for_test(true);
            } else {
                viewing.scans.round.set_worker_count_for_test(usize::MAX);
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
            assert!(viewing.scans.round.accepted.is_none());
            assert!(viewing.scans.round.closing.is_none());
            assert!(matches!(
                OWNER.get().unwrap().lock().unwrap().state,
                SessionState::Round(ref round)
                    if matches!(round.as_ref(), RoundSession::Active(ActiveRoundSession {
                        phase: ActiveRoundPhase::Signing(_),
                        ..
                    }))
            ));
            viewing.scans.round.set_worker_fault_for_test(false);
            viewing.scans.round.set_worker_count_for_test(0);
        }
        conceal_request(begun.request_retire()).unwrap();
    }
}

#[test]
fn signing_display_grace_preserves_review_and_response_only_until_lock() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_UNIFIED_SCAN);
    let background = |now| {
        assert_eq!(
            crate::vault_work_phase(ticket, crate::VAULT_WORK_PHASE_SIGNING_DISPLAY),
            VaultNativeStatus::Ok
        );
        let decision = crate::viewing_api::lifecycle::tests::auto_lock_event(3, now, 1, 30);
        assert_eq!(decision.lock, 0);
        assert_eq!(crate::vault_work_retirement(ticket), 0);
    };
    let binding = review(begun.review()).unwrap().review_binding();
    background(100);
    assert_eq!(
        crate::viewing_api::lifecycle::tests::auto_lock_event(1, 200, 1, 0).lock,
        0
    );
    let approval = approve(begun.review(), binding, NOW_MS).unwrap();
    let signed = finish(approval.lease, &selection.payload, NOW_MS).unwrap();
    background(NOW_MS + 100);
    assert_eq!(
        crate::viewing_api::lifecycle::tests::auto_lock_event(1, NOW_MS + 200, 1, 0).lock,
        0
    );
    drop(redisplay(&signed.response, NOW_MS + 300).unwrap());
    let last_background = NOW_MS + 400;
    background(last_background);
    assert_eq!(
        crate::viewing_api::lifecycle::tests::auto_lock_event(1, last_background + 30_000, 1, 0)
            .lock,
        1
    );
    assert_eq!(
        crate::vault_work_retirement(ticket),
        crate::VAULT_WORK_RETIRE_LOCK
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn signing_display_grace_excludes_hidden_review_and_response() {
    for signed in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_nfkd_hidden_selection();
        let begun = prepare_request(
            final_one_child_round(nfkd_hidden_request(&selection)),
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let binding = review(begun.review()).unwrap().review_binding();
        if signed {
            let approval = approve(begun.review(), binding, NOW_MS).unwrap();
            let result = finish(approval.lease, &selection.payload, NOW_MS).unwrap();
            drop(redisplay(&result.response, NOW_MS).unwrap());
        }

        assert!(!can_retain_display(&viewing_api::owner().lock().unwrap()));
        let ticket = crate::vault_work_begin(crate::VAULT_WORK_SIGNING_ROUND);
        assert_eq!(
            crate::vault_work_phase(ticket, crate::VAULT_WORK_PHASE_SIGNING_DISPLAY),
            VaultNativeStatus::Ok
        );
        let background =
            crate::viewing_api::lifecycle::tests::auto_lock_event(3, NOW_MS + 100, 1, 30);
        assert_eq!(background.lock, 0);
        // The retired display owes its cleanup, so the process is held for it.
        assert_eq!(background.timer_ms, 50);
        assert_eq!(
            crate::vault_work_retirement(ticket),
            crate::VAULT_WORK_RETIRE_BACKGROUND,
            "hidden display must retire during grace (signed={signed})"
        );
        terminal_cancel(begun.terminal_cancel()).unwrap();
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn signing_display_grace_excludes_actual_sapling_proof_keys() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_one_time_testnet_selection();
    let request = vizor_vault_test_host::round_fixture::retained_public_request(include_bytes!(
        "../../../../fixtures/sapling-self-only/ironwood/round-request.pb"
    ));
    let (begun, response) = publish_round_zero_predecessor(&selection, request);
    drop(redisplay(&response, NOW_MS).unwrap());
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_SIGNING_ROUND);
    assert_eq!(
        crate::vault_work_phase(ticket, crate::VAULT_WORK_PHASE_SIGNING_DISPLAY),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::viewing_api::lifecycle::tests::auto_lock_event(3, NOW_MS + 100, 1, 60).lock,
        0
    );
    assert_eq!(
        crate::vault_work_retirement(ticket),
        crate::VAULT_WORK_RETIRE_BACKGROUND
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn an_approval_window_counts_the_time_the_phone_sleeps() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let started = Instant::now();
    let slept = NOW_MS + 300_000;
    let first = approve(begun.review(), binding, NOW_MS).unwrap();
    let stale = RoundLease(first.lease.0.clone());

    // Only native's clock saw the sleep.
    assert_eq!(
        finish(RoundLease(stale.0.clone()), &selection.payload, slept).err(),
        Some(VaultNativeStatus::Expired)
    );
    assert!(started.elapsed() < SESSION_TIMEOUT);
    // A clock that moves back reopens nothing.
    assert_eq!(
        finish(RoundLease(stale.0.clone()), &selection.payload, NOW_MS).err(),
        Some(VaultNativeStatus::Expired)
    );
    assert!(!expire_round_if_needed().unwrap());

    rollback_authorization(first.lease).unwrap();
    assert_eq!(review(begun.review()).unwrap().review_binding(), binding);

    // The same review opens a whole new window, counted from its own approval.
    let retry = approve(begun.review(), binding, slept).unwrap();
    assert_eq!(
        finish(stale, &selection.payload, slept).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    let signed = finish(retry.lease, &selection.payload, slept + 60_000).unwrap();
    drop(redisplay(&signed.response, slept + 60_000).unwrap());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn a_signature_that_outlived_its_window_asleep_is_never_shown() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let signed = finish(lease, &selection.payload, NOW_MS).unwrap();
    assert_eq!(
        response_frame(&signed.response, 0).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    for now_ms in [NOW_MS + 300_000, NOW_MS] {
        assert_eq!(
            redisplay(&signed.response, now_ms).err(),
            Some(VaultNativeStatus::Expired)
        );
    }
    assert_eq!(
        response_frame(&signed.response, 0).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn invalid_native_reports_do_not_poison_finish_or_first_display() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    assert_eq!(
        finish(RoundLease(lease.0.clone()), &selection.payload, u64::MAX).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    let signed = finish(lease, &selection.payload, NOW_MS).unwrap();
    assert_eq!(
        redisplay(&signed.response, u64::MAX).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    drop(redisplay(&signed.response, NOW_MS).unwrap());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn an_approve_whose_window_overflows_returns_without_deadlock() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let handle = begun.review().clone();
    let (sender, receiver) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = sender.send(approve(&handle, binding, u64::MAX).err());
    });
    let error = receiver
        .recv_timeout(Duration::from_secs(5))
        .expect("an overflowing approval window must return without deadlocking");
    assert_eq!(error, Some(VaultNativeStatus::Internal));
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.scans.round.worker_count(), 0);
        assert!(viewing.scans.round.closing.is_none());
    }
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    rollback_authorization(lease).unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn first_display_rechecks_approval_at_the_publication_fence() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let signed = finish(lease, &selection.payload, NOW_MS).unwrap();
    let response = signed.response.clone();
    arm_redisplay_pause();
    let worker = std::thread::spawn(move || redisplay(&response, NOW_MS));
    wait_for_redisplay_pause();
    viewing_api::healthy_lock()
        .unwrap()
        .scans
        .round
        .observe_clock(NOW_MS + 3_600_000);
    release_redisplay_pause();
    assert_eq!(
        worker.join().unwrap().err(),
        Some(VaultNativeStatus::Expired)
    );
    {
        let session = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!("expected a retained round");
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("expected a retained response");
        };
        assert!(responded.value.undisplayed.is_some());
    }
    // Neither metadata retries nor frame reads may treat it as already shown.
    assert_eq!(
        redisplay(&signed.response, NOW_MS).err(),
        Some(VaultNativeStatus::Expired)
    );
    assert_eq!(
        response_frame(&signed.response, 0).err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn a_shown_response_has_no_deadline() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let signed = finish(lease, &selection.payload, NOW_MS).unwrap();
    drop(redisplay(&signed.response, NOW_MS + 60_000).unwrap());
    drop(redisplay(&signed.response, NOW_MS + 3_600_000).unwrap());
    drop(response_frame(&signed.response, 0).unwrap());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn lifecycle_wakes_at_the_approval_deadline_and_repeats_until_rollback() {
    use crate::viewing_api::{admission::VAULT_FACT_DEVICE_SAFE, lifecycle::*};
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let begun = prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let event = |event, now| vault_lifecycle_event(event, now, VAULT_FACT_DEVICE_SAFE, 0);
    let expires =
        |result: &VaultLifecycleResult| result.effects & LIFECYCLE_EFFECT_EXPIRE_APPROVAL != 0;
    assert_eq!(event(LIFECYCLE_WAKE, 0).wake_ms, 0);
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let wake_at = NOW_MS + 20_000;
    let armed = event(LIFECYCLE_WAKE, wake_at);
    assert!(!expires(&armed));
    assert_eq!(armed.wake_ms, NOW_MS + 300_000 - wake_at);
    // The timer slept too, so a foreground return reports the jump first.
    for source in [LIFECYCLE_ACTIVE, LIFECYCLE_WAKE, LIFECYCLE_WAKE] {
        let expired = event(source, NOW_MS + 300_000);
        assert!(expires(&expired));
        assert_ne!(expired.wake_ms, 0);
    }
    rollback_authorization(lease).unwrap();
    let settled = event(LIFECYCLE_WAKE, NOW_MS + 300_000);
    assert!(!expires(&settled));
    assert_eq!(settled.wake_ms, 0);
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn untimed_round_uses_one_finite_deadline_for_the_signing_action() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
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
    let approving = std::thread::spawn(move || approve(&review, binding, NOW_MS));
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
        assert_eq!(value.deadline, NOW_MS + 300_000);
        value.deadline
    };
    release_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    let approved = approving.join().unwrap().unwrap();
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
    let signing = std::thread::spawn(move || finish(approved.lease, &payload, NOW_MS));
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

    let display = redisplay(&finished.response, NOW_MS).unwrap();

    drop(display);
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
}

#[test]
fn atomic_time_approval_expiry_exports_no_lease() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::Ordinary);
    let begun = prepare_request(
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
    let erased = super::carrier::APPROVAL_LEASES_ERASED.load(std::sync::atomic::Ordering::SeqCst);
    let worker = std::thread::spawn(move || approve(&review, binding, NOW_MS));
    wait_for_cleanup_pause(&APPROVE_FINAL_FENCE_PAUSE);
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .observe_clock(NOW_MS + 300_000);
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
            .scans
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
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let payload = selection.payload.to_vec();
    arm_signing_pause();
    let worker = std::thread::spawn(move || finish(lease, &payload, NOW_MS));
    wait_for_signing_pause();
    viewing_api::owner()
        .lock()
        .unwrap()
        .scans
        .round
        .observe_clock(NOW_MS + 300_000);
    release_signing_pause();
    assert_eq!(
        worker.join().unwrap().err(),
        Some(VaultNativeStatus::Expired)
    );
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .scans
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
    let begun = prepare_request(
        fixture.request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let finished = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap();
    arm_redisplay_pause();
    let response = finished.response;
    let worker = std::thread::spawn(move || redisplay(&response, NOW_MS));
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
    let begun = prepare_request(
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
    use vizor_vault_core::signing_round_verification::SigningRoundPrepareError;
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

#[test]
fn an_incomplete_or_invalid_transaction_is_not_reported_as_another_account() {
    use vizor_vault_core::{
        signing_round_verification::SigningRoundPrepareError,
        spend::{MissingData, SpendError},
    };
    for (error, status) in [
        (
            SpendError::UnreviewableMemo,
            VaultNativeStatus::UnreviewableMemo,
        ),
        (
            SpendError::MissingData(MissingData::Memo),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            SpendError::InvalidCommitment(String::new()),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            SpendError::UnsupportedShape("version 7 payment"),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            SpendError::TransparentInput(String::new()),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (SpendError::InvalidBalance, VaultNativeStatus::InvalidInput),
        (
            SpendError::UnsupportedTransactionVersion,
            VaultNativeStatus::InvalidInput,
        ),
    ] {
        assert_eq!(
            map_prepare(SigningRoundPrepareError::InvalidTransaction(error)),
            status
        );
    }
}
