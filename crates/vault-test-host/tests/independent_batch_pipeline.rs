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
    BatchId, EffectHash, IndependentBatchRequest, IndependentBatchRequestItem,
    IndependentBatchResponse, IndependentBatchResponseItem, Message, NetworkId, ReceiveStatus,
    SigningRequest, SigningResponse, UrReassembler, encode_ur_fragments,
};
use vault_test_host::fixture::SYNTHETIC_SENDER_SEED;
use vault_test_host::independent_batch_fixture::{
    BatchHostVerificationError, build_conflicting_batch_request, sign_independent_batch_fixture,
    sign_independent_batch_fixture_for_seed_and_network, verify_and_finalize_independent_batch,
};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::{UnifiedFullViewingKey, UnifiedSpendingKey};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::{BranchId, Network, Parameters};
use zip32::AccountId;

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

fn assert_current_projection_preserves_historical_profile(
    historical: &vault_protocol::AccountExport,
    current: &vault_protocol::AccountExport,
) {
    let params = match historical.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_SENDER_SEED)
        .expect("public seed fingerprint");
    assert_eq!(historical.account_index, 0);
    assert_eq!(current.account_index, 0);
    assert_eq!(historical.network, current.network);
    assert_eq!(
        historical.seed_fingerprint,
        vault_protocol::SeedFingerprint::new(fingerprint.to_bytes())
    );
    assert_eq!(historical.seed_fingerprint, current.seed_fingerprint);

    let historical_ufvk = UnifiedFullViewingKey::decode(&params, &historical.canonical_ufvk)
        .expect("historical public UFVK");
    let derived = UnifiedSpendingKey::from_seed(&params, &SYNTHETIC_SENDER_SEED, AccountId::ZERO)
        .expect("current public spending key")
        .to_unified_full_viewing_key();
    assert!(historical_ufvk.sapling().is_none());
    assert!(derived.sapling().is_some());
    assert_eq!(
        historical_ufvk.orchard().map(|key| key.to_bytes()),
        derived.orchard().map(|key| key.to_bytes())
    );
    assert_eq!(
        historical_ufvk.transparent().map(|key| key.serialize()),
        derived.transparent().map(|key| key.serialize())
    );
    let transparent: [u8; 65] = derived
        .transparent()
        .expect("current public transparent key")
        .serialize()
        .try_into()
        .expect("transparent key length");
    let historical_profile = Ufvk::try_from_items(vec![
        Fvk::Orchard(
            derived
                .orchard()
                .expect("current public Orchard key")
                .to_bytes(),
        ),
        Fvk::P2pkh(transparent),
    ])
    .expect("historical Orchard and transparent profile")
    .encode(&params.network_type());
    assert_eq!(historical_profile, historical.canonical_ufvk);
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

    let current_account = &signed().account_export;
    assert_current_projection_preserves_historical_profile(&account, current_account);
    let signing_account = SigningAccountContext::from_account_export(current_account).unwrap();
    let current_context = signing_account.account_context();
    let mut current_items = Vec::with_capacity(request.items.len());
    let mut current_responses = Vec::with_capacity(request.items.len());
    for (item, response_item) in request.items.iter().zip(&response.items) {
        let historical_ordinary = SigningRequest::new(
            item.request_id,
            request.network,
            account.account_commitment,
            item.pczt().to_vec(),
        )
        .unwrap();
        assert_eq!(historical_ordinary.request_digest, item.request_digest);
        assert_eq!(response_item.index, item.index);
        assert_eq!(response_item.effect_hash, item.effect_hash);
        assert_eq!(response_item.response.request_id, item.request_id);
        assert_eq!(
            response_item.response.account_commitment,
            account.account_commitment
        );
        assert_eq!(response_item.response.request_digest, item.request_digest);
        assert_eq!(
            item.recipient_zat.checked_add(item.fee_zat),
            Some(item.total_debit_zat)
        );
        let ordinary = SigningRequest::new(
            item.request_id,
            request.network,
            current_account.account_commitment,
            item.pczt().to_vec(),
        )
        .unwrap();
        let validated =
            validate_signing_request(Policy::nu6_3(request.network), &ordinary, current_context)
                .unwrap();
        assert_eq!(validated.effect_hash(), item.effect_hash.as_bytes());
        assert_eq!(validated.review().external.amount_zat, item.recipient_zat);
        assert_eq!(validated.review().fee_zat, item.fee_zat);
        let historical_review_hash = vault_core::review_hash_for_account_projection_for_test(
            validated.review(),
            account.account_commitment,
        )
        .unwrap();
        assert_eq!(historical_review_hash, item.review_hash);
        assert_eq!(historical_review_hash, response_item.response.review_hash);
        current_items.push(
            IndependentBatchRequestItem::new(
                item.index,
                item.request_id,
                request.network,
                current_account.account_commitment,
                item.pczt().to_vec(),
                *validated.review_hash(),
                item.effect_hash,
                item.recipient_zat,
                item.fee_zat,
                item.total_debit_zat,
            )
            .unwrap(),
        );
        current_responses.push(IndependentBatchResponseItem {
            index: response_item.index,
            effect_hash: response_item.effect_hash,
            response: SigningResponse::new(
                ordinary.request_id,
                ordinary.account_commitment,
                ordinary.request_digest,
                *validated.review_hash(),
                response_item.response.signatures.clone(),
            )
            .unwrap(),
        });
    }
    let current_request = IndependentBatchRequest::new(
        request.batch_id,
        request.network,
        current_account.account_commitment,
        current_items,
    )
    .unwrap();
    let current_response =
        IndependentBatchResponse::new(&current_request, current_responses).unwrap();

    let originals = (0..request.items.len())
        .map(|index| fs::read(directory.join(format!("item-{index}-proven.pczt"))).unwrap())
        .collect::<Vec<_>>();
    let original_refs = originals.iter().map(Vec::as_slice).collect::<Vec<_>>();
    let finalized = verify_and_finalize_independent_batch(
        &original_refs,
        &current_request,
        &current_response,
        &current_account.canonical_ufvk,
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
        assert_eq!(
            transaction.effect_hash,
            current_request.items[index].effect_hash.0
        );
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
