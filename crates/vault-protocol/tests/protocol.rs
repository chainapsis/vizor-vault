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
            signature: [0x88; 64].into(),
        }],
    )
    .unwrap()
}

#[path = "support/qr_frame.rs"]
mod qr_frame;
use qr_frame::fragment;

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
fn reject_removed_versions_and_text_frames_for_every_family() {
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
            let legacy = format!("ur:{}/deadbeef", kind.as_str());
            assert_eq!(
                UrReassembler::new_for(kind).receive(&legacy, Duration::ZERO),
                Err(Error::UnsupportedRequest)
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
        "uviewtest1synthetic".to_owned(),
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
        signature: [4; 64].into(),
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
fn protobuf_round_trips_single_and_reordered_multi_part_messages() {
    let account = Message::AccountExport(
        AccountExport::new(
            NetworkId::Mainnet,
            0,
            SeedFingerprint([1; 32]),
            "uview1synthetic".to_owned(),
        )
        .unwrap(),
    );
    let single = encode_ur_fragments(&account).unwrap();
    assert_eq!(single.len(), 1);
    assert_eq!(ur_message_type(&single[0]), UrMessageType::Account);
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
            signature: [0x88; 64].into(),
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
            unique_fragments: 2,
            ..
        }
    ));
    assert!(matches!(
        decoder
            .receive(&fragments[0], Duration::from_secs(1))
            .unwrap(),
        ReceiveStatus::Duplicate {
            unique_fragments: 2,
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
    let first = fragment(UrMessageType::RoundRequest, 0, 2, 4, 7, &[1, 2]);
    let second = fragment(UrMessageType::RoundRequest, 1, 2, 4, 7, &[3, 4]);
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
fn same_metadata_cannot_replace_a_source_or_repair_shard() {
    for first in [0, 2] {
        let original = fragment(UrMessageType::RoundRequest, first, 2, 4, 7, &[1, 2]);
        let conflicting = fragment(UrMessageType::RoundRequest, first, 2, 4, 7, &[1, 3]);
        let mut decoder = UrReassembler::new();
        assert!(matches!(
            decoder.receive(&original, Duration::ZERO),
            Ok(ReceiveStatus::Incomplete { .. })
        ));
        assert!(matches!(
            decoder.receive(&original, Duration::ZERO),
            Ok(ReceiveStatus::Duplicate { .. })
        ));
        assert_eq!(
            decoder.receive(&conflicting, Duration::from_secs(1)),
            Err(Error::MixedSession)
        );
    }
}

#[test]
fn different_densities_cannot_disagree_about_an_overlapping_shard() {
    for first in [0, 4] {
        let wide = fragment(UrMessageType::RoundRequest, first, 4, 8, 7, &[1, 2, 3, 4]);
        let narrow = fragment(UrMessageType::RoundRequest, first + 1, 4, 8, 7, &[3, 4]);
        let corrupt = fragment(UrMessageType::RoundRequest, first + 1, 4, 8, 7, &[3, 5]);
        let mut decoder = UrReassembler::new();
        decoder.receive(&wide, Duration::ZERO).unwrap();
        assert!(matches!(
            decoder.receive(&narrow, Duration::ZERO),
            Ok(ReceiveStatus::Duplicate {
                unique_fragments: 2,
                ..
            })
        ));
        assert_eq!(
            decoder.receive(&corrupt, Duration::ZERO),
            Err(Error::MixedSession)
        );
    }
}

#[test]
fn multipart_headers_and_piece_lengths_are_canonical() {
    let valid = fragment(UrMessageType::RoundRequest, 0, 3, 7, 7, &[0xaa; 4]);
    let mut raw = qr_frame_bytes(&valid).unwrap().to_vec();
    raw.truncate(raw.len() - 5);
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&valid, Duration::ZERO),
        Ok(ReceiveStatus::Incomplete { .. })
    ));
    // The length is the first varint after version and kind. Recompute
    // the per-frame CRC to isolate canonical field validation.
    for invalid in [vec![0x87, 0], vec![0x87, 0x80, 0], vec![7, 24, 7]] {
        let mut bytes = raw.clone();
        bytes.splice(5..6, invalid);
        assert_eq!(
            decoder.receive(&qr_frame::sealed(bytes), Duration::ZERO),
            Err(Error::InvalidUrFraming)
        );
    }
    for (first, n) in [(0, 3), (0, 5), (2, 8), (5, 8), (6, 4)] {
        let invalid = fragment(UrMessageType::RoundRequest, first, 3, 7, 7, &vec![0xaa; n]);
        assert_eq!(
            decoder.receive(&invalid, Duration::ZERO),
            Err(Error::InvalidUrFraming)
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

    let over_count = fragment(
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
        UrFragmentEncoder::new(&request(1, MAX_PCZT_BYTES), 2),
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
fn malformed_frame_checksum_is_rejected() {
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
fn closed_protobuf_schema_refuses_unknown_information_and_family_confusion() {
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
    assert!(
        UrFragmentEncoder::from_encoded_message(UrMessageType::RoundRequest, &original, 128)
            .is_err()
    );
    for wrong in UrMessageType::ALL
        .into_iter()
        .filter(|kind| *kind != UrMessageType::RoundRequest)
    {
        assert!(
            UrFragmentEncoder::from_encoded_message(wrong, &request.encode().unwrap(), 128)
                .is_err()
        );
    }
    let account = Message::AccountExport(
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new([4; 32]),
            "uviewtest1synthetic".to_owned(),
        )
        .unwrap(),
    );
    // Account field 24 now carries the binding, so an unpaired value fails.
    let orphan = with_information(account.encode().unwrap(), 24);
    assert!(UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &orphan, 32).is_err());
    let account_original = with_information(account.encode().unwrap(), 25);
    assert!(
        UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &account_original, 32)
            .is_err()
    );
}
