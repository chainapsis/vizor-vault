use std::{fs, path::Path};

use seal_core::{
    AccountContext,
    multiple_recipient::{MultipleRecipientPolicy, validate_multiple_recipient_signing_request},
};
use seal_protocol::{Message, UrReassembler};
use seal_test_host::{
    finalization::verify_and_finalize,
    native_vault_multiple_recipient_fixture::{
        verify_captured_response, verify_dynamic_captured_response,
        write_public_native_vault_fixture,
    },
};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::BranchId;

#[test]
fn public_native_vault_fixture_matches_account_and_finalizes_its_original_pczt() {
    let temporary = tempfile::tempdir().unwrap();
    let destination = temporary.path().join("fixture");
    write_public_native_vault_fixture(&destination).unwrap();

    let checked = "../seal-mobile/test-fixtures/multiple-recipient-native-vault";
    // The upstream builder randomizes padded authorization material, so each
    // generated request has fresh bytes. Public account ownership and the
    // derived human review remain stable across runs.
    for name in ["account-export.cbor", "review.json"] {
        assert_eq!(
            fs::read(destination.join(name)).unwrap(),
            fs::read(format!("{checked}/{name}")).unwrap(),
            "existing mobile fixture drifted: {name}",
        );
    }
    let Message::AccountExport(account) =
        Message::decode(&fs::read(destination.join("account-export.cbor")).unwrap()).unwrap()
    else {
        panic!("account export")
    };
    let Message::SigningRequest(request) =
        Message::decode(&fs::read(destination.join("request.cbor")).unwrap()).unwrap()
    else {
        panic!("signing request")
    };
    let Message::SigningResponse(response) =
        Message::decode(&fs::read(destination.join("response.cbor")).unwrap()).unwrap()
    else {
        panic!("signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )
    .unwrap();
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded_testnet(),
        &request,
        &context,
    )
    .unwrap();
    let finalized = verify_and_finalize(
        &fs::read(destination.join("proven.pczt")).unwrap(),
        &request,
        *validated.review_hash(),
        &response,
    )
    .unwrap();
    let stored_transaction = Transaction::read(
        &fs::read(destination.join("final.tx")).unwrap()[..],
        BranchId::Nu6_3,
    )
    .unwrap();
    assert_eq!(finalized.txid, *stored_transaction.txid().as_ref());
    assert_eq!(finalized.txid, *validated.effect_hash());
    let proof_batch = destination.join("proof-pczt-batch.bin");
    let proof = fs::read(destination.join("proven.pczt")).unwrap();
    let mut batch = b"VLB1".to_vec();
    batch.extend_from_slice(&1u32.to_le_bytes());
    batch.extend_from_slice(&(proof.len() as u32).to_le_bytes());
    batch.extend_from_slice(&proof);
    fs::write(&proof_batch, batch).unwrap();
    let receipt = verify_dynamic_captured_response(
        &destination.join("account-export.cbor"),
        &destination.join("request-frames.json"),
        &proof_batch,
        &destination.join("response.cbor"),
    )
    .unwrap();
    assert_eq!(receipt["profile"], "multiple_recipient_v1");
    assert_eq!(receipt["recipientCount"], 4);
    assert_eq!(receipt["nativeTxid"], hex::encode(finalized.txid));
    assert_eq!(
        receipt["txid"],
        hex::encode(finalized.txid.iter().rev().copied().collect::<Vec<_>>())
    );

    let tampered = destination.join("tampered-response.cbor");
    let mut bytes = fs::read(destination.join("response.cbor")).unwrap();
    *bytes.last_mut().unwrap() ^= 1;
    fs::write(&tampered, bytes).unwrap();
    assert!(
        verify_dynamic_captured_response(
            &destination.join("account-export.cbor"),
            &destination.join("request-frames.json"),
            &proof_batch,
            &tampered,
        )
        .is_err()
    );

    let frames: serde_json::Value =
        serde_json::from_slice(&fs::read(destination.join("request-frames.json")).unwrap())
            .unwrap();
    let mut receiver = UrReassembler::new();
    let mut decoded = None;
    for frame in frames["frames"].as_array().unwrap() {
        if let seal_protocol::ReceiveStatus::Complete(message) = receiver
            .receive(frame.as_str().unwrap(), std::time::Duration::ZERO)
            .unwrap()
        {
            decoded = Some(message);
        }
    }
    assert_eq!(
        decoded.unwrap().encode().unwrap(),
        Message::SigningRequest(request).encode().unwrap()
    );
}

#[test]
fn captured_response_verifiers_reject_files_over_the_mobile_display_bound() {
    let fixture = Path::new("../seal-mobile/test-fixtures/multiple-recipient-native-vault");
    let temporary = tempfile::tempdir().unwrap();
    let response = temporary.path().join("oversized-response.cbor");
    fs::write(&response, vec![0; 1_537]).unwrap();

    let error = verify_captured_response(fixture, &response).unwrap_err();
    assert_eq!(error.to_string(), "response exceeds mobile display bound");

    let proof = fs::read(fixture.join("proven.pczt")).unwrap();
    let mut proof_batch = b"VLB1".to_vec();
    proof_batch.extend_from_slice(&1u32.to_le_bytes());
    proof_batch.extend_from_slice(&(proof.len() as u32).to_le_bytes());
    proof_batch.extend_from_slice(&proof);
    let proof_batch_path = temporary.path().join("proof-pczt-batch.bin");
    fs::write(&proof_batch_path, proof_batch).unwrap();

    let error = verify_dynamic_captured_response(
        &fixture.join("account-export.cbor"),
        &fixture.join("request-frames.json"),
        &proof_batch_path,
        &response,
    )
    .unwrap_err();
    assert_eq!(error.to_string(), "response exceeds mobile display bound");
}
