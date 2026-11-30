use super::*;
use zeroize::Zeroizing;

fn reset(stats: &'static std::thread::LocalKey<std::cell::Cell<SensitiveCleanupStats>>) {
    stats.with(|value| value.set(SensitiveCleanupStats::default()));
}

fn stats(
    stats: &'static std::thread::LocalKey<std::cell::Cell<SensitiveCleanupStats>>,
) -> SensitiveCleanupStats {
    stats.with(std::cell::Cell::get)
}

fn signature(action_index: u32, fill: u8) -> ActionSignature {
    ActionSignature {
        pool: PoolId::Orchard,
        action_index,
        signature: [fill; 64],
    }
}

fn signing_response(signatures: Vec<ActionSignature>) -> SigningResponse {
    SigningResponse::new(
        RequestId([0x11; 32]),
        AccountCommitment([0x12; 32]),
        RequestDigest([0x13; 32]),
        ReviewHash([0x14; 32]),
        signatures,
    )
    .unwrap()
}

fn batch_item(index: u32, fill: u8) -> IndependentBatchRequestItem {
    IndependentBatchRequestItem::new(
        index,
        RequestId([fill; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x21; 32]),
        vec![fill; 32],
        ReviewHash([fill.wrapping_add(1); 32]),
        EffectHash([fill.wrapping_add(2); 32]),
        10,
        2,
        12,
    )
    .unwrap()
}

fn batch_request() -> IndependentBatchRequest {
    IndependentBatchRequest::new(
        BatchId([0x21; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x21; 32]),
        vec![batch_item(0, 0x23), batch_item(1, 0x24)],
    )
    .unwrap()
}

fn decode(kind: UrMessageType, wire: &[u8]) -> Result<Message, Error> {
    Message::decode_for_ur_type(kind.as_str(), wire)
}

fn assert_all_truncations_are_rejected(kind: UrMessageType, wire: &[u8]) {
    for end in 0..wire.len() {
        assert!(decode(kind, &wire[..end]).is_err(), "offset {end}");
    }
}

fn assert_all_truncations_clear_signatures(kind: UrMessageType, wire: &[u8]) {
    for end in 0..wire.len() {
        reset(&ACTION_SIGNATURE_DROPS);
        assert!(decode(kind, &wire[..end]).is_err(), "offset {end}");
        let cleanup = stats(&ACTION_SIGNATURE_DROPS);
        assert_eq!(cleanup.observed, cleanup.cleared, "offset {end}");
    }
}

#[test]
fn current_pczt_leaves_are_zeroizing_cloneable_and_movable() {
    let request = SigningRequest::new(
        RequestId([0x30; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x21; 32]),
        vec![0x30; 31],
    )
    .unwrap();
    let batch = batch_item(0, 0x31);
    let request_copy = request.clone();
    let batch_copy = batch.clone();
    assert_eq!(request, request_copy);
    assert_eq!(batch, batch_copy);
    let owners: [Zeroizing<Vec<u8>>; 4] = [
        Zeroizing::new(request.into_pczt()),
        Zeroizing::new(request_copy.into_pczt()),
        batch.into_pczt_for_test(),
        batch_copy.into_pczt_for_test(),
    ];
    assert_eq!(owners[0].as_slice(), &[0x30; 31]);
    assert_eq!(owners[1].as_slice(), &[0x30; 31]);
    assert_eq!(owners[2].as_slice(), &[0x31; 32]);
    assert_eq!(owners[3].as_slice(), &[0x31; 32]);
}

#[test]
fn batch_pczt_constructor_clears_rejected_owned_input() {
    reset(&PCZT_CONSTRUCTOR_CLEANUPS);
    assert!(matches!(
        IndependentBatchRequestItem::new(
            0,
            RequestId([0x42; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x21; 32]),
            vec![0x42; 32],
            ReviewHash([0x43; 32]),
            EffectHash([0x44; 32]),
            10,
            2,
            13,
        ),
        Err(Error::BatchAmountMismatch)
    ));
    assert_eq!(
        stats(&PCZT_CONSTRUCTOR_CLEANUPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn account_export_clears_owned_ufvk_on_constructor_and_decode_failures() {
    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint([0x51; 32]),
            "owned-sensitive-ufvké".to_owned(),
        ),
        Err(Error::InvalidCanonicalUfvk)
    ));
    assert_eq!(
        stats(&UFVK_TEMP_CLEANUPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );

    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x52; 32]),
        "owned-sensitive-ufvk".to_owned(),
    )
    .unwrap();
    let mut wire = Message::AccountExport(account).encode().unwrap();
    *wire.last_mut().unwrap() ^= 1;
    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        decode(UrMessageType::Account, &wire),
        Err(Error::AccountCommitmentMismatch)
    ));
    assert_eq!(
        stats(&UFVK_TEMP_CLEANUPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn batch_digest_tamper_preserves_the_typed_validation_error() {
    let mut wire = Message::IndependentBatchRequest(batch_request())
        .encode()
        .unwrap();
    *wire.last_mut().unwrap() ^= 1;
    assert!(matches!(
        decode(UrMessageType::BatchRequest, &wire),
        Err(Error::BatchDigestMismatch)
    ));
}

#[test]
fn action_signatures_clear_on_success_constructor_failure_and_partial_decode() {
    reset(&ACTION_SIGNATURE_DROPS);
    let response = signing_response(vec![signature(0, 0x71)]);
    let response_copy = response.clone();
    drop((response, response_copy));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );

    reset(&ACTION_SIGNATURE_DROPS);
    assert!(matches!(
        SigningResponse::new(
            RequestId([0x72; 32]),
            AccountCommitment([0x73; 32]),
            RequestDigest([0x74; 32]),
            ReviewHash([0x75; 32]),
            vec![signature(0, 0x76), signature(0, 0x77)],
        ),
        Err(Error::DuplicateActionSignature { .. })
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );

    let wire = Message::SigningResponse(signing_response(vec![
        signature(0, 0x78),
        signature(1, 0x79),
    ]))
    .encode()
    .unwrap();
    reset(&ACTION_SIGNATURE_DROPS);
    assert!(decode(UrMessageType::SignResponse, &wire[..wire.len() - 1]).is_err());
    let cleanup = stats(&ACTION_SIGNATURE_DROPS);
    assert_eq!(cleanup.observed, cleanup.cleared);
}

#[test]
fn late_noncanonical_signature_order_clears_every_decoded_signature() {
    let mut wire = Message::SigningResponse(signing_response(vec![
        signature(0, 0x7a),
        signature(1, 0x7b),
    ]))
    .encode()
    .unwrap();
    let mut decoder = minicbor::Decoder::new(&wire);
    let fields = decoder.map().unwrap().unwrap();
    let mut indexes = Vec::new();
    for _ in 0..fields {
        let key = decoder.u8().unwrap();
        if key != 6 {
            decoder.skip().unwrap();
            continue;
        }
        assert_eq!(decoder.array().unwrap(), Some(2));
        for _ in 0..2 {
            assert_eq!(decoder.array().unwrap(), Some(3));
            decoder.u8().unwrap();
            indexes.push(decoder.position());
            decoder.u32().unwrap();
            decoder.bytes().unwrap();
        }
    }
    assert_eq!(indexes.len(), 2);
    wire[indexes[0]] = 1;
    wire[indexes[1]] = 0;
    reset(&ACTION_SIGNATURE_DROPS);
    assert_eq!(
        decode(UrMessageType::SignResponse, &wire),
        Err(Error::NonCanonicalActionOrder)
    );
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}

#[test]
fn signing_round_parent_cleanup_keeps_signature_leaf_cleanup() {
    reset(&ACTION_SIGNATURE_DROPS);
    drop(crate::signing_round::SigningRoundResponseItem::new(
        (signing_response(vec![signature(0, 0x81)])).signatures,
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn current_request_decoders_reject_every_truncation_offset() {
    let signing = Message::SigningRequest(
        SigningRequest::new(
            RequestId([0x82; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x21; 32]),
            vec![0x82; 32],
        )
        .unwrap(),
    )
    .encode()
    .unwrap();
    assert_all_truncations_are_rejected(UrMessageType::SignRequest, &signing);
    let batch = Message::IndependentBatchRequest(batch_request())
        .encode()
        .unwrap();
    assert_all_truncations_are_rejected(UrMessageType::BatchRequest, &batch);
}

#[test]
fn signature_count_rejections_clear_every_owned_signature() {
    reset(&ACTION_SIGNATURE_DROPS);
    assert!(matches!(
        SigningResponse::new(
            RequestId([0x91; 32]),
            AccountCommitment([0x92; 32]),
            RequestDigest([0x93; 32]),
            ReviewHash([0x94; 32]),
            Vec::new(),
        ),
        Err(Error::ActionSignatureCount(0))
    ));
    let signatures = (0..=MAX_ACTION_SIGNATURES)
        .map(|index| signature(index as u32, 0x95))
        .collect();
    assert!(matches!(
        SigningResponse::new(
            RequestId([0x96; 32]),
            AccountCommitment([0x97; 32]),
            RequestDigest([0x98; 32]),
            ReviewHash([0x99; 32]),
            signatures,
        ),
        Err(Error::ActionSignatureCount(count)) if count == MAX_ACTION_SIGNATURES + 1
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: MAX_ACTION_SIGNATURES + 1,
            cleared: MAX_ACTION_SIGNATURES + 1,
        }
    );
}

#[test]
fn response_decoders_clear_completed_signatures_at_all_truncation_offsets() {
    let signing = Message::SigningResponse(signing_response(vec![
        signature(0, 0xb1),
        signature(1, 0xb2),
    ]))
    .encode()
    .unwrap();
    assert_all_truncations_clear_signatures(UrMessageType::SignResponse, &signing);

    let batch = batch_request();
    let items = batch
        .items
        .iter()
        .map(|item| IndependentBatchResponseItem {
            index: item.index,
            effect_hash: item.effect_hash,
            response: SigningResponse::new(
                item.request_id,
                batch.account_commitment,
                item.request_digest,
                item.review_hash,
                vec![signature(0, 0xb3 + item.index as u8)],
            )
            .unwrap(),
        })
        .collect();
    let response = IndependentBatchResponse::new(&batch, items).unwrap();
    let wire = Message::IndependentBatchResponse(response)
        .encode()
        .unwrap();
    assert_all_truncations_clear_signatures(UrMessageType::BatchResponse, &wire);
}

#[test]
fn current_message_encoding_matches_bounded_and_public_writers() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        "uviewtest1synthetic".to_owned(),
    )
    .unwrap()
    .with_display_name(Some("Vault".to_owned()))
    .unwrap();
    let account_message = Message::AccountExport(account);
    let Message::AccountExport(decoded_account) =
        decode(UrMessageType::Account, &account_message.encode().unwrap()).unwrap()
    else {
        panic!("typed account decode")
    };
    assert_eq!(decoded_account.display_name.as_deref(), Some("Vault"));
    let messages = vec![
        account_message,
        Message::SigningRequest(
            SigningRequest::new(
                RequestId([1; 32]),
                NetworkId::Testnet,
                AccountCommitment([2; 32]),
                vec![0xa5; MAX_PCZT_BYTES],
            )
            .unwrap(),
        ),
        Message::SigningResponse(signing_response(vec![signature(0, 0xc1)])),
        Message::IndependentBatchRequest(batch_request()),
    ];
    for message in messages {
        let mut reference = minicbor::Encoder::new(Vec::new());
        crate::map_codec::encode(&message, &mut reference).unwrap();
        let reference = Zeroizing::new(reference.into_writer());
        let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
        crate::map_codec::encode(&message, &mut counter).unwrap();
        assert_eq!(counter.into_writer().len(), reference.len());
        assert_eq!(
            message.encode_sensitive().unwrap().as_slice(),
            reference.as_slice()
        );
        assert_eq!(message.encode().unwrap().as_slice(), reference.as_slice());
        assert_eq!(decode(message.message_type(), &reference).unwrap(), message);

        let mut short = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(
            reference.len() - 1,
        ));
        assert!(matches!(
            crate::map_codec::encode(&message, &mut short),
            Err(Error::CborEncode)
        ));
        // A full rejected writer can retain a zeroizing prefix. Encoding failed,
        // so callers must never adopt that prefix as a complete message.
        if let Ok(prefix) = short.into_writer().finish() {
            assert_eq!(prefix.len(), reference.len() - 1);
            assert_eq!(prefix.as_slice(), &reference[..reference.len() - 1]);
            assert!(decode(message.message_type(), &prefix).is_err());
        }
    }
}

#[test]
fn responses_reject_removed_software_metadata() {
    let request = batch_request();
    let items = request
        .items
        .iter()
        .map(|item| IndependentBatchResponseItem {
            index: item.index,
            effect_hash: item.effect_hash,
            response: SigningResponse::new(
                item.request_id,
                request.account_commitment,
                item.request_digest,
                item.review_hash,
                vec![signature(0, 7)],
            )
            .unwrap(),
        })
        .collect();
    let batch = IndependentBatchResponse::new(&request, items).unwrap();
    batch.verify_binding(&request).unwrap();
    for message in [
        Message::IndependentBatchResponse(batch),
        Message::SigningResponse(signing_response(vec![signature(0, 7)])),
    ] {
        let mut bytes = message.encode().unwrap();
        assert_eq!(decode(message.message_type(), &bytes).unwrap(), message);
        bytes[0] += 1;
        bytes.extend_from_slice(&[20, 0x83, 9, 8, 7]);
        assert!(matches!(
            decode(message.message_type(), &bytes),
            Err(Error::CborShape)
        ));
    }
}

#[test]
fn debug_output_omits_private_payloads() {
    let signature = signature(7, 0xab);
    let rendered = format!("{signature:?}");
    assert!(rendered.contains("action_index: 7"));
    assert!(!rendered.contains("171"), "{rendered}");

    let request = batch_request();
    let rendered = format!("{request:?}");
    assert!(!rendered.contains("35, 35"), "{rendered}");

    let response = signing_response(vec![signature]);
    let rendered = format!("{response:?}");
    assert!(!rendered.contains("171"), "{rendered}");
    // Request ID, account commitment, request digest and review hash bytes.
    for byte in ["17, 17", "18, 18", "19, 19", "20, 20"] {
        assert!(!rendered.contains(byte), "{rendered}");
    }
    assert!(rendered.contains("RequestId(..)"), "{rendered}");

    let rendered = format!("{:?}", batch_request());
    assert!(!rendered.contains("total_"), "{rendered}");
    assert!(!rendered.contains("33, 33"), "{rendered}");
}

#[test]
fn account_export_clears_ufvk_and_name_for_every_owner() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x53; 32]),
        "owned-sensitive-ufvk".to_owned(),
    )
    .unwrap()
    .with_display_name(Some("Wallet 1".to_owned()))
    .unwrap();
    let clone = account.clone();
    reset(&ACCOUNT_EXPORT_DROPS);
    drop(clone);
    drop(account);
    assert_eq!(
        stats(&ACCOUNT_EXPORT_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}

#[test]
fn account_export_clears_rejected_and_replaced_display_names() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x54; 32]),
        "owned-sensitive-ufvk".to_owned(),
    )
    .unwrap()
    .with_display_name(Some("Wallet 1".to_owned()))
    .unwrap();
    reset(&DISPLAY_NAME_CLEANUPS);
    let account = account
        .with_display_name(Some("Wallet 2".to_owned()))
        .unwrap();
    assert_eq!(account.display_name.as_deref(), Some("Wallet 2"));
    assert!(matches!(
        account.with_display_name(Some("x".repeat(65))),
        Err(Error::ResourceLimit)
    ));
    assert_eq!(
        stats(&DISPLAY_NAME_CLEANUPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}
