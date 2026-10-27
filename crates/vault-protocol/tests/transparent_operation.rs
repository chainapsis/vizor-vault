use vault_protocol::transparent_operation::{
    TRANSPARENT_OPERATION_REQUEST_KIND, TRANSPARENT_OPERATION_RESPONSE_KIND,
};
use vault_protocol::{
    AccountCapabilities, AccountCommitment, AccountExport, AccountPairingEnvelopeV1,
    ActionSignature, Error, MAX_ACTION_SIGNATURES, MAX_PCZT_BYTES, Message, NetworkId,
    OperationEdge, OperationTransaction, PROTOCOL_VERSION, PoolId, RequestDigest, RequestId,
    ReviewHash, SeedFingerprint, SigningResponse, TransparentOperationRequest,
    TransparentOperationResponse,
};

fn pairing(network: NetworkId, account_index: u32) -> AccountPairingEnvelopeV1 {
    let account = AccountExport::new(
        network,
        account_index,
        SeedFingerprint([0x11; 32]),
        "synthetic-orchard-and-p2pkh-ufvk".to_owned(),
        AccountCapabilities(AccountCapabilities::KNOWN_MASK),
    )
    .unwrap();
    AccountPairingEnvelopeV1::new(account).unwrap()
}

fn account(network: NetworkId) -> AccountPairingEnvelopeV1 {
    pairing(network, 0)
}

fn transaction(fill: u8, pczt_len: usize) -> OperationTransaction {
    OperationTransaction::new(RequestId([fill; 32]), vec![fill; pczt_len]).unwrap()
}

fn request(network: NetworkId, count: usize) -> TransparentOperationRequest {
    let account = account(network);
    let transactions = (0..count)
        .map(|index| transaction(0x30 + index as u8, 40))
        .collect();
    TransparentOperationRequest::new(
        RequestId([0x40; 32]),
        network,
        account.base_account.account_commitment,
        account.operation_context_commitment().unwrap(),
        transactions,
        (count == 2).then_some(OperationEdge {
            parent_output_index: 0,
            child_input_index: 0,
        }),
        None,
    )
    .unwrap()
}

fn signing_response(
    request_id: RequestId,
    account_commitment: AccountCommitment,
    fill: u8,
    signature_count: usize,
) -> SigningResponse {
    SigningResponse::new(
        request_id,
        account_commitment,
        RequestDigest([fill; 32]),
        ReviewHash([fill.wrapping_add(1); 32]),
        (0..signature_count)
            .map(|action_index| ActionSignature {
                pool: PoolId::Transparent,
                action_index: action_index as u32,
                signature: [fill; 64],
            })
            .collect(),
    )
    .unwrap()
}

fn response(request: &TransparentOperationRequest) -> TransparentOperationResponse {
    TransparentOperationResponse::new(
        request.operation_id,
        request.account_commitment,
        request.context_commitment,
        request.operation_digest,
        ReviewHash([0x55; 32]),
        request
            .transactions
            .iter()
            .enumerate()
            .map(|(index, item)| {
                signing_response(
                    item.request_id,
                    request.account_commitment,
                    0x60 + index as u8,
                    1,
                )
            })
            .collect(),
    )
    .unwrap()
}

fn encode_known_shape(kind: u8, length: u64) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(length)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(kind)
        .unwrap();
    encoder.into_writer()
}

#[test]
fn account_request_and_response_round_trip_on_both_networks() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let account_message = Message::AccountPairingEnvelopeV1(Box::new(account(network)));
        let account_wire = account_message.encode().unwrap();
        assert_eq!(
            account_wire[2],
            vault_protocol::ACCOUNT_PAIRING_ENVELOPE_KIND
        );
        assert_eq!(Message::decode(&account_wire), Ok(account_message));

        for count in [1, 2] {
            let request = request(network, count);
            let request_message = Message::TransparentOperationRequest(Box::new(request.clone()));
            let request_wire = request_message.encode().unwrap();
            assert_eq!(request_wire[2], TRANSPARENT_OPERATION_REQUEST_KIND);
            assert_eq!(Message::decode(&request_wire), Ok(request_message));

            let response_message =
                Message::TransparentOperationResponse(Box::new(response(&request)));
            let response_wire = response_message.encode().unwrap();
            assert_eq!(response_wire[2], TRANSPARENT_OPERATION_RESPONSE_KIND);
            assert_eq!(Message::decode(&response_wire), Ok(response_message));
        }
    }
}

#[test]
fn same_account_context_is_policy_bound_without_another_account_kind() {
    let original = account(NetworkId::Testnet);
    let expected = original.operation_context_commitment().unwrap();
    let mut future = original.clone();
    future.base_account.capabilities.0 |= 1 << 31;
    assert_eq!(
        future.base_account.account_commitment,
        original.base_account.account_commitment
    );
    let future_context = future.operation_context_commitment().unwrap();
    assert_ne!(future_context, expected);
    let wire = Message::AccountPairingEnvelopeV1(Box::new(future.clone()))
        .encode()
        .unwrap();
    let Message::AccountPairingEnvelopeV1(decoded) = Message::decode(&wire).unwrap() else {
        panic!("pairing");
    };
    assert_eq!(*decoded, future);
    assert_eq!(
        decoded.operation_context_commitment().unwrap(),
        future_context
    );
    assert_eq!(
        Message::AccountPairingEnvelopeV1(decoded).encode().unwrap(),
        wire
    );
    let changed_base = AccountExport::new(
        original.base_account.network,
        original.base_account.account_index,
        original.base_account.seed_fingerprint,
        "synthetic-orchard-and-a-different-p2pkh-ufvk".to_owned(),
        original.base_account.capabilities,
    )
    .unwrap();
    let changed = AccountPairingEnvelopeV1::new(changed_base).unwrap();
    assert_ne!(changed.operation_context_commitment().unwrap(), expected);
    assert_ne!(
        changed.base_account.account_commitment,
        original.base_account.account_commitment
    );
    let wire = Message::AccountPairingEnvelopeV1(Box::new(original.clone()))
        .encode()
        .unwrap();
    assert_eq!(wire[0], 0x83);

    let mut legacy_four_item = wire.clone();
    legacy_four_item[0] = 0x84;
    legacy_four_item.push(0xf6);
    assert_eq!(Message::decode(&legacy_four_item), Err(Error::CborShape));

    let mut legacy_five_item = wire;
    legacy_five_item[0] = 0x85;
    legacy_five_item.push(0xf6);
    legacy_five_item.extend_from_slice(&[0x82, 0x01, 0x58, 0x41]);
    legacy_five_item.extend_from_slice(&[0x22; 65]);
    assert_eq!(Message::decode(&legacy_five_item), Err(Error::CborShape));
    assert_eq!(
        Message::decode(&[0x82, PROTOCOL_VERSION, 14]),
        Err(Error::UnsupportedMessageKind(14))
    );
}

#[test]
fn request_enforces_transaction_shape_identity_and_exact_pczt_budget() {
    let context = account(NetworkId::Testnet);
    let build = |transactions, edge| {
        TransparentOperationRequest::new(
            RequestId([0x40; 32]),
            NetworkId::Testnet,
            context.base_account.account_commitment,
            context.operation_context_commitment().unwrap(),
            transactions,
            edge,
            None,
        )
    };
    let edge = Some(OperationEdge {
        parent_output_index: 0,
        child_input_index: 0,
    });

    assert!(build(vec![], None).is_err());
    assert!(
        build(
            vec![transaction(1, 1), transaction(2, 1), transaction(3, 1)],
            edge,
        )
        .is_err()
    );
    assert!(build(vec![transaction(1, 1)], edge).is_err());
    assert!(build(vec![transaction(1, 1), transaction(2, 1)], None).is_err());
    assert!(
        build(
            vec![transaction(1, 1), transaction(1, 1)],
            Some(OperationEdge {
                parent_output_index: 0,
                child_input_index: 0,
            }),
        )
        .is_err()
    );

    assert!(build(vec![transaction(1, MAX_PCZT_BYTES)], None).is_ok());
    assert!(
        build(
            vec![
                transaction(1, MAX_PCZT_BYTES / 2),
                transaction(2, MAX_PCZT_BYTES - MAX_PCZT_BYTES / 2),
            ],
            Some(OperationEdge {
                parent_output_index: u32::MAX,
                child_input_index: u32::MAX,
            }),
        )
        .is_ok()
    );
    assert!(
        build(
            vec![
                transaction(1, MAX_PCZT_BYTES / 2),
                transaction(2, MAX_PCZT_BYTES - MAX_PCZT_BYTES / 2 + 1),
            ],
            Some(OperationEdge {
                parent_output_index: 0,
                child_input_index: 0,
            }),
        )
        .is_err()
    );
    assert_eq!(
        OperationTransaction::new(RequestId([1; 32]), vec![1; MAX_PCZT_BYTES + 1]),
        Err(Error::PcztTooLarge(MAX_PCZT_BYTES + 1))
    );
}

#[test]
fn request_restricts_optional_tex_source_without_assuming_a_payment_kind() {
    let context = account(NetworkId::Testnet);
    let build = |tex_recipient| {
        TransparentOperationRequest::new(
            RequestId([0x40; 32]),
            NetworkId::Testnet,
            context.base_account.account_commitment,
            context.operation_context_commitment().unwrap(),
            vec![transaction(1, 1)],
            None,
            tex_recipient,
        )
    };

    assert!(build(Some(format!("tex1{}", "q".repeat(124)))).is_ok());
    assert!(build(Some(format!("tex1{}", "q".repeat(125)))).is_err());
    assert!(build(Some("textest1qqqqqqqq".to_owned())).is_ok());
    assert!(build(Some("tmnottex".to_owned())).is_err());
    assert!(build(Some("tex1é".to_owned())).is_err());
}

#[test]
fn request_detects_digest_substitution_and_noncanonical_encoding() {
    let message = Message::TransparentOperationRequest(Box::new(request(NetworkId::Testnet, 1)));
    let mut substituted = message.encode().unwrap();
    *substituted.last_mut().unwrap() ^= 1;
    assert_eq!(
        Message::decode(&substituted),
        Err(Error::InvalidTransparentOperation("request digest"))
    );

    let canonical = message.encode().unwrap();
    // The request network immediately follows the fixed 32-byte operation ID.
    let network_offset = 1 + 1 + 1 + 2 + 32;
    assert_eq!(canonical[network_offset], NetworkId::Testnet as u8);
    let mut noncanonical = canonical.clone();
    noncanonical.insert(network_offset, 0x18);
    assert_eq!(Message::decode(&noncanonical), Err(Error::NonCanonicalCbor));

    let mut trailing = canonical;
    trailing.push(0);
    assert_eq!(Message::decode(&trailing), Err(Error::TrailingCbor));
}

#[test]
fn decoder_rejects_malformed_transaction_shape_and_unbounded_counts() {
    let request = request(NetworkId::Testnet, 1);
    let mut malformed_item = minicbor::Encoder::new(Vec::new());
    malformed_item
        .array(10)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(TRANSPARENT_OPERATION_REQUEST_KIND)
        .unwrap()
        .bytes(request.operation_id.as_bytes())
        .unwrap()
        .u8(request.network as u8)
        .unwrap()
        .bytes(request.account_commitment.as_bytes())
        .unwrap()
        .bytes(&request.context_commitment.0)
        .unwrap()
        .array(1)
        .unwrap()
        .array(3)
        .unwrap()
        .bytes(&[1; 32])
        .unwrap()
        .bytes(&[1])
        .unwrap()
        .u8(0)
        .unwrap()
        .null()
        .unwrap()
        .null()
        .unwrap()
        .bytes(&[1; 32])
        .unwrap();
    assert_eq!(
        Message::decode(&malformed_item.into_writer()),
        Err(Error::CborShape)
    );

    let mut huge_count = minicbor::Encoder::new(Vec::new());
    huge_count
        .array(10)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(TRANSPARENT_OPERATION_REQUEST_KIND)
        .unwrap()
        .bytes(request.operation_id.as_bytes())
        .unwrap()
        .u8(request.network as u8)
        .unwrap()
        .bytes(request.account_commitment.as_bytes())
        .unwrap()
        .bytes(&request.context_commitment.0)
        .unwrap()
        .array(u64::MAX)
        .unwrap();
    assert_eq!(
        Message::decode(&huge_count.into_writer()),
        Err(Error::InvalidTransparentOperation("transaction count"))
    );
}

#[test]
fn response_enforces_complete_identity_and_operation_wide_signature_bound() {
    let request = request(NetworkId::Testnet, 2);
    let first = request.transactions[0].request_id;
    let second = request.transactions[1].request_id;
    let build = |responses| {
        TransparentOperationResponse::new(
            request.operation_id,
            request.account_commitment,
            request.context_commitment,
            request.operation_digest,
            ReviewHash([0x55; 32]),
            responses,
        )
    };

    assert!(
        build(vec![
            signing_response(first, request.account_commitment, 1, 32),
            signing_response(second, request.account_commitment, 2, 32),
        ])
        .is_ok()
    );
    assert!(
        build(vec![
            signing_response(first, request.account_commitment, 1, 33),
            signing_response(second, request.account_commitment, 2, 32),
        ])
        .is_err()
    );
    assert!(
        build(vec![
            signing_response(first, request.account_commitment, 1, 1),
            signing_response(first, request.account_commitment, 2, 1),
        ])
        .is_err()
    );
    assert!(
        build(vec![signing_response(
            first,
            AccountCommitment([0xff; 32]),
            1,
            1,
        )])
        .is_err()
    );
    assert!(build(vec![]).is_err());
}

#[test]
fn response_decoder_rejects_oversized_or_wrong_kind_nested_messages() {
    let request = request(NetworkId::Testnet, 1);
    let encode_outer = |item: &[u8]| {
        let mut encoder = minicbor::Encoder::new(Vec::new());
        encoder
            .array(8)
            .unwrap()
            .u8(PROTOCOL_VERSION)
            .unwrap()
            .u8(TRANSPARENT_OPERATION_RESPONSE_KIND)
            .unwrap()
            .bytes(request.operation_id.as_bytes())
            .unwrap()
            .bytes(request.account_commitment.as_bytes())
            .unwrap()
            .bytes(&request.context_commitment.0)
            .unwrap()
            .bytes(&request.operation_digest.0)
            .unwrap()
            .bytes(&[0x55; 32])
            .unwrap()
            .array(1)
            .unwrap()
            .bytes(item)
            .unwrap();
        encoder.into_writer()
    };

    assert_eq!(
        Message::decode(&encode_outer(&vec![0; 8 * 1024 + 1])),
        Err(Error::InvalidTransparentOperation("item response bytes"))
    );
    let wrong_kind = Message::SigningRequest(
        vault_protocol::SigningRequest::new(
            RequestId([1; 32]),
            NetworkId::Testnet,
            request.account_commitment,
            vec![1],
        )
        .unwrap(),
    )
    .encode()
    .unwrap();
    assert_eq!(
        Message::decode(&encode_outer(&wrong_kind)),
        Err(Error::InvalidTransparentOperation("item response kind"))
    );
}

#[test]
fn response_decoder_bounds_count_before_allocating() {
    let request = request(NetworkId::Testnet, 1);
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(8)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(TRANSPARENT_OPERATION_RESPONSE_KIND)
        .unwrap()
        .bytes(request.operation_id.as_bytes())
        .unwrap()
        .bytes(request.account_commitment.as_bytes())
        .unwrap()
        .bytes(&request.context_commitment.0)
        .unwrap()
        .bytes(&request.operation_digest.0)
        .unwrap()
        .bytes(&[0x55; 32])
        .unwrap()
        .array(u64::MAX)
        .unwrap();
    assert_eq!(
        Message::decode(&encoder.into_writer()),
        Err(Error::InvalidTransparentOperation("response count"))
    );
}

#[test]
fn new_known_kinds_reject_wrong_outer_shapes_and_old_reserved_kinds_stay_unsupported() {
    for (kind, valid_length) in [
        (TRANSPARENT_OPERATION_REQUEST_KIND, 10),
        (TRANSPARENT_OPERATION_RESPONSE_KIND, 8),
    ] {
        assert_eq!(
            Message::decode(&encode_known_shape(kind, valid_length - 1)),
            Err(Error::CborShape)
        );
    }
    for kind in [12, 13, 14] {
        assert_eq!(
            Message::decode(&encode_known_shape(kind, 2)),
            Err(Error::UnsupportedMessageKind(kind))
        );
    }
}

#[test]
fn account_decoder_bounds_embedded_pairing_before_decoding_it() {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(5)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(vault_protocol::ACCOUNT_PAIRING_ENVELOPE_KIND)
        .unwrap()
        .bytes(&vec![0; 2 * 1024 + 1])
        .unwrap()
        .bytes(&[2; 65])
        .unwrap()
        .bytes(&[0; 32])
        .unwrap();
    let encoded = encoder.into_writer();
    assert_eq!(
        Message::decode(&encoded),
        Err(Error::AccountPairingEnvelopeTooLarge(encoded.len()))
    );
}

#[test]
fn transparent_response_uses_the_shared_signature_cap() {
    assert_eq!(MAX_ACTION_SIGNATURES, 64);
}
