use std::{fs, path::PathBuf, time::Duration};

use pczt::{
    Pczt,
    roles::signer::{Signer, SpendAuthSignature},
};
use vault_core::{AccountContext, Policy, Review, validate_signing_request};
use vault_protocol::{
    Message, PoolId, ReceiveStatus, SigningRequest, SigningResponse, UrReassembler,
    encode_ur_fragments,
};
use vault_test_host::{
    finalization::verify_and_finalize,
    fixture::{effect_hash, sha256},
};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::BranchId;

fn fixture_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/ordinary-send")
}

fn ur_roundtrip(message: Message) -> Message {
    let mut reassembler = UrReassembler::new_for(vault_protocol::UrMessageType::from_ur_type(
        message.ur_type(),
    ));
    let mut completed = None;
    for (index, fragment) in encode_ur_fragments(&message)
        .unwrap()
        .into_iter()
        .enumerate()
    {
        match reassembler
            .receive(&fragment, Duration::from_millis(index as u64))
            .unwrap()
        {
            ReceiveStatus::Complete(message) => completed = Some(message),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    completed.expect("frozen message UR transport must complete")
}

fn decoded_account_request_response() -> (
    vault_protocol::AccountExport,
    SigningRequest,
    SigningResponse,
) {
    let directory = fixture_dir();
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(directory.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("wrong account artifact kind")
    };
    let request = ur_roundtrip(
        Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            &fs::read(directory.join("request.cbor")).unwrap(),
        )
        .unwrap(),
    );
    let response = ur_roundtrip(
        Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            &fs::read(directory.join("response.cbor")).unwrap(),
        )
        .unwrap(),
    );
    let Message::SigningRequest(request) = request else {
        panic!("wrong request artifact kind")
    };
    let Message::SigningResponse(response) = response else {
        panic!("wrong response artifact kind")
    };
    (account, request, response)
}

#[test]
fn frozen_wire_roundtrips_through_protocol_core_and_host() {
    let directory = fixture_dir();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    let (account_export, request, response) = decoded_account_request_response();
    let account = AccountContext::from_ufvk(
        account_export.network,
        &account_export.canonical_ufvk,
        account_export.account_commitment,
    )
    .unwrap();
    let validated =
        validate_signing_request(Policy::nu6_3(account_export.network), &request, &account)
            .unwrap();
    let frozen_review: Review =
        serde_json::from_slice(&fs::read(directory.join("review.json")).unwrap()).unwrap();

    assert_eq!(validated.review(), &frozen_review);
    assert_eq!(
        hex::encode(request.request_digest.as_bytes()),
        manifest["request_digest"].as_str().unwrap()
    );
    assert_eq!(
        hex::encode(validated.review_hash().as_bytes()),
        manifest["review_hash"].as_str().unwrap()
    );
    assert_eq!(
        hex::encode(validated.effect_hash()),
        manifest["effect_hash"].as_str().unwrap()
    );

    let proven = fs::read(directory.join("proven.pczt")).unwrap();
    let finalized = verify_and_finalize(&proven, &request, *validated.review_hash(), &response)
        .expect("frozen response must finalize the authoritative proven PCZT");
    let frozen_tx = Transaction::read(
        &fs::read(directory.join("final.tx")).unwrap()[..],
        BranchId::Nu6_3,
    )
    .unwrap();
    assert_eq!(finalized.txid, *frozen_tx.txid().as_ref());
    assert_eq!(
        frozen_tx.txid().to_string(),
        manifest["final_txid"].as_str().unwrap()
    );
    assert_eq!(
        hex::encode(finalized.txid),
        manifest["final_txid_bytes"].as_str().unwrap()
    );
    assert_eq!(finalized.effect_hash, effect_hash(&proven).unwrap());
}

#[test]
fn frozen_positive_and_negative_core_vectors_replay_at_recorded_stages() {
    let directory = fixture_dir();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    let (account_export, baseline_request, _) = decoded_account_request_response();
    let account = AccountContext::from_ufvk(
        account_export.network,
        &account_export.canonical_ufvk,
        account_export.account_commitment,
    )
    .unwrap();
    let baseline = validate_signing_request(
        Policy::nu6_3(account_export.network),
        &baseline_request,
        &account,
    )
    .unwrap();

    let malformed = manifest["negative_vectors"]
        .as_array()
        .unwrap()
        .iter()
        .find(|vector| vector["name"] == "incorrect-request-digest")
        .unwrap();
    let malformed_error = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(directory.join(malformed["malformed_request_artifact"].as_str().unwrap()))
            .unwrap(),
    )
    .expect_err("frozen inconsistent request digest must fail protocol decoding");
    assert_eq!(
        format!("{malformed_error:?}"),
        malformed["expected_protocol_decode_error"]
            .as_str()
            .unwrap()
    );

    let positive = &manifest["positive_vectors"][0];
    let Message::SigningRequest(metadata_request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(directory.join(positive["request_artifact"].as_str().unwrap())).unwrap(),
    )
    .unwrap() else {
        panic!("wrong positive artifact kind")
    };
    let metadata = validate_signing_request(
        Policy::nu6_3(account_export.network),
        &metadata_request,
        &account,
    )
    .unwrap();
    assert_ne!(
        metadata_request.request_digest,
        baseline_request.request_digest
    );
    assert_eq!(metadata.review(), baseline.review());
    assert_eq!(metadata.review_hash(), baseline.review_hash());
    assert_eq!(metadata.effect_hash(), baseline.effect_hash());

    for vector in manifest["negative_vectors"].as_array().unwrap() {
        let Some(request_artifact) = vector["request_artifact"].as_str() else {
            continue;
        };
        let Message::SigningRequest(request) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            &fs::read(directory.join(request_artifact)).unwrap(),
        )
        .unwrap() else {
            panic!("wrong negative request artifact kind")
        };
        let error =
            validate_signing_request(Policy::nu6_3(account_export.network), &request, &account)
                .err()
                .expect("frozen negative request must fail");
        assert_eq!(
            format!("{error:?}"),
            vector["expected_core_error"].as_str().unwrap(),
            "negative vector {} changed stage",
            vector["name"]
        );
    }
}

#[test]
fn frozen_adversarial_response_wires_fail_at_recorded_host_stages() {
    let directory = fixture_dir();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    let (_, request, response) = decoded_account_request_response();
    let proven = fs::read(directory.join("proven.pczt")).unwrap();

    for vector in manifest["negative_vectors"].as_array().unwrap() {
        let Some(wire_artifact) = vector["wire_artifact"].as_str() else {
            continue;
        };
        let Message::SigningResponse(adversarial) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            &fs::read(directory.join(wire_artifact)).unwrap(),
        )
        .unwrap() else {
            panic!("wrong adversarial response artifact kind")
        };
        if vector["name"] == "foreign-request-signature-response" {
            let Message::SigningRequest(source_request) = Message::decode_for_ur_type(
                vault_protocol::UrMessageType::SignRequest.as_str(),
                &fs::read(directory.join(vector["source_request_artifact"].as_str().unwrap()))
                    .unwrap(),
            )
            .unwrap() else {
                panic!("wrong foreign source request artifact kind")
            };
            let signature = &adversarial.signatures[0];
            let value_pool = match signature.pool {
                PoolId::Ironwood => orchard::ValuePool::Ironwood,
                PoolId::Orchard => orchard::ValuePool::Orchard,
                PoolId::Transparent | PoolId::Sapling => panic!("unsupported foreign pool"),
            };
            let mut signer = Signer::new(Pczt::parse(source_request.pczt()).unwrap()).unwrap();
            signer
                .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                    value_pool,
                    signature.action_index as usize,
                    signature.signature,
                ))
                .expect("foreign signature must be valid for its frozen source request");
        }
        let error = verify_and_finalize(&proven, &request, response.review_hash, &adversarial)
            .expect_err("adversarial response must fail");
        assert_eq!(
            format!("{error:?}"),
            vector["expected_host_error"].as_str().unwrap(),
            "negative vector {} changed stage",
            vector["name"]
        );
    }

    assert_eq!(
        hex::encode(sha256(&fs::read(directory.join("final.tx")).unwrap())),
        manifest["artifacts"]["final.tx"]["sha256"]
            .as_str()
            .unwrap()
    );
}
