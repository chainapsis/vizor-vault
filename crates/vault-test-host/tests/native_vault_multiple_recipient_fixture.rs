use std::{fs, path::Path};

use pczt::{
    Pczt,
    roles::{
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature},
    },
};
use vault_core::{
    AccountContext,
    multiple_recipient::{
        MultipleRecipientPolicy, sign_multiple_recipient_authorized,
        validate_multiple_recipient_signing_request,
    },
};
use vault_protocol::{
    Message, NetworkId, PoolId, RequestId, SigningRequest, SigningResponse, UrReassembler,
};
use vault_test_host::{
    finalization::verify_and_finalize,
    fixture::{SYNTHETIC_VAULT_SEED, build_multiple_recipient_vault_fixture_for_seed, prove_pczt},
    native_vault_multiple_recipient_fixture::{
        verify_captured_response, verify_dynamic_captured_response,
        write_public_native_vault_fixture,
    },
};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::{BranchId, Network, Parameters};

fn assert_historical_account_projects_from_current(
    historical: &vault_protocol::AccountExport,
    current: &vault_protocol::AccountExport,
) {
    assert_eq!(historical.network, current.network);
    assert_eq!(historical.account_index, current.account_index);
    assert_eq!(historical.seed_fingerprint, current.seed_fingerprint);
    let params = match historical.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let old = UnifiedFullViewingKey::decode(&params, &historical.canonical_ufvk)
        .expect("historical public UFVK");
    let new = UnifiedFullViewingKey::decode(&params, &current.canonical_ufvk)
        .expect("current public UFVK");
    assert!(old.sapling().is_none());
    assert!(new.sapling().is_some());
    assert_eq!(
        old.orchard().map(|key| key.to_bytes()),
        new.orchard().map(|key| key.to_bytes())
    );
    assert_eq!(
        old.transparent().map(|key| key.serialize()),
        new.transparent().map(|key| key.serialize())
    );
    let transparent: [u8; 65] = new
        .transparent()
        .expect("current transparent key")
        .serialize()
        .try_into()
        .expect("transparent key length");
    let projected = Ufvk::try_from_items(vec![
        Fvk::Orchard(new.orchard().expect("current Orchard key").to_bytes()),
        Fvk::P2pkh(transparent),
    ])
    .expect("historical Orchard and transparent profile")
    .encode(&params.network_type());
    assert_eq!(projected, historical.canonical_ufvk);
}

fn stable_review_intent(bytes: &[u8]) -> serde_json::Value {
    let mut review: serde_json::Value = serde_json::from_slice(bytes).unwrap();
    let object = review.as_object_mut().unwrap();
    object.remove("account_commitment");
    object.remove("expiry_height");

    for input in object["inputs"].as_array_mut().unwrap() {
        let input = input.as_object_mut().unwrap();
        input.remove("nullifier");
        input.remove("randomized_key");
    }

    for recipient in object["recipients"].as_array_mut().unwrap() {
        recipient.as_object_mut().unwrap().remove("action_index");
    }
    object["recipients"]
        .as_array_mut()
        .unwrap()
        .sort_by_key(serde_json::Value::to_string);

    object["change"]
        .as_object_mut()
        .unwrap()
        .remove("action_index");
    review
}

#[test]
fn public_native_vault_fixture_matches_account_and_finalizes_its_original_pczt() {
    let temporary = tempfile::tempdir().unwrap();
    let destination = temporary.path().join("fixture");
    write_public_native_vault_fixture(&destination).unwrap();

    let checked = "../vault-mobile/test-fixtures/multiple-recipient-native-vault";
    let Message::AccountExport(current_account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(destination.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("current account export")
    };
    let Message::AccountExport(historical_account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(format!("{checked}/account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("historical account export")
    };
    assert_historical_account_projects_from_current(&historical_account, &current_account);
    let current_review_bytes = fs::read(destination.join("review.json")).unwrap();
    let historical_review_bytes = fs::read(format!("{checked}/review.json")).unwrap();
    let current_review_json: serde_json::Value =
        serde_json::from_slice(&current_review_bytes).unwrap();
    let historical_review_json: serde_json::Value =
        serde_json::from_slice(&historical_review_bytes).unwrap();
    assert_eq!(
        current_review_json["account_commitment"],
        serde_json::json!(current_account.account_commitment.as_bytes())
    );
    assert_eq!(
        historical_review_json["account_commitment"],
        serde_json::json!(historical_account.account_commitment.as_bytes())
    );
    // The checked fixture preserves its original height and padded action
    // layout. Compare stable review intent while retaining exact network,
    // branch, pool, input index/value, recipient tuples, change, and totals.
    assert_eq!(
        stable_review_intent(&current_review_bytes),
        stable_review_intent(&historical_review_bytes),
        "existing mobile fixture stable review intent drifted",
    );
    verify_captured_response(&destination, &destination.join("response.cbor")).unwrap();
    let Message::SigningRequest(historical_request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(format!("{checked}/request.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("historical signing request")
    };
    let Message::SigningResponse(historical_response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        &fs::read(format!("{checked}/response.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("historical signing response")
    };
    assert_eq!(
        historical_request.account_commitment,
        historical_account.account_commitment
    );
    let current_historical_request = SigningRequest::new(
        historical_request.request_id,
        historical_request.network,
        current_account.account_commitment,
        historical_request.pczt().to_vec(),
    )
    .unwrap();
    let current_context = AccountContext::from_ufvk(
        current_account.network,
        &current_account.canonical_ufvk,
        current_account.account_commitment,
    )
    .unwrap();
    let current_historical_validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
        &current_historical_request,
        &current_context,
    )
    .unwrap();
    let mut projected_review = current_historical_validated.review().clone();
    projected_review.account_commitment = *historical_account.account_commitment.as_bytes();
    let checked_review: vault_core::multiple_recipient::MultipleRecipientReview =
        serde_json::from_slice(&historical_review_bytes).unwrap();
    assert_eq!(projected_review, checked_review);
    let historical_review_hash =
        vault_core::multiple_recipient::review_hash_for_account_projection_for_test(
            current_historical_validated.review(),
            historical_account.account_commitment,
        )
        .unwrap();
    assert_eq!(historical_response.review_hash, historical_review_hash);
    let historical_finalized = verify_and_finalize(
        &fs::read(format!("{checked}/proven.pczt")).unwrap(),
        &historical_request,
        historical_review_hash,
        &historical_response,
    )
    .unwrap();
    let historical_transaction = Transaction::read(
        &fs::read(format!("{checked}/final.tx")).unwrap()[..],
        BranchId::Nu6_3,
    )
    .unwrap();
    assert_eq!(
        historical_finalized.txid,
        *historical_transaction.txid().as_ref()
    );
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(destination.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("account export")
    };
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(destination.join("request.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("signing request")
    };
    let Message::SigningResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        &fs::read(destination.join("response.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )
    .unwrap();
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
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
    let frames: serde_json::Value =
        serde_json::from_slice(&fs::read(destination.join("request-frames.json")).unwrap())
            .unwrap();
    let mut receiver = UrReassembler::new_for(vault_protocol::UrMessageType::SignRequest);
    let mut decoded = None;
    for frame in frames["frames"].as_array().unwrap() {
        if let vault_protocol::ReceiveStatus::Complete(message) = receiver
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
fn dynamic_verifier_binds_runtime_shaped_signed_and_proven_checkpoints() {
    let temporary = tempfile::tempdir().unwrap();
    let destination = temporary.path().join("fixture");
    write_public_native_vault_fixture(&destination).unwrap();
    let request_path = write_runtime_request_envelope(&destination, &destination);
    let Message::SigningResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        &fs::read(destination.join("response.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("signing response")
    };
    let signature =
        apply_response_to_pczt(&fs::read(destination.join("base.pczt")).unwrap(), &response);
    let proof = prove_pczt(&signature).unwrap();
    let proof_batch = write_batch(&destination, "proof-pczt-batch.bin", &proof);
    let signature_batch = write_batch(&destination, "signature-pczt-batch.bin", &signature);

    let receipt = verify_dynamic_captured_response(
        &destination.join("account-export.cbor"),
        &request_path,
        &proof_batch,
        &signature_batch,
        &destination.join("response.cbor"),
    )
    .unwrap();
    assert_eq!(receipt["profile"], "multiple_recipient_v1");
    assert_eq!(receipt["recipientCount"], 4);
    assert_eq!(receipt["immutableRequestBound"], true);
    assert_eq!(receipt["signedCheckpointBound"], true);
    assert_eq!(receipt["provenCheckpointBound"], true);
    assert_eq!(receipt["rawOriginalPersisted"], false);

    let tampered_response = destination.join("tampered-response.cbor");
    let mut bytes = fs::read(destination.join("response.cbor")).unwrap();
    let signature_offset = signature_wire_offset(&bytes, &response.signatures[0].signature);
    bytes[signature_offset + 63] ^= 1;
    fs::write(&tampered_response, bytes).unwrap();
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &signature_batch,
        &tampered_response,
    );

    let missing_response = write_untrusted_signature_array_response(
        &destination,
        "missing-response.cbor",
        &response,
        UntrustedSignatureArray::Missing,
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &signature_batch,
        &missing_response,
    );

    let duplicate_response = write_untrusted_signature_array_response(
        &destination,
        "duplicate-response.cbor",
        &response,
        UntrustedSignatureArray::Duplicate,
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &signature_batch,
        &duplicate_response,
    );

    let parsed_request = Pczt::parse(&match Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(destination.join("request.cbor")).unwrap(),
    )
    .unwrap()
    {
        Message::SigningRequest(request) => request.pczt().to_vec(),
        _ => panic!("signing request"),
    })
    .unwrap();
    let real_index = response.signatures[0].action_index as usize;
    let dummy_index = parsed_request
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .find(|(index, action)| *index != real_index && action.spend().spend_auth_sig().is_some())
        .map(|(index, _)| index)
        .unwrap();
    let mut wrong_location = response.clone();
    wrong_location.signatures[0].action_index = dummy_index as u32;
    let wrong_location_response =
        write_response(&destination, "wrong-location-response.cbor", wrong_location);
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &signature_batch,
        &wrong_location_response,
    );

    let missing_signature = Redactor::new(Pczt::parse(&signature).unwrap())
        .redact_ironwood_with(|mut bundle| {
            bundle.redact_action(real_index, |mut action| action.clear_spend_auth_sig());
        })
        .finish()
        .serialize()
        .unwrap();
    let missing_signature_batch = write_batch(
        &destination,
        "missing-signature-pczt-batch.bin",
        &missing_signature,
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &missing_signature_batch,
        &destination.join("response.cbor"),
    );

    let tampered_signature =
        mutate_serialized_signature(&signature, &response.signatures[0].signature);
    let tampered_signature_batch = write_batch(
        &destination,
        "tampered-signature-pczt-batch.bin",
        &tampered_signature,
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &tampered_signature_batch,
        &destination.join("response.cbor"),
    );

    let dummy_signature = *parsed_request.ironwood().actions()[dummy_index]
        .spend()
        .spend_auth_sig()
        .as_ref()
        .unwrap();
    let tampered_dummy_proof = mutate_serialized_signature(&proof, &dummy_signature);
    let tampered_dummy_batch = write_batch(
        &destination,
        "tampered-dummy-proof-pczt-batch.bin",
        &tampered_dummy_proof,
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &tampered_dummy_batch,
        &signature_batch,
        &destination.join("response.cbor"),
    );

    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(destination.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("account export")
    };
    let alternate =
        build_multiple_recipient_vault_fixture_for_seed(&SYNTHETIC_VAULT_SEED, 3).unwrap();
    assert_ne!(
        receipt["effectHash"],
        hex::encode(alternate.effect_hash),
        "alternate fixture must commit different transaction effects"
    );
    let alternate_request = SigningRequest::new(
        RequestId::new([0x92; 32]),
        NetworkId::Testnet,
        account.account_commitment,
        alternate.signer_pczt,
    )
    .unwrap();
    let alternate_context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )
    .unwrap();
    let alternate_validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
        &alternate_request,
        &alternate_context,
    )
    .unwrap();
    let alternate_response = sign_multiple_recipient_authorized(
        alternate_validated.authorize_for_test(),
        &SYNTHETIC_VAULT_SEED,
    )
    .unwrap();
    let alternate_signature = apply_response_to_pczt(&alternate.base_pczt, &alternate_response);
    let alternate_proof = apply_response_to_pczt(&alternate.proven_pczt, &alternate_response);
    let effect_changed_proof_batch = write_batch(
        &destination,
        "effect-changed-proof-pczt-batch.bin",
        &alternate_proof,
    );
    let effect_changed_signature_batch = write_batch(
        &destination,
        "effect-changed-signature-pczt-batch.bin",
        &alternate_signature,
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &effect_changed_proof_batch,
        &effect_changed_signature_batch,
        &destination.join("response.cbor"),
    );

    let request_only_map_batch = write_batch(
        &destination,
        "request-only-signature-map-pczt-batch.bin",
        &fs::read(destination.join("base.pczt")).unwrap(),
    );
    assert_dynamic_rejected(
        &destination,
        &request_path,
        &proof_batch,
        &request_only_map_batch,
        &destination.join("response.cbor"),
    );
}

#[test]
fn captured_response_verifiers_reject_files_over_the_mobile_display_bound() {
    let fixture = Path::new("../vault-mobile/test-fixtures/multiple-recipient-native-vault");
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
    let request_path = write_runtime_request_envelope(fixture, temporary.path());

    let error = verify_dynamic_captured_response(
        &fixture.join("account-export.cbor"),
        &request_path,
        &proof_batch_path,
        &proof_batch_path,
        &response,
    )
    .unwrap_err();
    assert_eq!(error.to_string(), "response exceeds mobile display bound");
}

fn write_runtime_request_envelope(fixture: &Path, destination: &Path) -> std::path::PathBuf {
    let source: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture.join("request-frames.json")).unwrap()).unwrap();
    let path = destination.join("dynamic-request.json");
    fs::write(
        &path,
        serde_json::to_vec(&serde_json::json!({
            "schema": "vizor.offline-multiple-recipient-request.v1",
            "syntheticOnly": true,
            "namespace": "0123456789abcdef",
            "profile": "multiple_recipient_v1",
            "frames": source["frames"],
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

fn write_batch(fixture: &Path, name: &str, pczt: &[u8]) -> std::path::PathBuf {
    let mut batch = b"VLB1".to_vec();
    batch.extend_from_slice(&1u32.to_le_bytes());
    batch.extend_from_slice(&(pczt.len() as u32).to_le_bytes());
    batch.extend_from_slice(pczt);
    let path = fixture.join(name);
    fs::write(&path, batch).unwrap();
    path
}

fn write_response(fixture: &Path, name: &str, response: SigningResponse) -> std::path::PathBuf {
    let path = fixture.join(name);
    fs::write(&path, Message::SigningResponse(response).encode().unwrap()).unwrap();
    path
}

#[derive(Clone, Copy)]
enum UntrustedSignatureArray {
    Missing,
    Duplicate,
}

fn write_untrusted_signature_array_response(
    fixture: &Path,
    name: &str,
    response: &SigningResponse,
    mutation: UntrustedSignatureArray,
) -> std::path::PathBuf {
    assert_eq!(response.signatures.len(), 1);
    let valid = Message::SigningResponse(response.clone()).encode().unwrap();
    // The current map has four fixed digests at keys 2..5 and signatures at key 6.
    const SIGNATURE_ARRAY_OFFSET: usize = 1 + 4 * (1 + 2 + 32) + 1;
    assert_eq!(
        valid[0], 0xA5,
        "fixture response must use the current v1 map"
    );
    assert_eq!(valid[1], 2);
    assert_eq!(valid[SIGNATURE_ARRAY_OFFSET - 1], 6);
    assert_eq!(
        valid[SIGNATURE_ARRAY_OFFSET], 0x81,
        "fixture response must contain exactly one signature"
    );
    let signature_end = signature_wire_offset(&valid, &response.signatures[0].signature) + 64;
    let signature_item = &valid[SIGNATURE_ARRAY_OFFSET + 1..signature_end];
    assert!(
        !signature_item.is_empty() && signature_item.len() <= 128,
        "fixture signature item must remain bounded"
    );
    assert_eq!(
        signature_item[0], 0x83,
        "fixture signature must be a three-item array"
    );
    let mut untrusted = valid[..SIGNATURE_ARRAY_OFFSET].to_vec();
    match mutation {
        UntrustedSignatureArray::Missing => untrusted.push(0x80),
        UntrustedSignatureArray::Duplicate => {
            untrusted.push(0x82);
            untrusted.extend_from_slice(signature_item);
            untrusted.extend_from_slice(signature_item);
        }
    }
    untrusted.extend_from_slice(&valid[signature_end..]);
    assert!(
        untrusted.len() <= 1_536,
        "untrusted response exceeds display cap"
    );
    let path = fixture.join(name);
    fs::write(&path, untrusted).unwrap();
    path
}

fn signature_wire_offset(bytes: &[u8], signature: &[u8; 64]) -> usize {
    let matches = bytes
        .windows(signature.len())
        .enumerate()
        .filter(|(_, candidate)| *candidate == signature)
        .map(|(index, _)| index)
        .collect::<Vec<_>>();
    assert_eq!(
        matches.len(),
        1,
        "fixture signature must have one wire location"
    );
    matches[0]
}

fn mutate_serialized_signature(pczt: &[u8], signature: &[u8; 64]) -> Vec<u8> {
    let mut tampered = pczt.to_vec();
    tampered[signature_wire_offset(pczt, signature) + signature.len() - 1] ^= 1;
    Pczt::parse(&tampered).unwrap();
    tampered
}

fn assert_dynamic_rejected(
    fixture: &Path,
    request: &Path,
    proof_batch: &Path,
    signature_batch: &Path,
    response: &Path,
) {
    assert!(
        verify_dynamic_captured_response(
            &fixture.join("account-export.cbor"),
            request,
            proof_batch,
            signature_batch,
            response,
        )
        .is_err()
    );
}
