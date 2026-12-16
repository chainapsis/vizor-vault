#[path = "support/round_messages.rs"]
mod round_messages;
use std::time::Duration;

use vault_protocol::*;

fn request(fill: u8, pczt_len: usize) -> Message {
    round_messages::round(
        SigningRequest::new(
            RequestId([fill; 32]),
            NetworkId::Testnet,
            AccountCommitment([fill.wrapping_add(1); 32]),
            vec![fill.wrapping_add(2); pczt_len],
        )
        .unwrap(),
    )
}

fn response(request: &SigningRequest) -> SigningResponse {
    SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        ReviewHash([0x77; 32]),
        vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: 0,
            signature: [0x88; 64],
        }],
    )
    .unwrap()
}

fn fountain_fragment(
    family: UrMessageType,
    sequence: u32,
    count: u32,
    message_length: u32,
    checksum: u32,
    data: &[u8],
) -> String {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(5)
        .unwrap()
        .u32(sequence)
        .unwrap()
        .u32(count)
        .unwrap()
        .u32(message_length)
        .unwrap()
        .u32(checksum)
        .unwrap()
        .bytes(data)
        .unwrap();
    let body = ur::bytewords::encode(&encoder.into_writer(), ur::bytewords::Style::Minimal);
    format!("ur:{}/{}-{}/{}", family.as_str(), sequence, count, body)
}

fn receive_all(fragments: impl IntoIterator<Item = String>) -> Message {
    let mut reassembler = UrReassembler::new();
    let mut complete = None;
    for (index, fragment) in fragments.into_iter().enumerate() {
        match reassembler
            .receive(&fragment, Duration::from_secs(index as u64))
            .unwrap()
        {
            ReceiveStatus::Complete(message) => complete = Some(message),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    complete.expect("message must complete")
}

#[test]
fn message_version_precedes_v1_defined_keys_for_every_ur_family() {
    for (kind, new_key) in [
        (UrMessageType::Account, 7),
        (UrMessageType::RoundRequest, 11),
        (UrMessageType::RoundResponse, 11),
    ] {
        for (version, expected) in [(2, Error::CborShape), (1, Error::CborShape)] {
            let body = [0xa2, 1, version, new_key, 0];
            assert_eq!(
                Message::decode_for_ur_type(kind.as_str(), &body),
                Err(expected.clone()),
                "{kind:?} version {version}",
            );
            let fragment = format!(
                "ur:{}/{}",
                kind.as_str(),
                ur::bytewords::encode(&body, ur::bytewords::Style::Minimal),
            );
            assert_eq!(
                UrReassembler::new_for(kind).receive(&fragment, Duration::ZERO),
                Err(expected),
            );
        }
    }
}

#[test]
fn future_version_does_not_use_v1_child_schemas_but_requires_canonical_bounded_cbor() {
    // Removed key 1 is refused before any unsupported body interpretation.
    let future = [0xa3, 1, 2, 9, 0, 11, 0];
    assert_eq!(
        vault_protocol::signing_round::SigningRoundRequest::decode(&future),
        Err(Error::CborShape),
    );
    for (body, expected) in [
        (&[0xa2, 2, 0, 22, 0, 0][..], Error::TrailingCbor),
        (&[0xb8, 2, 2, 0, 22, 0][..], Error::NonCanonicalCbor),
        (&[0xa3, 2, 0, 22, 0, 22, 0][..], Error::NonCanonicalCbor),
        (&[0xa2, 2, 0, 22, 0x9f, 0xff][..], Error::IndefiniteCbor),
        (&[0xa2, 2, 0, 22, 0x98, 65][..], Error::ResourceLimit),
    ] {
        assert_eq!(
            Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), body),
            Err(expected),
        );
    }
}

#[test]
fn canonical_request_preserves_exact_pczt_and_detects_digest_tampering() {
    let message = request(7, 257);
    let encoded = message.encode().unwrap();
    let decoded =
        Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &encoded).unwrap();
    assert_eq!(decoded, message);
    let Message::SigningRoundRequest(decoded) = decoded else {
        panic!("wrong family")
    };
    assert_eq!(decoded.children()[0].request().pczt(), vec![9; 257]);

    let mut tampered = encoded;
    *tampered.last_mut().unwrap() ^= 1;
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &tampered),
        Err(Error::RequestDigestMismatch),
    );
}

#[test]
fn account_export_commitment_is_recomputed_on_decode() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        include_str!("../tests/support/scoped/testnet.txt")
            .trim()
            .to_owned(),
    )
    .unwrap();
    let mut encoded = Message::AccountExport(account).encode().unwrap();
    *encoded.last_mut().unwrap() ^= 1;
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &encoded),
        Err(Error::AccountCommitmentMismatch),
    );
}

#[test]
fn response_rejects_duplicate_actions_and_checks_all_bindings() {
    let Message::SigningRoundRequest(round) = request(5, 100) else {
        unreachable!()
    };
    let request = round.children()[0].request();
    let signature = ActionSignature {
        pool: PoolId::Ironwood,
        action_index: 0,
        signature: [4; 64],
    };
    assert!(matches!(
        SigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.request_digest,
            ReviewHash([8; 32]),
            vec![signature.clone(), signature],
        ),
        Err(Error::DuplicateActionSignature { .. })
    ));

    let response = response(request);
    response
        .verify_binding(request, ReviewHash([0x77; 32]))
        .unwrap();
    assert_eq!(
        response.verify_binding(request, ReviewHash([0x78; 32])),
        Err(Error::ReviewBindingMismatch),
    );
}

#[test]
fn response_binding_checks_the_digest_against_the_current_request() {
    let Message::SigningRoundRequest(round) = request(5, 100) else {
        unreachable!()
    };
    let original = round.children()[0].request();
    let signed = response(original);

    let mut other_network = original.clone();
    other_network.network = NetworkId::Mainnet;
    let mut other_payload = SigningRequest::new(
        original.request_id,
        original.network,
        original.account_commitment,
        vec![8; 100],
    )
    .unwrap();
    assert_eq!(
        signed.verify_binding(&other_payload, signed.review_hash),
        Err(Error::RequestBindingMismatch),
    );
    other_payload.request_digest = original.request_digest;
    for stale in [other_network, other_payload] {
        assert_eq!(
            signed.verify_binding(&stale, signed.review_hash),
            Err(Error::RequestDigestMismatch),
        );
    }
}

#[test]
fn typed_ur_round_trips_single_and_reordered_multi_part_messages() {
    let account = Message::AccountExport(
        AccountExport::new(
            NetworkId::Mainnet,
            0,
            SeedFingerprint([1; 32]),
            include_str!("../tests/support/scoped/mainnet.txt")
                .trim()
                .to_owned(),
        )
        .unwrap(),
    );
    let single = encode_ur_fragments(&account).unwrap();
    assert_eq!(single.len(), 1);
    assert!(single[0].starts_with(&format!("ur:{}/", UrMessageType::Account.as_str())));
    assert_eq!(receive_all(single), account);

    let message = request(11, 3000);
    let mut fragments = encode_ur_fragments(&message).unwrap();
    assert!(fragments.len() > 1);
    fragments.reverse();
    assert_eq!(receive_all(fragments), message);
}

#[test]
fn request_only_receiver_rejects_response_families_before_decode() {
    let request = request(9, 128);
    let response = round_messages::response(
        &request,
        vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: 0,
            signature: [0x88; 64],
        }],
    );
    let fragment = encode_ur_fragments(&response).unwrap().remove(0);
    assert_eq!(
        UrReassembler::new_requests().receive(&fragment, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
}

#[test]
fn duplicate_is_accepted_without_advancing_unique_count() {
    let message = request(12, 3000);
    let fragments = encode_ur_fragments(&message).unwrap();
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&fragments[0], Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete {
            unique_fragments: 1,
            ..
        }
    ));
    assert!(matches!(
        decoder
            .receive(&fragments[0], Duration::from_secs(1))
            .unwrap(),
        ReceiveStatus::Duplicate {
            unique_fragments: 1,
            ..
        }
    ));
}

#[test]
fn mixed_sessions_fail_and_the_receiver_can_restart() {
    let first_message = request(20, 3000);
    let first = encode_ur_fragments(&first_message).unwrap();
    let second = encode_ur_fragments(&request(21, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    decoder.receive(&first[0], Duration::ZERO).unwrap();
    assert_eq!(
        decoder.receive(&second[1], Duration::from_secs(1)),
        Err(Error::MixedSession),
    );

    let mut completed = None;
    for (index, fragment) in first.iter().enumerate() {
        if let ReceiveStatus::Complete(message) = decoder
            .receive(fragment, Duration::from_secs(index as u64 + 2))
            .unwrap()
        {
            completed = Some(message);
        }
    }
    assert_eq!(completed, Some(first_message));
}

#[test]
fn multipart_checksum_mismatch_fails_and_the_receiver_can_restart() {
    let rejected = request(22, 2000);
    let encoded = rejected.encode().unwrap();
    let fragment_length = encoded.len().div_ceil(2);
    let mut padded = encoded.clone();
    padded.resize(fragment_length * 2, 0);
    let checksum = crc::Crc::<u32>::new(&crc::CRC_32_ISO_HDLC).checksum(&encoded) ^ 1;
    let first = fountain_fragment(
        UrMessageType::RoundRequest,
        1,
        2,
        encoded.len() as u32,
        checksum,
        &padded[..fragment_length],
    );
    let second = fountain_fragment(
        UrMessageType::RoundRequest,
        2,
        2,
        encoded.len() as u32,
        checksum,
        &padded[fragment_length..],
    );
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&first, Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
    assert_eq!(
        decoder.receive(&second, Duration::from_secs(1)),
        Err(Error::MixedSession)
    );

    let accepted = request(23, 3000);
    let mut completed = None;
    for (index, fragment) in encode_ur_fragments(&accepted).unwrap().iter().enumerate() {
        if let ReceiveStatus::Complete(message) = decoder
            .receive(fragment, Duration::from_secs(index as u64 + 2))
            .unwrap()
        {
            completed = Some(message);
        }
    }
    assert_eq!(completed, Some(accepted));
}

#[test]
fn cancellation_discards_pending_session() {
    let first = encode_ur_fragments(&request(25, 3000)).unwrap();
    let second_message = request(26, 3000);
    let second = encode_ur_fragments(&second_message).unwrap();
    let mut decoder = UrReassembler::new();
    decoder.receive(&first[0], Duration::ZERO).unwrap();
    decoder.cancel();
    let mut complete = None;
    for (index, fragment) in second.iter().enumerate() {
        if let ReceiveStatus::Complete(message) = decoder
            .receive(fragment, Duration::from_secs(index as u64 + 1))
            .unwrap()
        {
            complete = Some(message);
        }
    }
    assert_eq!(complete, Some(second_message));
}

#[test]
fn same_metadata_cannot_replace_a_primary_fragment() {
    let first = fountain_fragment(UrMessageType::RoundRequest, 1, 2, 2, 7, &[0xaa]);
    let conflicting = fountain_fragment(UrMessageType::RoundRequest, 1, 2, 2, 7, &[0xbb]);
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&first, Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
    assert_eq!(
        decoder.receive(&conflicting, Duration::from_secs(1)),
        Err(Error::MixedSession),
    );
}

#[test]
fn repair_frames_must_agree_on_the_same_source_pieces() {
    let frame =
        |sequence, byte| fountain_fragment(UrMessageType::RoundRequest, sequence, 2, 2, 7, &[byte]);
    // Find both orders of the same two-piece XOR using the receiver's index selection.
    let sequence_for = |indexes: &[usize]| {
        (3..=1024)
            .find(|&sequence| {
                let (_, encoded) = ur::decode(&frame(sequence, 0)).unwrap();
                let part: ur::fountain::Part = minicbor::decode(&encoded).unwrap();
                part.indexes() == indexes
            })
            .unwrap()
    };
    let first = sequence_for(&[0, 1]);
    let reversed = sequence_for(&[1, 0]);
    let mut decoder = UrReassembler::new();
    for (sequence, count) in [(first, 1), (reversed, 2)] {
        assert!(matches!(
            decoder.receive(&frame(sequence, 42), Duration::ZERO),
            Ok(ReceiveStatus::Incomplete { unique_fragments, .. }) if unique_fragments == count
        ));
    }
    assert!(matches!(
        decoder.receive(&frame(first, 42), Duration::ZERO),
        Ok(ReceiveStatus::Duplicate {
            unique_fragments: 2,
            ..
        })
    ));

    for (original, replacement) in [(first, first), (first, reversed), (1, sequence_for(&[0]))] {
        let mut decoder = UrReassembler::new();
        decoder
            .receive(&frame(original, 42), Duration::ZERO)
            .unwrap();
        assert_eq!(
            decoder.receive(&frame(replacement, 43), Duration::ZERO),
            Err(Error::MixedSession)
        );
    }
}

#[test]
fn multipart_headers_and_piece_lengths_are_canonical() {
    let frame = fountain_fragment(UrMessageType::RoundRequest, 1, 3, 7, 7, &[0xaa; 3]);
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&frame, Duration::ZERO),
        Ok(ReceiveStatus::Incomplete { .. })
    ));
    for header in ["+1-3", "+0001-+0003", "1-+3", "01-3", "1-03"] {
        let changed = frame.replace("/1-3/", &format!("/{header}/"));
        assert_eq!(
            UrReassembler::new().receive(&changed, Duration::ZERO),
            Err(Error::InvalidUrFraming)
        );
    }
    assert!(matches!(
        decoder.receive(&frame, Duration::ZERO),
        Ok(ReceiveStatus::Duplicate { .. })
    ));
    for (count, length, bytes) in [(1, 3, 4), (3, 9, 4)] {
        let oversized = fountain_fragment(
            UrMessageType::RoundRequest,
            1,
            count,
            length,
            7,
            &vec![0xaa; bytes],
        );
        assert_eq!(
            UrReassembler::new().receive(&oversized, Duration::ZERO),
            Err(Error::ClaimedMessageLength(length))
        );
    }
}

#[test]
fn framing_limits_are_enforced_for_typed_families() {
    let mut decoder = UrReassembler::new();
    assert_eq!(
        decoder.receive("not-a-ur", Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
    assert_eq!(
        decoder.receive("ur:bytes/deadbeef", Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );

    let over_count = fountain_fragment(
        UrMessageType::RoundRequest,
        1,
        MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS + 1,
        1,
        7,
        &[0],
    );
    assert_eq!(
        decoder.receive(&over_count, Duration::ZERO),
        Err(Error::FragmentCountLimit(
            MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS + 1
        )),
    );

    let oversized = "x".repeat(MAX_UR_FRAGMENT_BYTES + 1);
    assert_eq!(
        decoder.receive(&oversized, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
    assert!(matches!(
        UrFragmentEncoder::new(&request(1, MAX_PCZT_BYTES), 1),
        Err(Error::FragmentCountLimit(value)) if value > MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS
    ));
}

#[test]
fn timeout_and_clock_regression_reset_pending_sessions() {
    let fragments = encode_ur_fragments(&request(40, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    decoder.receive(&fragments[0], Duration::ZERO).unwrap();
    assert_eq!(
        decoder.receive(&fragments[1], SESSION_TIMEOUT),
        Err(Error::SessionTimedOut),
    );

    decoder
        .receive(&fragments[0], Duration::from_secs(10))
        .unwrap();
    assert_eq!(
        decoder.receive(&fragments[1], Duration::from_secs(9)),
        Err(Error::ClockWentBackwards),
    );
}

#[test]
fn untimed_session_keeps_clock_and_ingest_guards() {
    let fragments = encode_ur_fragments(&request(42, 3000)).unwrap();
    let mut decoder = UrReassembler::new_untimed();
    let started = Duration::from_secs(10);
    decoder.receive(&fragments[0], started).unwrap();
    assert!(matches!(
        decoder
            .receive(
                &fragments[0],
                started + SESSION_TIMEOUT + Duration::from_secs(1),
            )
            .unwrap(),
        ReceiveStatus::Duplicate { .. }
    ));
    assert_eq!(
        decoder.receive(&fragments[1], started + SESSION_TIMEOUT),
        Err(Error::ClockWentBackwards),
    );
}

#[test]
fn malformed_bytewords_checksum_is_rejected() {
    let mut fragment = encode_ur_fragments(&request(60, 3000)).unwrap()[0].clone();
    let replacement = if fragment.ends_with('a') { 'b' } else { 'a' };
    fragment.pop();
    fragment.push(replacement);
    assert_eq!(
        UrReassembler::new().receive(&fragment, Duration::ZERO),
        Err(Error::InvalidUrFraming),
    );
}

#[test]
fn validated_original_encoder_preserves_information_and_rejects_family_confusion() {
    use vault_protocol::{AccountExport, SeedFingerprint};
    fn with_information(mut body: Vec<u8>, information_key: u8) -> Vec<u8> {
        assert!(body[0] >= 0xa0 && body[0] < 0xb7);
        body[0] += 1;
        let mut information = minicbor::Encoder::new(Vec::new());
        information
            .u8(information_key)
            .unwrap()
            .str("future non-authority diagnostic")
            .unwrap();
        body.extend(information.into_writer());
        body
    }
    let request = round_messages::round(
        SigningRequest::new(
            RequestId::new([1; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([2; 32]),
            vec![3; 1024],
        )
        .unwrap(),
    );
    let original = with_information(request.encode().unwrap(), 22);
    let decoded = Message::decode_for_ur_type(request.ur_type(), &original).unwrap();
    assert_eq!(decoded, request);
    assert_ne!(decoded.encode().unwrap(), original);
    let mut encoder =
        UrFragmentEncoder::from_encoded_message(UrMessageType::RoundRequest, &original, 128)
            .unwrap();
    assert!(encoder.fragment_count() > 1);
    let mut receiver = ur::Decoder::default();
    for _ in 0..encoder.fragment_count() {
        receiver.receive(&encoder.next_fragment().unwrap()).unwrap();
    }
    assert_eq!(receiver.message().unwrap().unwrap(), original);
    for wrong in UrMessageType::ALL
        .into_iter()
        .filter(|kind| *kind != UrMessageType::RoundRequest)
    {
        assert!(UrFragmentEncoder::from_encoded_message(wrong, &original, 128).is_err());
    }
    let account = Message::AccountExport(
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new([4; 32]),
            include_str!("../tests/support/scoped/testnet.txt")
                .trim()
                .to_owned(),
        )
        .unwrap(),
    );
    // Account field 24 now carries the binding, so an unpaired value fails.
    let orphan = with_information(account.encode().unwrap(), 24);
    assert!(UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &orphan, 32).is_err());
    let account_original = account.encode().unwrap();
    let extra = with_information(account_original.clone(), 25);
    assert!(UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &extra, 32).is_err());
    let mut encoder =
        UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &account_original, 32)
            .unwrap();
    assert_eq!(encoder.fragment_count(), 1);
    let (_, exact) = ur::decode(&encoder.next_fragment().unwrap()).unwrap();
    assert_eq!(exact, account_original);
}
