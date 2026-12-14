use super::*;
use crate::test_governance::{fixtures, recoverable};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

thread_local! {
    static REVIEW_BUFFER_COUNTS: std::cell::Cell<(usize, usize)> = const {
        std::cell::Cell::new((0, 0))
    };
}

fn observed_custody_review(token: VaultNativeToken) -> crate::VaultRoundReviewResult {
    let result = crate::vault_custody_round_review(token);
    // Count returned allocations independently of guard adoption, with no assertion here.
    if !result.review_json.data.is_null() && result.review_json.len > 0 {
        REVIEW_BUFFER_COUNTS.with(|counts| {
            let (allocations, frees) = counts.get();
            counts.set((allocations + 1, frees));
        });
    }
    result
}

struct PublicReviewBuffer(crate::VaultMobileBuffer);
impl Drop for PublicReviewBuffer {
    fn drop(&mut self) {
        let allocated = !self.0.data.is_null() && self.0.len > 0;
        // SAFETY: This guard owns the unmodified allocation returned by the ABI.
        unsafe {
            crate::vault_mobile_free(std::mem::replace(
                &mut self.0,
                crate::VaultMobileBuffer {
                    data: std::ptr::null_mut(),
                    len: 0,
                },
            ));
        }
        if allocated {
            REVIEW_BUFFER_COUNTS.with(|counts| {
                let (allocations, frees) = counts.get();
                counts.set((allocations, frees + 1));
            });
        }
    }
}

#[derive(Clone, Copy, Debug)]
enum ReviewMismatch {
    Handle,
    Binding,
}

fn capture_voting(index: usize) -> Value {
    capture_voting_with_mismatch(index, None)
}

fn capture_voting_with_mismatch(index: usize, mismatch: Option<ReviewMismatch>) -> Value {
    capture_voting_with_authority_faults(index, mismatch, false)
}

fn capture_voting_with_authority_faults(
    index: usize,
    mismatch: Option<ReviewMismatch>,
    authority_faults: bool,
) -> Value {
    let foreign_review = authority_faults.then(fixture_tests::retired_review_capability);
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let source = &recoverable::FIXTURES[index];
    let manifest: Value = serde_json::from_str(source.manifest).unwrap();
    assert_eq!(manifest["synthetic_only"], true);
    assert_eq!(
        manifest["public_fixture_identity"]["entropy_hex"],
        "00".repeat(32)
    );
    assert_eq!(
        manifest["public_fixture_identity"]["raw_seed42_fixture"],
        false
    );
    assert_ne!(source.pairing, fixtures::FIXTURES[index].pairing);
    assert_eq!(source.signatures.len(), source.pczts.len());
    assert_eq!(
        fixtures::FIXTURES[index].signatures.len(),
        fixtures::FIXTURES[index].pczts.len()
    );
    let request = recoverable::request(source);
    assert_eq!(request.network(), crate::selected_network());
    assert_eq!(request.account_commitment(), selection.account_commitment);
    let identity = RoundRequestIdentity::from_request(&request).unwrap();
    let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, 200).unwrap();
    let fragments: Vec<_> = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect();
    assert!(fragments.len() > 1);
    // The app's neutral-camera adoption path, then camera-stop and hidden ACK.
    let neutral = crate::vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    // SAFETY: This public fixture fragment remains readable and immutable for the call.
    let adopted = unsafe {
        crate::vault_unified_scan_adopt_round(
            neutral.lease,
            fragments[0].as_ptr(),
            fragments[0].len(),
        )
    };
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    for (offset, fragment) in fragments[1..].iter().enumerate() {
        // SAFETY: Each public fragment remains readable and immutable for the call.
        let result = unsafe {
            crate::vault_round_scan_frame(adopted.scan.clone(), fragment.as_ptr(), fragment.len())
        };
        if offset + 2 == fragments.len() {
            assert_eq!(result.status, VaultNativeStatus::Ok);
            assert_eq!(result.frame_state, 3);
        } else {
            assert_eq!(result.status, VaultNativeStatus::Pending);
        }
    }
    let hidden = crate::vault_round_camera_stopped(adopted.scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let outcome = crate::vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(outcome.status, VaultNativeStatus::Ok);
    assert_eq!(outcome.outcome, 1);
    let snapshot = review(&RoundReviewHandle::from_token(outcome.review.clone())).unwrap();
    let mut native = observed_custody_review(outcome.review.clone());
    let buffer = PublicReviewBuffer(native.review_json);
    match mismatch {
        Some(ReviewMismatch::Handle) => native.review.bytes[0] ^= 1,
        Some(ReviewMismatch::Binding) => native.review_binding[0] ^= 1,
        None => {}
    }
    assert_eq!(native.status, VaultNativeStatus::Ok);
    assert_eq!(native.review.bytes, outcome.review.bytes);
    assert_eq!(
        native.review_binding.as_slice(),
        snapshot.review_binding().as_bytes()
    );
    assert!(!buffer.0.data.is_null());
    assert!(buffer.0.len > 0);
    // SAFETY: A successful Rust ABI result owns this allocation; buffer frees it after parsing.
    let bytes = unsafe { std::slice::from_raw_parts(buffer.0.data, buffer.0.len) };
    assert_eq!(bytes, snapshot.review_json());
    let projected: Value = serde_json::from_slice(bytes).unwrap();
    assert_eq!(projected["purpose"], "voting_delegation");
    assert_eq!(projected["schema_version"], 2);
    assert_eq!(projected["round_index"], 0);
    assert_eq!(projected["roundCount"], 1);
    assert_eq!(projected["final_round"], true);
    let proof = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round")
        };
        let RoundSession::Active(active) = round.as_ref() else {
            panic!("active")
        };
        let ActiveRoundPhase::Reviewing(reviewing) = &active.phase else {
            panic!("reviewing")
        };
        let RoundPrepared::Round(prepared) = &reviewing.prepared else {
            panic!("ordinary carrier")
        };
        assert_eq!(reviewing.binding.request, identity);
        assert_eq!(
            snapshot.review_binding().as_bytes(),
            reviewing.binding.review.as_bytes()
        );
        assert_eq!(
            projected["review_binding"],
            hex::encode(reviewing.binding.review.as_bytes())
        );
        assert_eq!(
            projected["operation_id"],
            hex::encode(identity.operation_id.as_bytes())
        );
        assert_eq!(
            projected["manifest_digest"],
            hex::encode(identity.manifest_digest.as_bytes())
        );
        assert_eq!(
            projected["projected_prefix_digest"],
            hex::encode(reviewing.binding.prefix.as_bytes())
        );
        assert_eq!(projected["first_ordinal"], 0);
        assert_eq!(projected["end_ordinal"], request.children().len());
        assert!(projected["expected_prefix_digest"].is_null());
        let content = &projected["content"];
        let voting = prepared.review().voting_delegation().unwrap();
        assert_eq!(content["round_id"], hex::encode(voting.round_id));
        assert_eq!(content["round_name"], voting.round_name);
        assert_eq!(content["snapshot_height"], voting.snapshot_height);
        assert_eq!(
            content["hotkey_receiver"],
            hex::encode(voting.hotkey_receiver)
        );
        assert_eq!(content["hotkey_address"], voting.hotkey_address);
        assert_eq!(content["raw_amount_zat"], voting.raw_amount_zat);
        assert_eq!(content["delegated_amount_zat"], voting.delegated_amount_zat);
        assert_eq!(content["ballot_count"], voting.ballot_count);
        let members = content["members"].as_array().unwrap();
        assert_eq!(members.len(), request.children().len());
        let commitments: Vec<_> = prepared.member_reviews_with_hashes().zip(request.children()).zip(members)
            .map(|(((ordinal, facts, hash), child), member)| {
                let facts = facts.voting_delegation().unwrap();
                assert_eq!(ordinal, child.global_ordinal());
                assert_eq!(facts.request_id, *child.request().request_id.as_bytes());
                assert_eq!(facts.request_digest, *child.request().request_digest.as_bytes());
                assert_eq!(member["global_ordinal"], ordinal);
                assert_eq!(member["review"]["request_id"], hex::encode(facts.request_id));
                assert_eq!(member["review"]["request_digest"], hex::encode(facts.request_digest));
                assert_eq!(member["review"]["review_hash"], hex::encode(hash.as_bytes()));
                assert_eq!(member["review"]["account_commitment"], hex::encode(identity.account_commitment.as_bytes()));
                json!({"global_ordinal": ordinal, "request_id": hex::encode(facts.request_id),
                    "request_digest": hex::encode(facts.request_digest), "review_hash": hex::encode(hash.as_bytes())})
            }).collect();
        json!({"review_binding": hex::encode(reviewing.binding.review.as_bytes()),
            "operation_id": hex::encode(identity.operation_id.as_bytes()),
            "manifest_digest": hex::encode(identity.manifest_digest.as_bytes()),
            "projected_prefix_digest": hex::encode(reviewing.binding.prefix.as_bytes()),
            "round_index": 0, "members": commitments})
    };
    let binding = *snapshot.review_binding().as_bytes();
    drop(snapshot);
    if let Some(foreign_review) = foreign_review {
        fixture_tests::assert_review_authority_faults(
            outcome.review.clone(),
            foreign_review,
            &binding,
        );
    }
    assert_eq!(
        crate::vault_round_terminal_cancel(outcome.terminal_cancel),
        VaultNativeStatus::Ok
    );
    json!({"family": if index == 0 { "single" } else { "multi" },
        "binding_proof": proof, "review": projected, "request_cbor_sha256": hex::encode(Sha256::digest(request.encode().unwrap())),
        "source_manifest_sha256": hex::encode(Sha256::digest(source.manifest.as_bytes())),
        "source_pczt_sha256": source.pczts.iter().map(|bytes| hex::encode(Sha256::digest(bytes))).collect::<Vec<_>>()})
}

#[test]
fn actual_app_voting_intake_captures_single_and_multi() {
    let single = capture_voting(0);
    let multi = capture_voting(2);
    assert_eq!(
        single["review"]["content"]["members"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    let members = multi["review"]["content"]["members"].as_array().unwrap();
    assert_eq!(members.len(), 2);
    assert_ne!(
        members[0]["review"]["request_digest"],
        members[1]["review"]["request_digest"]
    );
}

#[test]
fn voting_reviews_reject_foreign_owner_context_and_binding_without_consumption() {
    for index in [0, 2] {
        capture_voting_with_authority_faults(index, None, true);
    }
}

#[test]
fn review_buffer_is_freed_when_identity_assertions_panic() {
    REVIEW_BUFFER_COUNTS.with(|counts| counts.set((0, 0)));
    capture_voting(0);
    capture_voting(2);
    let normal = REVIEW_BUFFER_COUNTS.with(std::cell::Cell::get);
    eprintln!("normal capture allocations/frees: {normal:?}");
    assert_eq!(normal, (2, 2));
    for mismatch in [ReviewMismatch::Handle, ReviewMismatch::Binding] {
        REVIEW_BUFFER_COUNTS.with(|counts| counts.set((0, 0)));
        let result = std::panic::catch_unwind(|| capture_voting_with_mismatch(0, Some(mismatch)));
        assert!(
            result.is_err(),
            "the forced mismatch must reach its assertion"
        );
        let counts = REVIEW_BUFFER_COUNTS.with(std::cell::Cell::get);
        eprintln!("forced {mismatch:?} mismatch allocations/frees: {counts:?}");
        assert_eq!(
            counts,
            (1, 1),
            "the returned allocation must be freed on unwind"
        );
    }
}

fn different_hex(value: &Value) -> Value {
    let original = value.as_str().unwrap();
    json!(format!(
        "{}{}",
        if original.starts_with('0') { "1" } else { "0" },
        &original[1..]
    ))
}

fn voting_family_contract(index: usize) -> Value {
    let mut capture = capture_voting(index);
    let original = capture.as_object_mut().unwrap().remove("review").unwrap();
    let mut cases = vec![json!({"id": "valid", "status": 0, "review": original})];
    let mut add =
        |id: &str, review: Value| cases.push(json!({"id": id, "status": 0, "review": review}));
    let mut schema = original.clone();
    schema["content"]["members"][0]["review"]["schema_version"] = json!(99);
    add("wrong_member_schema", schema);
    let mut binding = original.clone();
    binding["review_binding"] = different_hex(&original["review_binding"]);
    add("wrong_binding", binding);
    let mut count = original.clone();
    count["content"]["members"].as_array_mut().unwrap().pop();
    add("member_count", count);
    if index == 2 {
        let mut order = original.clone();
        order["content"]["members"]
            .as_array_mut()
            .unwrap()
            .swap(0, 1);
        add("member_order", order);
    }
    for field in ["round_id", "hotkey_receiver"] {
        let mut changed = original.clone();
        changed["content"][field] = different_hex(&original["content"][field]);
        add(
            if field == "round_id" {
                "round_context_conflict"
            } else {
                "hotkey_conflict"
            },
            changed,
        );
    }
    for (field, id) in [
        ("snapshot_height", "snapshot_conflict"),
        ("raw_amount_zat", "raw_total_conflict"),
        ("delegated_amount_zat", "delegated_total_conflict"),
    ] {
        let mut changed = original.clone();
        changed["content"][field] = json!(original["content"][field].as_u64().unwrap() + 1);
        add(id, changed);
    }
    let limits: Value = serde_json::from_slice(include_bytes!(
        "../../../../../fixtures/mobile/response-limits.json"
    ))
    .unwrap();
    let mut geometry = original.clone();
    geometry["projected_response_geometry"]["fragment_count"] =
        json!(limits["platform"]["maximumFrames"].as_u64().unwrap() + 1);
    add("oversized_geometry", geometry);
    // Transport characterization only: the valid review did not produce MixedPurpose.
    cases.push(json!({"id": "status_30", "status": VaultNativeStatus::MixedPurpose as u32, "review": original}));
    capture["cases"] = json!(cases);
    capture
}

fn voting_adapter_contract() -> Value {
    json!({"schema": "vault.voting-review-adapter-contract.v1", "public_fixture": true,
        "normalized_fields": [], "families": [voting_family_contract(0), voting_family_contract(2)]})
}

#[test]
#[ignore = "exports the public voting adapter contract corpus"]
fn export_voting_adapter_contract() {
    let output =
        std::path::PathBuf::from(std::env::var_os("VAULT_VOTING_CONTRACT_EXPORT_PATH").unwrap());
    assert!(output.is_absolute());
    std::fs::write(
        output,
        serde_json::to_vec_pretty(&voting_adapter_contract()).unwrap(),
    )
    .unwrap();
}

#[test]
fn voting_adapter_contract_matches_live_owner() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/adapter-contracts/voting-review.json");
    let expected: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(voting_adapter_contract(), expected);
}
