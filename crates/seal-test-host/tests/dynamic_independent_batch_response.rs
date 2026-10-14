use std::fs;

use seal_test_host::{
    dynamic_independent_batch_response::verify_dynamic_captured_independent_batch_response,
    native_vault_independent_batch_fixture::write_public_native_vault_batch_fixture,
};

fn encode_batch(items: &[Vec<u8>]) -> Vec<u8> {
    let mut bytes = b"VLB1".to_vec();
    bytes.extend_from_slice(&(items.len() as u32).to_le_bytes());
    for item in items {
        bytes.extend_from_slice(&(item.len() as u32).to_le_bytes());
        bytes.extend_from_slice(item);
    }
    bytes
}

#[test]
fn dynamic_independent_batch_verifier_binds_and_finalizes_all_original_pczts() {
    let temporary = tempfile::tempdir().unwrap();
    let fixture = temporary.path().join("fixture");
    write_public_native_vault_batch_fixture(&fixture).unwrap();
    let raw_frames: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture.join("request-frames.json")).unwrap()).unwrap();
    fs::write(
        fixture.join("dynamic-request.json"),
        serde_json::to_vec(&serde_json::json!({
            "schema": "vizor.offline-independent-batch-request.v1",
            "syntheticOnly": true,
            "namespace": "0123456789abcdef",
            "profile": "independent_transaction_batch_v1",
            "frames": raw_frames["frames"],
        }))
        .unwrap(),
    )
    .unwrap();
    let originals = (0..3)
        .map(|index| fs::read(fixture.join(format!("item-{index}-base.pczt"))).unwrap())
        .collect::<Vec<_>>();
    let proofs = (0..3)
        .map(|index| fs::read(fixture.join(format!("item-{index}-proven.pczt"))).unwrap())
        .collect::<Vec<_>>();
    fs::write(fixture.join("original-batch.bin"), encode_batch(&originals)).unwrap();
    fs::write(fixture.join("proof-batch.bin"), encode_batch(&proofs)).unwrap();

    let receipt = verify_dynamic_captured_independent_batch_response(
        &fixture.join("account-export.cbor"),
        &fixture.join("dynamic-request.json"),
        &fixture.join("original-batch.bin"),
        &fixture.join("proof-batch.bin"),
        &fixture.join("response.cbor"),
    )
    .unwrap();
    assert_eq!(receipt["profile"], "independent_transaction_batch_v1");
    assert_eq!(receipt["itemCount"], 3);
    assert_eq!(receipt["items"].as_array().unwrap().len(), 3);
    assert!(
        receipt["items"]
            .as_array()
            .unwrap()
            .iter()
            .all(|item| item["signatureCount"].as_u64().unwrap() > 0
                && item["originalBoundToRequest"] == true)
    );

    let mut reordered = proofs.clone();
    reordered.swap(0, 1);
    fs::write(fixture.join("reordered.bin"), encode_batch(&reordered)).unwrap();
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            &fixture.join("dynamic-request.json"),
            &fixture.join("original-batch.bin"),
            &fixture.join("reordered.bin"),
            &fixture.join("response.cbor"),
        )
        .is_err()
    );

    fs::write(fixture.join("partial.bin"), encode_batch(&proofs[..2])).unwrap();
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            &fixture.join("dynamic-request.json"),
            &fixture.join("original-batch.bin"),
            &fixture.join("partial.bin"),
            &fixture.join("response.cbor"),
        )
        .is_err()
    );

    let mut tampered = proofs.clone();
    *tampered[2].last_mut().unwrap() ^= 1;
    fs::write(fixture.join("tampered.bin"), encode_batch(&tampered)).unwrap();
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            &fixture.join("dynamic-request.json"),
            &fixture.join("original-batch.bin"),
            &fixture.join("tampered.bin"),
            &fixture.join("response.cbor"),
        )
        .is_err()
    );

    let mut truncated = encode_batch(&proofs);
    truncated.pop();
    fs::write(fixture.join("truncated.bin"), truncated).unwrap();
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            &fixture.join("dynamic-request.json"),
            &fixture.join("original-batch.bin"),
            &fixture.join("truncated.bin"),
            &fixture.join("response.cbor"),
        )
        .is_err()
    );

    let mut substituted_originals = originals.clone();
    substituted_originals.swap(0, 1);
    fs::write(
        fixture.join("substituted-originals.bin"),
        encode_batch(&substituted_originals),
    )
    .unwrap();
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            &fixture.join("dynamic-request.json"),
            &fixture.join("substituted-originals.bin"),
            &fixture.join("proof-batch.bin"),
            &fixture.join("response.cbor"),
        )
        .is_err()
    );

    let mut corrupted_originals = originals;
    // A byte value change in metadata may be deliberately removed by the
    // compact signer redaction. Truncation instead makes the durable PCZT
    // serialization itself malformed and must fail before request binding.
    corrupted_originals[1].pop().unwrap();
    fs::write(
        fixture.join("corrupted-originals.bin"),
        encode_batch(&corrupted_originals),
    )
    .unwrap();
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            &fixture.join("dynamic-request.json"),
            &fixture.join("corrupted-originals.bin"),
            &fixture.join("proof-batch.bin"),
            &fixture.join("response.cbor"),
        )
        .is_err()
    );
}
