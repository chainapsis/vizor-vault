use super::*;
use serde_json::json;
use sha2::{Digest, Sha256};
use vault_core::bonsai::{PqAction, PqOutputKind, PqOutputRole};

const FAMILIES: [&str; 4] = ["send", "move_in", "move_out", "shielding"];
/// Transparent-funded requests that pay another wallet's post-quantum key, alone or
/// beside a claimed own payment. Review shows each as a send. Their request bytes are
/// generated here, outside the frozen four-action manifest.
const TRANSPARENT_SEND_FAMILIES: [&str; 2] = ["transparent_send", "transparent_mixed_send"];

fn contract_families() -> impl Iterator<Item = &'static str> {
    FAMILIES.into_iter().chain(TRANSPARENT_SEND_FAMILIES)
}

fn action_of(family: &str) -> &str {
    if TRANSPARENT_SEND_FAMILIES.contains(&family) {
        "send"
    } else {
        family
    }
}

fn has_own_payment(family: &str) -> bool {
    matches!(family, "send" | "move_in" | "transparent_mixed_send")
}

fn transparent_funded(family: &str) -> bool {
    matches!(
        family,
        "move_in" | "transparent_send" | "transparent_mixed_send"
    )
}

/// The committed request of a transparent-send family, which must be exactly what the
/// public test wallet builds. `VAULT_WRITE_ADAPTER_CONTRACTS=1` writes it.
fn transparent_send_request(family: &str) -> Vec<u8> {
    let (id, unsigned) = match family {
        "transparent_send" => (0xc1, move_in_external(&wallet())),
        "transparent_mixed_send" => (0xc2, move_in_mixed(&wallet())),
        other => panic!("unknown transparent send {other}"),
    };
    let bytes = request(id, &unsigned).encode().unwrap();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs")
        .join(format!("{family}.request.cbor"));
    crate::adapter_contracts::check_file(&path, &bytes);
    bytes.to_vec()
}

struct PublicReviewBuffer(VaultMobileBuffer);
impl Drop for PublicReviewBuffer {
    fn drop(&mut self) {
        // SAFETY: This guard owns the unchanged allocation returned by the ABI, released once.
        unsafe {
            crate::vault_mobile_free(std::mem::replace(&mut self.0, VaultMobileBuffer::empty()));
        }
    }
}

fn input_root() -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/adapter-contracts/pq-inputs")
}

fn output_kind(kind: PqOutputKind) -> &'static str {
    match kind {
        PqOutputKind::Ephemeral => "ephemeral",
        PqOutputKind::Transparent => "transparent",
        PqOutputKind::TransparentChange => "transparent_change",
        PqOutputKind::PqTransparent => "pq_transparent",
        PqOutputKind::Shielded => "shielded",
        PqOutputKind::ShieldedPayment => "shielded_payment",
    }
}

fn output_role(role: PqOutputRole) -> &'static str {
    match role {
        PqOutputRole::Intermediate => "intermediate",
        PqOutputRole::Recipient => "recipient",
        PqOutputRole::OwnAddressPayment => "own_address_payment",
        PqOutputRole::VerifiedReturn => "verified_return",
    }
}

fn capture_pq(family: &str) -> Value {
    capture_pq_with_authority_faults(family, false)
}

fn capture_pq_with_authority_faults(family: &str, authority_faults: bool) -> Value {
    let foreign_review =
        authority_faults.then(super::super::fixture_tests::retired_review_capability);
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let name = format!("{family}.request.cbor");
    let raw = if FAMILIES.contains(&family) {
        std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs")
                .join(&name),
        )
        .unwrap()
    } else {
        transparent_send_request(family)
    };
    let request = PqTransparentRequest::decode(&raw).unwrap();
    if FAMILIES.contains(&family) {
        let source = std::fs::read(input_root().join(&name)).unwrap();
        let original = PqTransparentRequest::decode(&source).unwrap();
        assert_eq!(request.request_id(), original.request_id());
        assert_eq!(request.network(), original.network());
        assert_eq!(request.pczt(), original.pczt());
        assert!(request.funding().eq(original.funding()));
    }
    assert_eq!(request.encode().unwrap().as_slice(), raw);
    assert_eq!(request.network(), NetworkId::Testnet);
    assert_eq!(request.account_commitment(), testnet_account(None));
    capture_selected_pq(family, request, &raw, foreign_review).0
}

fn capture_selected_pq(
    family: &str,
    request: PqTransparentRequest,
    raw: &[u8],
    foreign_review: Option<VaultNativeToken>,
) -> (Value, Zeroizing<Vec<u8>>) {
    let selected = viewing_api::snapshot().unwrap();
    let account = selected.identity.account_export().unwrap();
    assert_eq!(account.network, crate::selected_network());
    assert_eq!(request.network(), account.network);
    assert!(request.account_commitment() == account.account_commitment);
    let network = match account.network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    };
    let before = signing_activity();
    let identity = RoundRequest::Pq(request.clone()).identity().unwrap();
    // The existing app-path helper calls neutral begin/adopt, every camera frame,
    // camera-stopped and hidden acknowledgement. It does not prepare requests directly.
    let reviewed = review(&request).unwrap();
    assert_eq!(reviewed.outcome, 1);
    let snapshot =
        crate::round_api::review(&RoundReviewHandle::from_token(reviewed.review.clone())).unwrap();
    let native = crate::vault_custody_round_review(reviewed.review.clone());
    let buffer = PublicReviewBuffer(native.review_json);
    assert_eq!(native.status, VaultNativeStatus::Ok);
    assert_eq!(native.review.bytes, reviewed.review.bytes);
    assert_eq!(
        native.review_binding.as_slice(),
        snapshot.review_binding().as_bytes()
    );
    assert!(!buffer.0.data.is_null());
    assert!(buffer.0.len > 0);
    // SAFETY: The guard owns these readable bytes until after parsing; it releases them once.
    let bytes = unsafe { std::slice::from_raw_parts(buffer.0.data, buffer.0.len) };
    assert_eq!(bytes, snapshot.review_json());
    let projected: Value = serde_json::from_slice(bytes).unwrap();
    assert_eq!(projected["schema_version"], 1);
    assert_eq!(projected["purpose"], "pq_transparent");
    assert_eq!(projected["profile"], "signing_request");
    assert_eq!(projected["member_count"], 1);
    assert_eq!(projected["network"], network);
    assert_eq!(
        projected["account_commitment"],
        hex::encode(request.account_commitment().as_bytes())
    );
    for removed in [
        "manifest_digest",
        "round_index",
        "roundCount",
        "first_ordinal",
        "end_ordinal",
        "final_round",
        "expected_prefix_digest",
        "projected_prefix_digest",
    ] {
        assert!(projected.get(removed).is_none());
    }
    let proof = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Active(active) = round.as_ref() else {
            panic!("active")
        };
        let ActiveRoundPhase::Reviewing(reviewing) = &active.phase else {
            panic!("reviewing")
        };
        let RoundPrepared::Pq(prepared) = &reviewing.prepared else {
            panic!("PQ carrier")
        };
        assert_eq!(reviewing.generation, selected.generation);
        assert!(Arc::ptr_eq(
            snapshot.data.as_ref().unwrap(),
            &reviewing.review
        ));
        assert!(reviewing.binding.review.as_bytes() == &native.review_binding);
        assert_eq!(reviewing.binding.request, identity);
        assert!(prepared.request() == &request);
        let facts = prepared.review();
        assert_eq!(native.review_binding.as_slice(), facts.hash().as_bytes());
        assert_eq!(
            projected["request_digest"],
            hex::encode(request.request_digest().as_bytes())
        );
        assert_eq!(
            projected["operation_id"],
            hex::encode(request.request_id().as_bytes())
        );
        assert_eq!(
            projected["review_binding"],
            hex::encode(facts.hash().as_bytes())
        );
        let content = &projected["content"];
        assert_eq!(content["network"], network);
        assert_eq!(
            content["account_commitment"],
            hex::encode(request.account_commitment().as_bytes())
        );
        assert_eq!(content["input_zat"], facts.input_value());
        assert_eq!(content["headline_zat"], facts.headline_value());
        assert_eq!(content["recipient_count"], facts.recipient_count());
        assert_eq!(content["fee_zat"], facts.fee());
        assert_eq!(content["fee_above_standard"], facts.fee_above_standard());
        assert_eq!(
            content["change_index_unusual"],
            facts.change_index_unusual()
        );
        assert_eq!(content["total_leaving_zat"], facts.total_leaving());
        assert_eq!(content["kept_zat"], facts.kept_value());
        assert_eq!(content["expiry_height"], facts.expiry_height());
        let action = match facts.action() {
            PqAction::TexPayment => "tex_payment",
            PqAction::Send => "send",
            PqAction::MoveIn => "move_in",
            PqAction::MoveOut => "move_out",
            PqAction::Shielding => "shielding",
        };
        assert_eq!(action_of(family), action);
        assert_eq!(content["action"], action);
        let outputs: Vec<_> = facts.outputs().iter().map(|output| json!({
            "kind": output_kind(output.kind()), "address": output.address(), "amount_zat": output.value(),
            "role": output_role(output.role()), "headline": output.in_headline(facts.action())
        })).collect();
        assert_eq!(content["outputs"], json!(outputs));
        if has_own_payment(family) {
            assert!(outputs.iter().any(
                |output| output["role"] == "own_address_payment" && output["headline"] == true
            ));
            assert!(facts.recipient_count() > 0);
        }
        if TRANSPARENT_SEND_FAMILIES.contains(&family) {
            // The other wallet's output: its full address and amount, sent, leaving.
            let paid: Vec<_> = facts
                .outputs()
                .iter()
                .filter(|output| output.role() == PqOutputRole::Recipient)
                .collect();
            let [paid] = paid.as_slice() else {
                panic!("one external recipient")
            };
            assert_eq!(paid.kind(), PqOutputKind::PqTransparent);
            assert!(!paid.is_claimed_own_key() && paid.in_headline(facts.action()));
            assert!(paid.address().starts_with("tutest1"));
            assert_eq!(
                outputs
                    .iter()
                    .filter(|output| output["address"] == paid.address()
                        && output["amount_zat"] == paid.value()
                        && output["role"] == "recipient"
                        && output["headline"] == true)
                    .count(),
                1
            );
            assert_eq!(facts.kept_value(), 0);
            assert_eq!(facts.total_leaving(), facts.headline_value() + facts.fee());
            assert_eq!(facts.total_leaving(), facts.input_value());
        }
        let geometry = snapshot.projected_response_geometry();
        let (kind, size, frames) = if transparent_funded(family) {
            ("transparent", 211, 1)
        } else {
            ("pq_transparent", 7_890, 14)
        };
        assert_eq!(content["input_kind"], kind);
        assert_eq!(geometry.canonical_bytes, size);
        assert_eq!(geometry.fragment_count, frames);
        assert!(geometry.max_qr_side.is_none() && geometry.qr_payload_bytes.is_none());
        assert!(projected["projected_response_geometry"]["max_qr_side"].is_null());
        assert!(projected["projected_response_geometry"]["qr_payload_bytes"].is_null());
        assert_eq!(
            projected["projected_response_geometry"]["canonical_bytes"],
            geometry.canonical_bytes
        );
        assert_eq!(
            projected["projected_response_geometry"]["fragment_count"],
            geometry.fragment_count
        );
        json!({"request_id": hex::encode(request.request_id().as_bytes()),
            "request_digest": hex::encode(request.request_digest().as_bytes()),
            "account_commitment": hex::encode(request.account_commitment().as_bytes()),
            "review_binding": hex::encode(facts.hash().as_bytes()), "review_hash_version": 1,
            "outputs": outputs, "action": action, "input_zat": facts.input_value(),
            "headline_zat": facts.headline_value(), "recipient_count": facts.recipient_count(),
            "kept_zat": facts.kept_value(), "total_leaving_zat": facts.total_leaving()})
    };
    let binding = *snapshot.review_binding().as_bytes();
    let review_json = Zeroizing::new(bytes.to_vec());
    drop(buffer);
    drop(snapshot);
    if let Some(foreign_review) = foreign_review {
        super::super::fixture_tests::assert_review_authority_faults(
            reviewed.review.clone(),
            foreign_review,
            &binding,
        );
    }
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_eq!(signing_activity(), before);
    let capture = json!({"family": family, "review": projected, "binding_proof": proof,
        "request_cbor_sha256": hex::encode(Sha256::digest(raw))});
    (capture, review_json)
}

#[test]
fn pq_reviews_reject_foreign_owner_context_and_binding_without_consumption() {
    for family in FAMILIES {
        capture_pq_with_authority_faults(family, true);
    }
}

#[test]
#[ignore = "exports public frozen PQ requests and their actual app reviews"]
fn export_pq_adapter_capture() {
    if std::env::var("VAULT_PQ_INPUT_EXPORT").as_deref() == Ok("1") {
        let directory = input_root();
        assert!(
            !directory.exists(),
            "preserve the original public request bytes"
        );
        std::fs::create_dir_all(&directory).unwrap();
        for ((family, unsigned), id) in FAMILIES.into_iter().zip(each_kind()).zip(0xb1u8..) {
            let request = request(id, &unsigned);
            std::fs::write(
                directory.join(format!("{family}.request.cbor")),
                request.encode().unwrap(),
            )
            .unwrap();
        }
        std::fs::write(directory.join("manifest.json"), serde_json::to_vec_pretty(&json!({
            "public_fixture": true, "public_entropy_hex": "00".repeat(32), "passphrase": "",
            "network": "testnet", "builder": "vault_test_host::pq_wallet::PqWallet::public",
            "builder_sha256": hex::encode(Sha256::digest(std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../vault-test-host/src/pq_wallet.rs")).unwrap())),
            "normalized_fields": [], "families": FAMILIES
        })).unwrap()).unwrap();
    }
    let output =
        std::path::PathBuf::from(std::env::var_os("VAULT_PQ_CAPTURE_EXPORT_PATH").unwrap());
    assert!(output.is_absolute());
    let captures: Vec<_> = FAMILIES.into_iter().map(capture_pq).collect();
    std::fs::write(output, serde_json::to_vec_pretty(&captures).unwrap()).unwrap();
}

fn different_hex(value: &Value) -> Value {
    let original = value.as_str().unwrap();
    json!(format!(
        "{}{}",
        if original.starts_with('0') { "1" } else { "0" },
        &original[1..]
    ))
}

fn family_contract(family: &str) -> Value {
    contract_cases(family, capture_pq(family))
}

fn contract_cases(family: &str, mut capture: Value) -> Value {
    let original = capture.as_object_mut().unwrap().remove("review").unwrap();
    let mut cases = vec![json!({"id": "valid", "status": 0, "review": original})];
    let mut add =
        |id: &str, review: Value| cases.push(json!({"id": id, "status": 0, "review": review}));
    let mut schema = original.clone();
    schema["schema_version"] = json!(99);
    add("wrong_schema", schema);
    let mut binding = original.clone();
    binding["review_binding"] = different_hex(&original["review_binding"]);
    add("wrong_binding", binding);
    let mut content = original.clone();
    content["content"]["unrecognized"] = json!(true);
    add("unknown_content_field", content);
    let mut interval = original.clone();
    interval["member_count"] = json!(2);
    add("member_count", interval);
    let mut role = original.clone();
    role["content"]["outputs"][0]["role"] = json!("claimed_change");
    add("obsolete_role", role);
    let mut output = original.clone();
    output["content"]["outputs"][0]["unrecognized"] = json!(true);
    add("unknown_output_field", output);
    for (field, id) in [
        ("total_leaving_zat", "total_leaving_conflict"),
        ("headline_zat", "headline_conflict"),
    ] {
        let mut changed = original.clone();
        changed["content"][field] = json!(original["content"][field].as_u64().unwrap() + 1);
        add(id, changed);
    }
    if has_own_payment(family) {
        let mut changed = original.clone();
        let own = changed["content"]["outputs"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .find(|output| output["role"] == "own_address_payment")
            .unwrap();
        own["role"] = json!("verified_return");
        add("own_role_conflict", changed);
    }
    let mut fee = original.clone();
    fee["content"]["fee_zat"] = json!("not-an-integer");
    add("wrong_fee_type", fee);
    let mut outputs = original.clone();
    outputs["content"]["outputs"] = json!(vec![
        original["content"]["outputs"][0].clone();
        vault_protocol::signing_limits::MAX_PQ_OUTPUTS + 1
    ]);
    add("oversized_outputs", outputs);
    let mut geometry = original.clone();
    geometry["projected_response_geometry"]["fragment_count"] =
        json!(vault_protocol::signing_limits::PQ_RESPONSE.frames + 1);
    add("oversized_geometry", geometry);
    // These are existing transport mappings, not refusals from the valid captures.
    cases.push(json!({"id": "status_32", "status": 32, "review": original}));
    cases.push(json!({"id": "status_33", "status": VaultNativeStatus::PqTransparentNotOwned as u32, "review": original}));
    capture["cases"] = json!(cases);
    capture
}

pub(in crate::round_api) fn pq_adapter_contract() -> Value {
    let provenance: Value =
        serde_json::from_slice(&std::fs::read(input_root().join("manifest.json")).unwrap())
            .unwrap();
    assert_eq!(provenance["public_fixture"], true);
    assert_eq!(provenance["public_entropy_hex"], "00".repeat(32));
    assert_eq!(provenance["passphrase"], "");
    assert_eq!(provenance["normalized_fields"], json!([]));
    json!({"schema": "vault.pq-review-adapter-contract.v1", "public_fixture": true,
        "normalized_fields": [], "provenance": provenance,
        "families": contract_families().map(family_contract).collect::<Vec<_>>()})
}

#[test]
fn actual_pq_camera_captures_four_actions() {
    let captures: Vec<_> = FAMILIES.into_iter().map(capture_pq).collect();
    let digests: std::collections::BTreeSet<_> = captures
        .iter()
        .map(|capture| capture["request_cbor_sha256"].as_str().unwrap())
        .collect();
    assert_eq!(digests.len(), 4);
}

// Only the field names are shared. Each decoder still validates its own values.
fn pq_content_keys(contract: &Value) -> std::collections::BTreeSet<&str> {
    let families = contract["families"].as_array().unwrap();
    assert_eq!(families.len(), contract_families().count());
    let mut schemas = families
        .iter()
        .zip(contract_families())
        .map(|(capture, family)| {
            assert_eq!(capture["family"], family);
            let valid = &capture["cases"][0];
            assert_eq!(valid["id"], "valid");
            assert_eq!(valid["status"], 0);
            valid["review"]["content"]
                .as_object()
                .unwrap()
                .keys()
                .map(String::as_str)
                .collect::<std::collections::BTreeSet<_>>()
        });
    let keys = schemas.next().unwrap();
    assert_eq!(keys.len(), 14);
    for schema in schemas {
        assert_eq!(schema, keys, "PQ families disagree on content keys");
    }
    for key in &keys {
        assert!(
            !key.is_empty()
                && key
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
        );
    }
    keys
}

fn check_pq_key_sources(keys: &std::collections::BTreeSet<&str>) {
    let header = "// Generated from pq-review.json by pq_adapter_contract_matches_live_owner. Do not edit.\n";
    let fields = |quote: char, indent: &str| {
        keys.iter()
            .map(|key| format!("{indent}{quote}{key}{quote},\n"))
            .collect::<String>()
    };
    let native = fields('"', "    ");
    let dart = fields('\'', "  ");
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../app");
    for (path, source) in [
        (
            "android/app/src/main/kotlin/com/keplr/vizor/vault/PqReviewKeys.kt",
            format!(
                "{header}package com.keplr.vizor.vault\n\ninternal val pqReviewContentKeys = setOf(\n{native})\n"
            ),
        ),
        (
            "ios/Runner/PqReviewKeys.swift",
            format!(
                "{header}enum PqReviewKeys {{\n  static let content: Set<String> = [\n{native}  ]\n}}\n"
            ),
        ),
        (
            "lib/core/review/pq_review_keys.dart",
            format!("{header}const pqReviewContentKeys = <String>{{\n{dart}}};\n"),
        ),
    ] {
        crate::adapter_contracts::check_file(&root.join(path), source.as_bytes());
    }
}

#[test]
fn pq_adapter_contract_matches_live_owner() {
    let contract = pq_adapter_contract();
    let keys = pq_content_keys(&contract);
    check_pq_key_sources(&keys);
    crate::adapter_contracts::check("pq-review.json", contract);
}

mod mainnet {
    use super::*;

    fn verify_action(family: &str, content: &Value, fee: u64) {
        let (input, kept, headline, recipients) = match family {
            "send" => (COIN_VALUE, 0, COIN_VALUE - fee, 2),
            "move_in" => (
                2 * COIN_VALUE,
                SEND_VALUE,
                2 * COIN_VALUE - SEND_VALUE - fee,
                1,
            ),
            "move_out" | "shielding" => (COIN_VALUE, COIN_VALUE - fee, COIN_VALUE - fee, 0),
            _ => panic!("unknown public action"),
        };
        assert_eq!(content["input_zat"], input);
        assert_eq!(content["kept_zat"], kept);
        assert_eq!(content["headline_zat"], headline);
        assert_eq!(content["recipient_count"], recipients);
        assert_eq!(content["total_leaving_zat"], input - kept);
        assert_eq!(content["fee_zat"], fee);
        assert_eq!(content["fee_above_standard"], false);
        assert_eq!(content["change_index_unusual"], false);
        let outputs = content["outputs"].as_array().unwrap();
        let kinds: &[&str] = match family {
            "send" => &["transparent", "pq_transparent"],
            "move_in" => &["transparent_change", "pq_transparent"],
            "move_out" => &["transparent_change"],
            "shielding" => &["shielded"],
            _ => unreachable!(),
        };
        assert_eq!(outputs.len(), kinds.len());
        for (output, kind) in outputs.iter().zip(kinds) {
            assert_eq!(output["kind"], *kind);
        }
        if matches!(family, "send" | "move_in") {
            assert_eq!(outputs[0]["amount_zat"], SEND_VALUE);
            assert_eq!(outputs[1]["role"], "own_address_payment");
        }
    }

    #[test]
    fn camera_reviews_bind_all_four_actions_and_reject_foreign_authority() {
        let retired = crate::round_api::fixture_tests::retired_review_capability();
        let _guard = crate::lock_process_owner_for_test();
        let network = NetworkId::Mainnet;
        let selection = install_on(network);
        let selected = viewing_api::snapshot().unwrap();
        let account = selected.identity.account_export().unwrap();
        assert_eq!(account.network, network);
        assert!(account.account_commitment == selection.account_commitment);
        assert!(account.account_commitment == account_for(network, None));
        assert!(account.account_commitment != testnet_account(None));
        let actions = actions_for(&PqWallet::public_on(network, "").unwrap());
        let mut digests = std::collections::BTreeSet::new();
        for (index, family) in FAMILIES.into_iter().enumerate() {
            let id = 0xd1 + u8::try_from(index).unwrap();
            let raw = request_for(id, network, selection.account_commitment, &actions[index])
                .encode()
                .unwrap();
            let request = PqTransparentRequest::decode(&raw).unwrap();
            assert!(request.encode().unwrap().as_slice() == raw.as_slice());
            assert!(request.request_id() == RequestId::new([id; 32]));
            assert_eq!(request.network(), network);
            assert!(request.account_commitment() == selection.account_commitment);
            assert!(digests.insert(*request.request_digest().as_bytes()));
            let before = signing_activity();
            let expected = selected.identity.review_pq_transparent(&request).unwrap();
            {
                let unsigned = &actions[index];
                assert!(request.pczt() == unsigned.pczt.as_slice());
                assert!(
                    request
                        .funding()
                        .eq(unsigned.funding.iter().map(Vec::as_slice))
                );
                assert_eq!(expected.fee(), unsigned.fee);
            }
            let (capture, bytes) =
                capture_selected_pq(family, request, &raw, Some(retired.clone()));
            assert_retired();
            assert_eq!(signing_activity(), before);
            let review = &capture["review"];
            assert!(review["review_binding"] == hex::encode(expected.hash().as_bytes()));
            verify_action(family, &review["content"], expected.fee());
            let contract = contract_cases(family, capture);
            let cases = contract["cases"].as_array().unwrap();
            let expected_count = if matches!(family, "send" | "move_in") {
                15
            } else {
                14
            };
            assert_eq!(cases.len(), expected_count);
            assert_eq!(cases[0]["id"], "valid");
            assert!(cases[0]["review"] == serde_json::from_slice::<Value>(&bytes).unwrap());
            assert!(
                cases[1..]
                    .iter()
                    .all(|case| case["status"] != 0 || case["review"] != cases[0]["review"])
            );
        }
    }
}
