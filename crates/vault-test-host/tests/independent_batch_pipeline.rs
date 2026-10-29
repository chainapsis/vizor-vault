use std::{fs, path::PathBuf, sync::OnceLock, time::Duration};
use vault_core::{
    AccountContext, Error as OrdinaryError, Policy,
    independent_batch::{
        IndependentBatchError, IndependentBatchPolicy, validate_independent_batch_request,
    },
    signing_account::SigningAccountContext,
    validate_signing_request,
};
use vault_protocol::{
    BatchId, EffectHash, IndependentBatchRequest, IndependentBatchResponse,
    IndependentBatchResponseItem, Message, NetworkId, ReceiveStatus, SigningRequest, UrReassembler,
    encode_ur_fragments,
};
use vault_test_host::fixture::SYNTHETIC_SENDER_SEED;
use vault_test_host::independent_batch_fixture::{
    BatchHostVerificationError, build_conflicting_batch_request, sign_independent_batch_fixture,
    sign_independent_batch_fixture_for_seed_and_network, verify_and_finalize_independent_batch,
};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::BranchId;

fn public_fixture_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/independent-batch")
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
        if let ReceiveStatus::Complete(decoded) = reassembler
            .receive(&fragment, Duration::from_millis(index as u64))
            .unwrap()
        {
            completed = Some(decoded);
        }
    }
    completed.expect("frozen batch message must complete through UR transport")
}

fn signed() -> &'static vault_test_host::independent_batch_fixture::SignedIndependentBatchFixture {
    static SIGNED: OnceLock<
        vault_test_host::independent_batch_fixture::SignedIndependentBatchFixture,
    > = OnceLock::new();
    SIGNED.get_or_init(|| sign_independent_batch_fixture().unwrap())
}

#[test]
fn independent_batch_uses_distinct_owned_notes_and_round_trips() {
    let signed = signed();
    assert_eq!(signed.request.items.len(), 3);
    assert_eq!(signed.response.items.len(), 3);
    assert_eq!(signed.finalized.len(), 3);
    assert_eq!(
        signed.request.total_recipient_zat,
        signed
            .request
            .items
            .iter()
            .map(|item| item.recipient_zat)
            .sum::<u64>()
    );
    assert_eq!(
        signed.request.total_fee_zat,
        signed
            .request
            .items
            .iter()
            .map(|item| item.fee_zat)
            .sum::<u64>()
    );
    assert_eq!(
        signed.request.total_debit_zat,
        signed
            .request
            .items
            .iter()
            .map(|item| item.total_debit_zat)
            .sum::<u64>()
    );

    let nullifiers = signed
        .reviews
        .iter()
        .flat_map(|review| review.inputs.iter().map(|input| input.nullifier))
        .collect::<std::collections::HashSet<_>>();
    assert_eq!(nullifiers.len(), signed.reviews.len());
    let effects = signed
        .request
        .items
        .iter()
        .map(|item| item.effect_hash)
        .collect::<std::collections::HashSet<_>>();
    assert_eq!(effects.len(), signed.request.items.len());
    for (fixture, finalized) in signed.fixtures.iter().zip(&signed.finalized) {
        assert_eq!(fixture.effect_hash, finalized.effect_hash);
        assert_eq!(finalized.txid, finalized.effect_hash);
    }

    assert!(matches!(
        Message::decode_for_ur_type(
            vault_protocol::UrMessageType::BatchRequest.as_str(),
            &signed.request_wire
        )
        .unwrap(),
        Message::IndependentBatchRequest(_)
    ));
    assert!(matches!(
        Message::decode_for_ur_type(
            vault_protocol::UrMessageType::BatchResponse.as_str(),
            &signed.response_wire
        )
        .unwrap(),
        Message::IndependentBatchResponse(_)
    ));
}

#[test]
fn mainnet_and_testnet_batches_sign_and_finalize_under_exact_network_policy() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let signed = sign_independent_batch_fixture_for_seed_and_network(
            &SYNTHETIC_SENDER_SEED,
            true,
            network,
        )
        .unwrap();
        assert_eq!(signed.request.network, network);
        assert_eq!(signed.account_export.network, network);
        assert_eq!(signed.finalized.len(), signed.request.items.len());

        let account = SigningAccountContext::from_account_export(&signed.account_export).unwrap();
        let wrong = match network {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        assert!(matches!(
            validate_independent_batch_request(
                IndependentBatchPolicy::bounded(wrong),
                &signed.request,
                &account,
            ),
            Err(IndependentBatchError::Policy(
                OrdinaryError::NetworkMismatch
            ))
        ));
    }
}

#[test]
fn host_rejects_partial_reordered_and_foreign_response_sets() {
    let signed = signed();
    let originals = signed
        .fixtures
        .iter()
        .map(|fixture| fixture.proven_pczt.as_slice())
        .collect::<Vec<_>>();

    let partial = IndependentBatchResponse {
        items: signed.response.items[..2].to_vec(),
        ..signed.response.clone()
    };
    assert!(matches!(
        verify_and_finalize_independent_batch(
            &originals,
            &signed.request,
            &partial,
            &signed.fixtures[0].account_ufvk,
        ),
        Err(BatchHostVerificationError::ProtocolBinding)
    ));

    let mut reordered = signed.response.clone();
    reordered.items.swap(0, 1);
    assert!(matches!(
        verify_and_finalize_independent_batch(
            &originals,
            &signed.request,
            &reordered,
            &signed.fixtures[0].account_ufvk,
        ),
        Err(BatchHostVerificationError::ProtocolBinding)
    ));

    let mut foreign = signed.response.clone();
    foreign.items[2].effect_hash.0[0] ^= 1;
    assert!(matches!(
        verify_and_finalize_independent_batch(
            &originals,
            &signed.request,
            &foreign,
            &signed.fixtures[0].account_ufvk,
        ),
        Err(BatchHostVerificationError::ProtocolBinding)
    ));

    let replay_target = IndependentBatchRequest::new(
        BatchId::new([0xa2; 32]),
        signed.request.network,
        signed.request.account_commitment,
        signed.request.items.clone(),
    )
    .unwrap();
    assert!(matches!(
        verify_and_finalize_independent_batch(
            &originals,
            &replay_target,
            &signed.response,
            &signed.fixtures[0].account_ufvk,
        ),
        Err(BatchHostVerificationError::ProtocolBinding)
    ));
}

#[test]
fn derived_nullifiers_reject_a_protocol_valid_conflicting_batch() {
    let (account_export, request) = build_conflicting_batch_request().unwrap();
    let account = AccountContext::from_ufvk(
        request.network,
        &account_export.canonical_ufvk,
        request.account_commitment,
    )
    .unwrap();
    let items = request
        .items
        .iter()
        .map(|item| {
            let ordinary = SigningRequest::new(
                item.request_id,
                request.network,
                request.account_commitment,
                item.pczt().to_vec(),
            )
            .unwrap();
            let validated =
                validate_signing_request(Policy::nu6_3(request.network), &ordinary, &account)
                    .unwrap();
            let response = vault_core::sign_authorized(
                validated.authorize_for_test(),
                &vault_test_host::fixture::SYNTHETIC_SENDER_SEED,
            )
            .unwrap();
            IndependentBatchResponseItem {
                index: item.index,
                effect_hash: EffectHash::new(*item.effect_hash.as_bytes()),
                response,
            }
        })
        .collect();
    let response = IndependentBatchResponse::new(&request, items).unwrap();
    let placeholders = [b"first".as_slice(), b"second".as_slice()];
    assert!(matches!(
        verify_and_finalize_independent_batch(
            &placeholders,
            &request,
            &response,
            &account_export.canonical_ufvk,
        ),
        Err(BatchHostVerificationError::ConflictingSpend)
    ));
}

#[test]
fn frozen_public_batch_replays_through_transport_core_and_host() {
    let directory = public_fixture_dir();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(
        manifest["schema"],
        "seal-independent-transaction-batch-host-vector-v1"
    );
    assert_eq!(manifest["profile"], "independent_transaction_batch_v1");
    assert_eq!(manifest["activation"]["signer_mobile"], "closed");
    assert_eq!(manifest["activation"]["companion_mobile"], "closed");
    assert_eq!(manifest["transport"]["physical_qr_measurement"], "pending");
    for (name, entry) in manifest["artifacts"].as_object().unwrap() {
        let bytes = fs::read(directory.join(name)).unwrap();
        assert_eq!(entry["bytes"].as_u64().unwrap(), bytes.len() as u64);
        assert_eq!(
            entry["sha256"],
            hex::encode(vault_test_host::fixture::sha256(&bytes))
        );
    }

    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(directory.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("wrong account artifact kind")
    };
    let Message::IndependentBatchRequest(request) = ur_roundtrip(
        Message::decode_for_ur_type(
            vault_protocol::UrMessageType::BatchRequest.as_str(),
            &fs::read(directory.join("request.cbor")).unwrap(),
        )
        .unwrap(),
    ) else {
        panic!("wrong request artifact kind")
    };
    let Message::IndependentBatchResponse(response) = ur_roundtrip(
        Message::decode_for_ur_type(
            vault_protocol::UrMessageType::BatchResponse.as_str(),
            &fs::read(directory.join("response.cbor")).unwrap(),
        )
        .unwrap(),
    ) else {
        panic!("wrong response artifact kind")
    };
    response.verify_binding(&request).unwrap();
    assert_eq!(
        hex::encode(request.batch_digest.as_bytes()),
        manifest["bindings"]["batch_digest"]
    );
    assert_eq!(
        encode_ur_fragments(&Message::IndependentBatchRequest(request.clone()))
            .unwrap()
            .len() as u64,
        manifest["transport"]["request_default_fragment_count"]
            .as_u64()
            .unwrap()
    );

    let originals = (0..request.items.len())
        .map(|index| fs::read(directory.join(format!("item-{index}-proven.pczt"))).unwrap())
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
        let frozen = Transaction::read(
            &fs::read(directory.join(format!("item-{index}-final.tx"))).unwrap()[..],
            BranchId::Nu6_3,
        )
        .unwrap();
        assert_eq!(
            transaction.txid,
            *frozen.txid().as_ref(),
            "authorization data may be rerandomized, but the effect identity must stay frozen"
        );
        assert_eq!(transaction.effect_hash, request.items[index].effect_hash.0);
    }

    for (name, expected) in [
        ("partial-response.cbor", "ProtocolBinding"),
        ("foreign-item-response.cbor", "ProtocolBinding"),
    ] {
        let Message::IndependentBatchResponse(invalid) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::BatchResponse.as_str(),
            &fs::read(directory.join("negative").join(name)).unwrap(),
        )
        .unwrap() else {
            panic!("wrong negative response artifact kind")
        };
        assert!(
            matches!(
                verify_and_finalize_independent_batch(
                    &original_refs,
                    &request,
                    &invalid,
                    &account.canonical_ufvk,
                ),
                Err(BatchHostVerificationError::ProtocolBinding)
            ),
            "{expected}"
        );
    }
}
