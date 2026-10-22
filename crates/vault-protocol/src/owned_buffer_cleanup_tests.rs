use super::*;
use crate::signing_round::SigningRoundResponseItem;
use zcash_address::{ToAddress, ZcashAddress};
use zcash_protocol::consensus::NetworkType;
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

fn linked_request() -> LinkedTexRequest {
    let account = AccountCommitment([0x31; 32]);
    let funding = LinkedTexFundingRequest::new(
        RequestId([0x32; 32]),
        NetworkId::Testnet,
        account,
        vec![0x33; 32],
        ReviewHash([0x34; 32]),
        EffectHash([0x35; 32]),
        0,
        {
            let mut key = [0x36; 33];
            key[0] = 2;
            key
        },
        0,
        20,
        2,
        8,
    )
    .unwrap();
    let payment = LinkedTexPaymentRequest::new(
        RequestId([0x37; 32]),
        NetworkId::Testnet,
        account,
        vec![0x38; 32],
        ReviewHash([0x39; 32]),
        EffectHash([0x3a; 32]),
        [0x3b; 32],
        0,
        20,
        18,
        2,
    )
    .unwrap();
    LinkedTexRequest::new(
        RequestId([0x3c; 32]),
        NetworkId::Testnet,
        account,
        TexContextCommitment([0x3d; 32]),
        2_000_000,
        ZcashAddress::from_tex(NetworkType::Test, [0x3e; 20]).encode(),
        [0x3e; 20],
        funding,
        payment,
    )
    .unwrap()
}

fn linked_response(request: &LinkedTexRequest) -> LinkedTexResponse {
    let funding = SigningResponse::new(
        request.funding.request_id,
        request.account_commitment,
        request.funding.request_digest,
        request.funding.review_hash,
        vec![signature(0, 0x3f)],
    )
    .unwrap();
    let payment =
        LinkedTexPaymentResponse::new(&request.payment, vec![0x30, 0x06, 1, 2, 3, 4, 5, 6])
            .unwrap();
    LinkedTexResponse::new(request, funding, payment).unwrap()
}

fn operation_request() -> TransparentOperationRequest {
    TransparentOperationRequest::new(
        RequestId([0x41; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x42; 32]),
        OperationContextCommitment([0x43; 32]),
        vec![
            OperationTransaction::new(RequestId([0x44; 32]), vec![0x44; 32]).unwrap(),
            OperationTransaction::new(RequestId([0x45; 32]), vec![0x45; 32]).unwrap(),
        ],
        Some(OperationEdge {
            parent_output_index: 0,
            child_input_index: 0,
        }),
        None,
    )
    .unwrap()
}

fn assert_all_truncations_are_rejected(wire: &[u8]) {
    for end in 0..wire.len() {
        assert!(Message::decode(&wire[..end]).is_err(), "offset {end}");
    }
}

fn assert_all_truncations_clear_signatures(wire: &[u8], minimum_observed: usize) {
    let mut most_observed = 0;
    for end in 0..wire.len() {
        reset(&ACTION_SIGNATURE_DROPS);
        assert!(Message::decode(&wire[..end]).is_err(), "offset {end}");
        let cleanup = stats(&ACTION_SIGNATURE_DROPS);
        assert_eq!(cleanup.observed, cleanup.cleared, "offset {end}");
        most_observed = most_observed.max(cleanup.observed);
    }
    assert!(most_observed >= minimum_observed);
}

#[test]
fn pczt_leaf_fields_are_zeroizing_cloneable_and_movable() {
    let batch = batch_item(0, 0x31);
    let funding = linked_tex::LinkedTexFundingRequest::new(
        RequestId([0x32; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x21; 32]),
        vec![0x32; 33],
        ReviewHash([0x33; 32]),
        EffectHash([0x34; 32]),
        0,
        {
            let mut key = [0x35; 33];
            key[0] = 2;
            key
        },
        0,
        20,
        2,
        8,
    )
    .unwrap();
    let payment = linked_tex::LinkedTexPaymentRequest::new(
        RequestId([0x36; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x21; 32]),
        vec![0x36; 34],
        ReviewHash([0x37; 32]),
        EffectHash([0x38; 32]),
        [0x39; 32],
        0,
        20,
        18,
        2,
    )
    .unwrap();
    let operation = OperationTransaction::new(RequestId([0x3a; 32]), vec![0x3a; 35]).unwrap();

    let batch_copy = batch.clone();
    let funding_copy = funding.clone();
    let payment_copy = payment.clone();
    let operation_copy = operation.clone();
    assert_eq!(batch, batch_copy);
    assert_eq!(funding, funding_copy);
    assert_eq!(payment, payment_copy);
    assert_eq!(operation, operation_copy);

    let owners: [Zeroizing<Vec<u8>>; 8] = [
        batch.into_pczt_for_test(),
        batch_copy.into_pczt_for_test(),
        funding.into_pczt_for_test(),
        funding_copy.into_pczt_for_test(),
        payment.into_pczt_for_test(),
        payment_copy.into_pczt_for_test(),
        operation.into_pczt_for_test(),
        operation_copy.into_pczt_for_test(),
    ];
    assert_eq!(owners[0].as_slice(), &[0x31; 32]);
    assert_eq!(owners[1].as_slice(), &[0x31; 32]);
    assert_eq!(owners[2].as_slice(), &[0x32; 33]);
    assert_eq!(owners[3].as_slice(), &[0x32; 33]);
    assert_eq!(owners[4].as_slice(), &[0x36; 34]);
    assert_eq!(owners[5].as_slice(), &[0x36; 34]);
    assert_eq!(owners[6].as_slice(), &[0x3a; 35]);
    assert_eq!(owners[7].as_slice(), &[0x3a; 35]);
}

#[test]
fn pczt_constructors_clear_inputs_rejected_after_ownership_transfer() {
    reset(&PCZT_CONSTRUCTOR_CLEANUPS);
    let account = AccountCommitment([0x41; 32]);

    assert!(matches!(
        IndependentBatchRequestItem::new(
            0,
            RequestId([0x42; 32]),
            NetworkId::Testnet,
            account,
            vec![0x42; 32],
            ReviewHash([0x43; 32]),
            EffectHash([0x44; 32]),
            10,
            2,
            13,
        ),
        Err(Error::BatchAmountMismatch)
    ));
    assert!(
        linked_tex::LinkedTexFundingRequest::new(
            RequestId([0x45; 32]),
            NetworkId::Testnet,
            account,
            vec![0x45; 32],
            ReviewHash([0x46; 32]),
            EffectHash([0x47; 32]),
            0,
            {
                let mut key = [0x48; 33];
                key[0] = 2;
                key
            },
            0,
            MAX_MONEY_ZAT + 1,
            1,
            1,
        )
        .is_err()
    );
    assert!(matches!(
        linked_tex::LinkedTexPaymentRequest::new(
            RequestId([0x49; 32]),
            NetworkId::Testnet,
            account,
            vec![0x49; 32],
            ReviewHash([0x4a; 32]),
            EffectHash([0x4b; 32]),
            [0x4c; 32],
            0,
            20,
            17,
            2,
        ),
        Err(Error::LinkedTexAmountMismatch)
    ));
    assert!(matches!(
        OperationTransaction::new(RequestId([0x4d; 32]), Vec::new()),
        Err(Error::EmptyPczt)
    ));

    assert_eq!(
        stats(&PCZT_CONSTRUCTOR_CLEANUPS),
        SensitiveCleanupStats {
            observed: 4,
            cleared: 4,
        }
    );
}

#[test]
fn account_export_clears_ufvk_when_later_capability_validation_fails() {
    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint([0x51; 32]),
            "owned-sensitive-ufvk".to_owned(),
            AccountCapabilities(u32::MAX),
        ),
        Err(Error::UnsupportedCapabilities(_))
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
fn account_export_decode_clears_constructed_ufvk_on_commitment_mismatch() {
    let ufvk = "owned-sensitive-ufvk";
    let commitment = compute_account_commitment(NetworkId::Testnet, 0, ufvk).unwrap();
    let mut claimed = *commitment.as_bytes();
    claimed[0] ^= 1;
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(8)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(1)
        .unwrap()
        .u8(NetworkId::Testnet as u8)
        .unwrap()
        .u32(0)
        .unwrap()
        .bytes(&[0x52; 32])
        .unwrap()
        .str(ufvk)
        .unwrap()
        .u32(AccountCapabilities::KNOWN_MASK)
        .unwrap()
        .bytes(&claimed)
        .unwrap();

    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        Message::decode(&encoder.into_writer()),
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
fn account_pairing_constructor_clears_owned_ufvk_when_validation_fails() {
    let mut account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x53; 32]),
        "owned-sensitive-pairing-ufvk".to_owned(),
        AccountCapabilities(AccountCapabilities::KNOWN_MASK),
    )
    .unwrap();
    account.account_commitment.0[0] ^= 1;

    reset(&UFVK_TEMP_CLEANUPS);
    assert!(matches!(
        AccountPairingEnvelopeV1::new(account),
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
fn partial_batch_and_operation_decodes_preserve_validation_errors() {
    let account = AccountCommitment([0x21; 32]);
    let batch = IndependentBatchRequest::new(
        BatchId([0x61; 32]),
        NetworkId::Testnet,
        account,
        vec![batch_item(0, 0x62), batch_item(1, 0x63)],
    )
    .unwrap();
    let mut batch_wire = Message::IndependentBatchRequest(batch).encode().unwrap();
    *batch_wire.last_mut().unwrap() ^= 1;
    assert!(matches!(
        Message::decode(&batch_wire),
        Err(Error::BatchDigestMismatch)
    ));

    let operation = TransparentOperationRequest::new(
        RequestId([0x64; 32]),
        NetworkId::Testnet,
        account,
        OperationContextCommitment([0x65; 32]),
        vec![OperationTransaction::new(RequestId([0x66; 32]), vec![0x66; 32]).unwrap()],
        None,
        None,
    )
    .unwrap();
    let mut operation_wire = Message::TransparentOperationRequest(Box::new(operation))
        .encode()
        .unwrap();
    *operation_wire.last_mut().unwrap() ^= 1;
    assert!(matches!(
        Message::decode(&operation_wire),
        Err(Error::InvalidTransparentOperation("request digest"))
    ));
}

#[test]
fn action_signatures_clear_on_success_constructor_failure_and_partial_decode() {
    reset(&ACTION_SIGNATURE_DROPS);
    let response = signing_response(vec![signature(0, 0x71)]);
    let response_copy = response.clone();
    assert_eq!(response, response_copy);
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
    assert!(Message::decode(&wire[..wire.len() - 1]).is_err());
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn der_signature_constructor_clears_rejected_owned_input() {
    reset(&DER_SIGNATURE_CONSTRUCTOR_CLEANUPS);
    assert!(matches!(
        TransparentDerSignature::new(vec![0x31; 8]),
        Err(Error::InvalidTransparentSignature)
    ));
    assert_eq!(
        stats(&DER_SIGNATURE_CONSTRUCTOR_CLEANUPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn der_signature_clones_and_validation_temporary_clear_each_allocation() {
    let signature = TransparentDerSignature::new(vec![0x30, 0x06, 1, 2, 3, 4, 5, 6]).unwrap();
    reset(&DER_SIGNATURE_DROPS);
    let copy = signature.clone();
    drop((signature, copy));
    assert_eq!(
        stats(&DER_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );

    let request = linked_request();
    let response = linked_response(&request);
    reset(&DER_SIGNATURE_DROPS);
    response.validate().unwrap();
    drop(response);
    assert_eq!(
        stats(&DER_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}

#[test]
fn der_signature_clears_on_late_decode_and_response_binding_failures() {
    let request = linked_request();
    let mut response = linked_response(&request);
    response.payment.input_index = 1;
    let mut encoder = minicbor::Encoder::new(Vec::new());
    linked_tex::encode_response(&mut encoder, &response).unwrap();
    let wire = encoder.into_writer();
    drop(response);

    reset(&DER_SIGNATURE_DROPS);
    assert!(matches!(
        Message::decode(&wire),
        Err(Error::InvalidTransparentSignature)
    ));
    assert_eq!(
        stats(&DER_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );

    let funding = SigningResponse::new(
        request.funding.request_id,
        request.account_commitment,
        request.funding.request_digest,
        request.funding.review_hash,
        vec![signature(0, 0x40)],
    )
    .unwrap();
    let mut payment =
        LinkedTexPaymentResponse::new(&request.payment, vec![0x30, 0x06, 7, 8, 9, 10, 11, 12])
            .unwrap();
    payment.request_digest.0[0] ^= 1;
    reset(&DER_SIGNATURE_DROPS);
    assert!(matches!(
        LinkedTexResponse::new(&request, funding, payment),
        Err(Error::LinkedTexBindingMismatch)
    ));
    assert_eq!(
        stats(&DER_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 1,
            cleared: 1,
        }
    );
}

#[test]
fn signing_round_parent_cleanup_remains_compatible_with_signature_leaf_cleanup() {
    reset(&ACTION_SIGNATURE_DROPS);
    drop(SigningRoundResponseItem::new(
        0,
        signing_response(vec![signature(0, 0x81)]),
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
fn request_decoders_reject_every_truncation_offset() {
    let batch_wire = Message::IndependentBatchRequest(batch_request())
        .encode()
        .unwrap();
    assert_all_truncations_are_rejected(&batch_wire);

    let linked_wire = Message::LinkedTexRequest(Box::new(linked_request()))
        .encode()
        .unwrap();
    assert_all_truncations_are_rejected(&linked_wire);

    let operation_wire = Message::TransparentOperationRequest(Box::new(operation_request()))
        .encode()
        .unwrap();
    assert_all_truncations_are_rejected(&operation_wire);
}

#[test]
fn aggregate_and_message_clones_preserve_owned_pczt_values() {
    let messages = vec![
        Message::IndependentBatchRequest(batch_request()),
        Message::LinkedTexRequest(Box::new(linked_request())),
        Message::TransparentOperationRequest(Box::new(operation_request())),
    ];
    let copies = messages.clone();
    assert_eq!(messages, copies);
    for (message, copy) in messages.iter().zip(&copies) {
        assert_eq!(message.encode().unwrap(), copy.encode().unwrap());
    }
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
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats::default()
    );

    let mut signatures = Vec::with_capacity(MAX_ACTION_SIGNATURES + 1);
    for action_index in 0..=MAX_ACTION_SIGNATURES {
        signatures.push(signature(action_index as u32, 0x95));
    }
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
fn unsorted_signing_response_is_rejected_as_noncanonical_and_cleared() {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(7)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(3)
        .unwrap()
        .bytes(&[0xa1; 32])
        .unwrap()
        .bytes(&[0xa2; 32])
        .unwrap()
        .bytes(&[0xa3; 32])
        .unwrap()
        .bytes(&[0xa4; 32])
        .unwrap()
        .array(2)
        .unwrap();
    for action_index in [1, 0] {
        encoder
            .array(3)
            .unwrap()
            .u8(PoolId::Orchard as u8)
            .unwrap()
            .u32(action_index)
            .unwrap()
            .bytes(&[0xa5; 64])
            .unwrap();
    }

    reset(&ACTION_SIGNATURE_DROPS);
    assert!(matches!(
        Message::decode(&encoder.into_writer()),
        Err(Error::NonCanonicalCbor)
    ));
    assert_eq!(
        stats(&ACTION_SIGNATURE_DROPS),
        SensitiveCleanupStats {
            observed: 2,
            cleared: 2,
        }
    );
}

#[test]
fn nonminimal_signing_response_is_rejected_as_noncanonical_and_cleared() {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(7)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(3)
        .unwrap()
        .bytes(&[0xaa; 32])
        .unwrap()
        .bytes(&[0xab; 32])
        .unwrap()
        .bytes(&[0xac; 32])
        .unwrap()
        .bytes(&[0xad; 32])
        .unwrap()
        .array(1)
        .unwrap()
        .array(3)
        .unwrap()
        .u8(PoolId::Orchard as u8)
        .unwrap();
    let mut wire = encoder.into_writer();
    wire.extend_from_slice(&[0x1a, 0, 0, 0, 0]);
    let mut encoder = minicbor::Encoder::new(wire);
    encoder.bytes(&[0xae; 64]).unwrap();

    reset(&ACTION_SIGNATURE_DROPS);
    assert!(matches!(
        Message::decode(&encoder.into_writer()),
        Err(Error::NonCanonicalCbor)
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
fn response_decoders_clear_completed_signatures_at_all_truncation_offsets() {
    let signing_wire = Message::SigningResponse(signing_response(vec![
        signature(0, 0xb1),
        signature(1, 0xb2),
    ]))
    .encode()
    .unwrap();
    assert_all_truncations_clear_signatures(&signing_wire, 1);

    let batch = batch_request();
    let batch_items = batch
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
    let batch_response = IndependentBatchResponse::new(&batch, batch_items).unwrap();
    let batch_wire = Message::IndependentBatchResponse(batch_response)
        .encode()
        .unwrap();
    assert_all_truncations_clear_signatures(&batch_wire, 1);

    let operation = operation_request();
    let operation_responses = operation
        .transactions
        .iter()
        .enumerate()
        .map(|(index, transaction)| {
            SigningResponse::new(
                transaction.request_id,
                operation.account_commitment,
                RequestDigest([0xb5 + index as u8; 32]),
                ReviewHash([0xb7 + index as u8; 32]),
                vec![signature(0, 0xb9 + index as u8)],
            )
            .unwrap()
        })
        .collect();
    let operation_response = TransparentOperationResponse::new(
        operation.operation_id,
        operation.account_commitment,
        operation.context_commitment,
        operation.operation_digest,
        ReviewHash([0xbb; 32]),
        operation_responses,
    )
    .unwrap();
    let operation_wire = Message::TransparentOperationResponse(Box::new(operation_response))
        .encode()
        .unwrap();
    assert_all_truncations_clear_signatures(&operation_wire, 1);
}

#[test]
fn message_encoding_uses_the_same_canonical_body_with_a_measured_bounded_writer() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        "uviewtest1synthetic".to_owned(),
        AccountCapabilities::new(1).unwrap(),
    )
    .unwrap();
    let linked = linked_request();
    let messages = vec![
        Message::AccountExport(account.clone()),
        Message::AccountPairingEnvelopeV1(Box::new(
            AccountPairingEnvelopeV1::new(account).unwrap(),
        )),
        Message::SigningRequest(
            SigningRequest::new(
                RequestId([1; 32]),
                NetworkId::Testnet,
                AccountCommitment([2; 32]),
                vec![0xa5; MAX_PCZT_BYTES],
            )
            .unwrap(),
        ),
        Message::IndependentBatchRequest(batch_request()),
        Message::LinkedTexResponse(Box::new(linked_response(&linked))),
        Message::LinkedTexRequest(Box::new(linked)),
        Message::TransparentOperationRequest(Box::new(operation_request())),
    ];
    for message in messages {
        // The growing writer is test-only, to compare the unchanged CBOR body
        // with both the bounded private path and the public Vec transfer.
        let mut reference = minicbor::Encoder::new(Vec::new());
        message.encode_to(&mut reference).unwrap();
        let reference = Zeroizing::new(reference.into_writer());
        let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
        message.encode_to(&mut counter).unwrap();
        assert_eq!(counter.into_writer().len(), reference.len());
        assert_eq!(
            message.encode_sensitive().unwrap().as_slice(),
            reference.as_slice()
        );
        assert_eq!(message.encode().unwrap().as_slice(), reference.as_slice());
        assert_eq!(Message::decode(&reference).unwrap(), message);

        let mut short = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(
            reference.len() - 1,
        ));
        assert!(matches!(
            message.encode_to(&mut short),
            Err(Error::CborEncode)
        ));
        assert!(short.into_writer().finish().is_err());
    }
}
