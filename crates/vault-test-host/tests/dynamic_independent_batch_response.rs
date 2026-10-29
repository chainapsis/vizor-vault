use std::{
    fs,
    path::{Path, PathBuf},
};

use pczt::{
    Pczt,
    roles::signer::{Signer, SpendAuthSignature},
};
use vault_protocol::{IndependentBatchResponse, Message, PoolId, SigningResponse};
use vault_test_host::{
    dynamic_independent_batch_response::verify_dynamic_captured_independent_batch_response,
    fixture::prove_pczt,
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
fn dynamic_independent_batch_verifier_binds_runtime_checkpoints_and_raw_originals() {
    let temporary = tempfile::tempdir().unwrap();
    let fixture = temporary.path().join("fixture");
    write_public_native_vault_batch_fixture(&fixture).unwrap();
    let request_path = write_runtime_request_envelope(&fixture);
    let Message::IndependentBatchResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::BatchResponse.as_str(),
        &fs::read(fixture.join("response.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("independent batch response")
    };
    let originals = (0..3)
        .map(|index| fs::read(fixture.join(format!("item-{index}-base.pczt"))).unwrap())
        .collect::<Vec<_>>();
    let signatures = originals
        .iter()
        .zip(&response.items)
        .map(|(original, item)| apply_response_to_pczt(original, &item.response))
        .collect::<Vec<_>>();
    let proofs = signatures
        .iter()
        .map(|signature| prove_pczt(signature).unwrap())
        .collect::<Vec<_>>();
    let original_batch = write_batch(&fixture, "original-batch.bin", &originals);
    let proof_batch = write_batch(&fixture, "proof-batch.bin", &proofs);
    let signature_batch = write_batch(&fixture, "signature-batch.bin", &signatures);

    let receipt = verify_dynamic_captured_independent_batch_response(
        &fixture.join("account-export.cbor"),
        &request_path,
        &original_batch,
        &proof_batch,
        &signature_batch,
        &fixture.join("response.cbor"),
    )
    .unwrap();
    assert_eq!(receipt["profile"], "independent_transaction_batch_v1");
    assert_eq!(receipt["itemCount"], 3);
    assert_eq!(receipt["items"].as_array().unwrap().len(), 3);
    assert!(receipt["items"].as_array().unwrap().iter().all(|item| {
        item["signatureCount"].as_u64().unwrap() > 0
            && item["originalBoundToRequest"] == true
            && item["immutableRequestBound"] == true
            && item["signedCheckpointBound"] == true
            && item["provenCheckpointBound"] == true
    }));

    let mut swapped_originals = originals.clone();
    swapped_originals.swap(0, 1);
    let swapped_original_batch = write_batch(&fixture, "swapped-originals.bin", &swapped_originals);
    assert_rejected(
        &fixture,
        &request_path,
        &swapped_original_batch,
        &proof_batch,
        &signature_batch,
        &fixture.join("response.cbor"),
    );

    let mut swapped_proofs = proofs.clone();
    swapped_proofs.swap(1, 2);
    let swapped_proof_batch = write_batch(&fixture, "swapped-proofs.bin", &swapped_proofs);
    assert_rejected(
        &fixture,
        &request_path,
        &original_batch,
        &swapped_proof_batch,
        &signature_batch,
        &fixture.join("response.cbor"),
    );

    let mut missing_signature = signatures.clone();
    missing_signature[1] = originals[1].clone();
    let missing_signature_batch =
        write_batch(&fixture, "missing-signature.bin", &missing_signature);
    assert_rejected(
        &fixture,
        &request_path,
        &original_batch,
        &proof_batch,
        &missing_signature_batch,
        &fixture.join("response.cbor"),
    );

    let mut tampered = response.clone();
    tampered.items[2].response.signatures[0].signature[63] ^= 1;
    let tampered_response = write_typed_response(&fixture, "tampered-response.cbor", tampered);
    assert_rejected(
        &fixture,
        &request_path,
        &original_batch,
        &proof_batch,
        &signature_batch,
        &tampered_response,
    );

    for mutation in [
        UntrustedSignatureArray::Missing,
        UntrustedSignatureArray::Duplicate,
    ] {
        let response_path = write_untrusted_signature_array_response(
            &fixture,
            mutation.filename(),
            &response,
            mutation,
        );
        assert_rejected(
            &fixture,
            &request_path,
            &original_batch,
            &proof_batch,
            &signature_batch,
            &response_path,
        );
    }

    let partial_signature_batch =
        write_batch(&fixture, "partial-signature-batch.bin", &signatures[..2]);
    assert_rejected(
        &fixture,
        &request_path,
        &original_batch,
        &proof_batch,
        &partial_signature_batch,
        &fixture.join("response.cbor"),
    );
}

fn write_runtime_request_envelope(fixture: &Path) -> PathBuf {
    let raw_frames: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture.join("request-frames.json")).unwrap()).unwrap();
    let path = fixture.join("dynamic-request.json");
    fs::write(
        &path,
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
    path
}

fn apply_response_to_pczt(pczt: &[u8], response: &SigningResponse) -> Vec<u8> {
    let mut signer = Signer::new(Pczt::parse(pczt).unwrap()).unwrap();
    for signature in &response.signatures {
        let pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            PoolId::Transparent | PoolId::Sapling => panic!("unsupported fixture pool"),
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                pool,
                signature.action_index as usize,
                signature.signature,
            ))
            .unwrap();
    }
    signer.finish().serialize().unwrap()
}

fn write_batch(fixture: &Path, name: &str, pczts: &[Vec<u8>]) -> PathBuf {
    let path = fixture.join(name);
    fs::write(&path, encode_batch(pczts)).unwrap();
    path
}

fn write_typed_response(fixture: &Path, name: &str, response: IndependentBatchResponse) -> PathBuf {
    let path = fixture.join(name);
    fs::write(
        &path,
        Message::IndependentBatchResponse(response)
            .encode()
            .unwrap(),
    )
    .unwrap();
    path
}

#[derive(Clone, Copy)]
enum UntrustedSignatureArray {
    Missing,
    Duplicate,
}

impl UntrustedSignatureArray {
    fn filename(self) -> &'static str {
        match self {
            Self::Missing => "missing-response-signature.cbor",
            Self::Duplicate => "duplicate-response-signature.cbor",
        }
    }
}

fn write_untrusted_signature_array_response(
    fixture: &Path,
    name: &str,
    response: &IndependentBatchResponse,
    mutation: UntrustedSignatureArray,
) -> PathBuf {
    let signature = &response.items[0].response.signatures[0];
    assert_eq!(response.items[0].response.signatures.len(), 1);
    assert!((signature.pool as u8) < 24);
    assert!(signature.action_index < 24);
    let mut signature_item = vec![
        0x83,
        signature.pool as u8,
        signature.action_index as u8,
        0x58,
        0x40,
    ];
    signature_item.extend_from_slice(&signature.signature);
    let valid = Message::IndependentBatchResponse(response.clone())
        .encode()
        .unwrap();
    let matches = valid
        .windows(signature_item.len())
        .enumerate()
        .filter(|(_, candidate)| *candidate == signature_item)
        .map(|(index, _)| index)
        .collect::<Vec<_>>();
    assert_eq!(matches.len(), 1, "typed signature item must be unique");
    let item_start = matches[0];
    let array_index = item_start.checked_sub(1).unwrap();
    assert_eq!(valid[array_index], 0x81, "fixture signature array shape");
    let mut untrusted = valid;
    match mutation {
        UntrustedSignatureArray::Missing => {
            untrusted[array_index] = 0x80;
            untrusted.drain(item_start..item_start + signature_item.len());
        }
        UntrustedSignatureArray::Duplicate => {
            untrusted[array_index] = 0x82;
            untrusted.splice(
                item_start + signature_item.len()..item_start + signature_item.len(),
                signature_item,
            );
        }
    }
    assert!(
        untrusted.len() <= 1_536,
        "untrusted response exceeds display cap"
    );
    let path = fixture.join(name);
    fs::write(&path, untrusted).unwrap();
    path
}

fn assert_rejected(
    fixture: &Path,
    request: &Path,
    original_batch: &Path,
    proof_batch: &Path,
    signature_batch: &Path,
    response: &Path,
) {
    assert!(
        verify_dynamic_captured_independent_batch_response(
            &fixture.join("account-export.cbor"),
            request,
            original_batch,
            proof_batch,
            signature_batch,
            response,
        )
        .is_err()
    );
}
