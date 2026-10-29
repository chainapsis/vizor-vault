use std::{fs, path::Path, time::Duration};

use vault_protocol::{Message, ReceiveStatus, UrReassembler};
use vault_test_host::{
    independent_batch_fixture::verify_and_finalize_independent_batch,
    native_vault_independent_batch_fixture::{
        verify_captured_response, write_public_native_vault_batch_fixture,
    },
};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::BranchId;

#[test]
fn public_native_vault_batch_finalizes_every_original_pczt_as_one_complete_set() {
    let temporary = tempfile::tempdir().unwrap();
    let destination = temporary.path().join("fixture");
    write_public_native_vault_batch_fixture(&destination).unwrap();

    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(destination.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("account export")
    };
    let Message::IndependentBatchRequest(request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::BatchRequest.as_str(),
        &fs::read(destination.join("request.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("independent batch request")
    };
    let Message::IndependentBatchResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::BatchResponse.as_str(),
        &fs::read(destination.join("response.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("independent batch response")
    };
    assert_eq!(request.items.len(), 3);
    assert_eq!(response.items.len(), request.items.len());
    assert!(
        Message::IndependentBatchResponse(response.clone())
            .encode()
            .unwrap()
            .len()
            <= 1_536
    );

    let originals = (0..request.items.len())
        .map(|index| fs::read(destination.join(format!("item-{index}-proven.pczt"))).unwrap())
        .collect::<Vec<_>>();
    let original_refs = originals.iter().map(Vec::as_slice).collect::<Vec<_>>();
    let finalized = verify_and_finalize_independent_batch(
        &original_refs,
        &request,
        &response,
        &account.canonical_ufvk,
    )
    .unwrap();
    for (index, transaction) in finalized.iter().enumerate() {
        let stored = Transaction::read(
            &fs::read(destination.join(format!("item-{index}-final.tx"))).unwrap()[..],
            BranchId::Nu6_3,
        )
        .unwrap();
        assert_eq!(transaction.txid, *stored.txid().as_ref());
        assert_eq!(transaction.txid, transaction.effect_hash);
    }

    let frames: serde_json::Value =
        serde_json::from_slice(&fs::read(destination.join("request-frames.json")).unwrap())
            .unwrap();
    let mut receiver = UrReassembler::new_for(vault_protocol::UrMessageType::BatchRequest);
    let mut decoded = None;
    for frame in frames["frames"].as_array().unwrap() {
        if let ReceiveStatus::Complete(message) = receiver
            .receive(frame.as_str().unwrap(), Duration::ZERO)
            .unwrap()
        {
            decoded = Some(message);
        }
    }
    assert_eq!(
        decoded.unwrap().encode().unwrap(),
        Message::IndependentBatchRequest(request).encode().unwrap()
    );

    verify_captured_response(&destination, &destination.join("response.cbor")).unwrap();
    let mut incomplete = response;
    incomplete.items.pop();
    let incomplete_path = temporary.path().join("incomplete-response.cbor");
    fs::write(
        &incomplete_path,
        Message::IndependentBatchResponse(incomplete)
            .encode()
            .unwrap(),
    )
    .unwrap();
    assert!(verify_captured_response(&destination, &incomplete_path).is_err());
}

#[test]
fn captured_batch_verifier_rejects_files_over_the_mobile_display_bound() {
    let fixture = Path::new("../vault-mobile/test-fixtures/independent-batch-native-vault");
    let temporary = tempfile::tempdir().unwrap();
    let response = temporary.path().join("oversized-response.cbor");
    fs::write(&response, vec![0; 1_537]).unwrap();

    let error = verify_captured_response(fixture, &response).unwrap_err();
    assert_eq!(error.to_string(), "response exceeds mobile display bound");
}
