use std::time::Duration;
use vault_protocol::*;

fn request(fill: u8, pczt_len: usize) -> Message {
    Message::SigningRequest(
        SigningRequest::new(
            RequestId([fill; 32]),
            NetworkId::Testnet,
            AccountCommitment([fill.wrapping_add(1); 32]),
            vec![fill.wrapping_add(2); pczt_len],
        )
        .unwrap(),
    )
}

fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut output = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        output.push(DIGITS[(byte >> 4) as usize] as char);
        output.push(DIGITS[(byte & 0x0f) as usize] as char);
    }
    output
}

fn fountain_fragment(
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
    format!("ur:bytes/{sequence}-{count}/{body}")
}

fn noncanonical_fountain_fragment() -> String {
    // [1, 2, 2, 0x12345678, h'aa'], with sequence 1 encoded non-minimally.
    let cbor = vec![
        0x85, 0x18, 0x01, 0x02, 0x02, 0x1a, 0x12, 0x34, 0x56, 0x78, 0x41, 0xaa,
    ];
    let body = ur::bytewords::encode(&cbor, ur::bytewords::Style::Minimal);
    format!("ur:bytes/1-2/{body}")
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
fn canonical_request_preserves_exact_pczt_and_detects_digest_tampering() {
    let message = request(7, 257);
    let encoded = message.encode().unwrap();
    let decoded = Message::decode(&encoded).unwrap();
    assert_eq!(decoded, message);
    let Message::SigningRequest(decoded) = decoded else {
        panic!("wrong kind")
    };
    assert_eq!(decoded.pczt(), vec![9; 257]);

    let mut tampered = encoded;
    *tampered.last_mut().unwrap() ^= 1;
    assert_eq!(
        Message::decode(&tampered),
        Err(Error::RequestDigestMismatch)
    );
}

#[test]
fn request_digest_and_cbor_have_frozen_golden_vectors() {
    let request = SigningRequest::new(
        RequestId([1; 32]),
        NetworkId::Testnet,
        AccountCommitment([2; 32]),
        vec![0xaa, 0xbb],
    )
    .unwrap();
    assert_eq!(
        hex(request.request_digest.as_bytes()),
        "55ba1c6daaf4623cda1b2ba6ea497dc87a94519cbc88b615f508b7ea9a412818"
    );
    assert_eq!(
        hex(&Message::SigningRequest(request).encode().unwrap()),
        concat!(
            "87010258200101010101010101010101010101010101010101010101010101010101010101",
            "0258200202020202020202020202020202020202020202020202020202020202020202",
            "42aabb582055ba1c6daaf4623cda1b2ba6ea497dc87a94519cbc88b615f508b7ea9a412818"
        )
    );
}

#[test]
fn account_export_commitment_is_recomputed_on_decode() {
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        "uviewtest1synthetic".to_owned(),
        AccountCapabilities(1),
    )
    .unwrap();
    let mut encoded = Message::AccountExport(account).encode().unwrap();
    *encoded.last_mut().unwrap() ^= 1;
    assert_eq!(
        Message::decode(&encoded),
        Err(Error::AccountCommitmentMismatch)
    );
}

#[test]
fn shared_and_bundle_capabilities_round_trip_without_changing_account_identity() {
    let legacy = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        "uviewtest1synthetic".to_owned(),
        AccountCapabilities(AccountCapabilities::LEGACY_ORDINARY_MASK),
    )
    .unwrap();
    let shared = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([3; 32]),
        "uviewtest1synthetic".to_owned(),
        // Preserve the existing 0x0f golden vector independently of registry growth.
        AccountCapabilities(
            AccountCapabilities::LEGACY_ORDINARY_MASK
                | AccountCapabilities::SIGN_SHARED_SPEND_V2
                | AccountCapabilities::SIGN_INDEPENDENT_SPEND_BUNDLE_V1,
        ),
    )
    .unwrap();
    assert_eq!(legacy.account_commitment, shared.account_commitment);
    let encoded = Message::AccountExport(shared.clone()).encode().unwrap();
    assert_eq!(
        hex(&encoded),
        concat!(
            "88010102005820",
            "0303030303030303030303030303030303030303030303030303030303030303",
            "737576696577746573743173796e746865746963",
            "0f5820a62c001f2749a03ae6b707ded4b085f53990bccd187d37fead36abec547b90ab"
        )
    );
    assert_eq!(
        Message::decode(&encoded),
        Ok(Message::AccountExport(shared))
    );
    assert_eq!(
        AccountCapabilities::new(AccountCapabilities::KNOWN_MASK),
        Ok(AccountCapabilities(AccountCapabilities::KNOWN_MASK))
    );
    for raw in [AccountCapabilities::KNOWN_MASK | (1 << 31), 1 << 31] {
        let capabilities = AccountCapabilities::new(raw).unwrap();
        assert_eq!(capabilities.0, raw);
        assert_eq!(
            capabilities.known_bits(),
            raw & AccountCapabilities::KNOWN_MASK
        );
        assert_eq!(
            capabilities.supports(AccountCapabilities::LEGACY_ORDINARY_MASK),
            raw != 1 << 31
        );
        assert!(!capabilities.supports(1 << 31));
        let mut future = legacy.clone();
        future.capabilities = capabilities;
        let wire = Message::AccountExport(future.clone()).encode().unwrap();
        assert_eq!(Message::decode(&wire), Ok(Message::AccountExport(future)));
    }
}

#[test]
fn response_rejects_duplicate_actions_and_checks_all_bindings() {
    let Message::SigningRequest(request) = request(5, 100) else {
        unreachable!()
    };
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
            vec![signature.clone(), signature]
        ),
        Err(Error::DuplicateActionSignature { .. })
    ));

    let response = SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        ReviewHash([8; 32]),
        vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: 0,
            signature: [4; 64],
        }],
    )
    .unwrap();
    response
        .verify_binding(&request, ReviewHash([8; 32]))
        .unwrap();
    assert_eq!(
        response.verify_binding(&request, ReviewHash([9; 32])),
        Err(Error::ReviewBindingMismatch)
    );
}

#[test]
fn response_accepts_the_producer_seventeen_signature_shape_with_a_bounded_cap() {
    let Message::SigningRequest(request) = request(6, 100) else {
        unreachable!()
    };
    let signatures = (0..17)
        .map(|action_index| ActionSignature {
            pool: PoolId::Orchard,
            action_index,
            signature: [action_index as u8; 64],
        })
        .collect::<Vec<_>>();
    assert!(
        SigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.request_digest,
            ReviewHash([8; 32]),
            signatures,
        )
        .is_ok()
    );

    let over_budget = (0..=MAX_ACTION_SIGNATURES as u32)
        .map(|action_index| ActionSignature {
            pool: PoolId::Orchard,
            action_index,
            signature: [action_index as u8; 64],
        })
        .collect::<Vec<_>>();
    assert!(
        SigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.request_digest,
            ReviewHash([8; 32]),
            over_budget,
        )
        .is_err()
    );
}

#[test]
fn standard_ur_bytes_round_trips_single_and_reordered_multi_part_messages() {
    let account = Message::AccountExport(
        AccountExport::new(
            NetworkId::Mainnet,
            0,
            SeedFingerprint([1; 32]),
            "uview1synthetic".to_owned(),
            AccountCapabilities(3),
        )
        .unwrap(),
    );
    let single = encode_ur_fragments(&account).unwrap();
    assert_eq!(single.len(), 1);
    assert!(single[0].starts_with("ur:bytes/"));
    let (_, ur_payload) = ur::decode(&single[0]).unwrap();
    let mut outer = minicbor::Decoder::new(&ur_payload);
    assert_eq!(outer.bytes().unwrap(), account.encode().unwrap());
    assert_eq!(outer.position(), ur_payload.len());
    assert_eq!(receive_all(single), account);

    let message = request(11, 3000);
    let mut fragments = encode_ur_fragments(&message).unwrap();
    assert!(fragments.len() > 1);
    fragments.reverse();
    assert_eq!(receive_all(fragments), message);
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
    for (index, fragment) in fragments.iter().enumerate().skip(1) {
        let status = decoder
            .receive(fragment, Duration::from_secs(index as u64 + 1))
            .unwrap();
        if index == fragments.len() - 1 {
            assert_eq!(status, ReceiveStatus::Complete(message.clone()));
        }
    }
}

#[test]
fn incomplete_and_mixed_sessions_do_not_complete() {
    let first = encode_ur_fragments(&request(20, 3000)).unwrap();
    let second = encode_ur_fragments(&request(21, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&first[0], Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
    assert_eq!(
        decoder.receive(&second[1], Duration::from_secs(1)),
        Err(Error::MixedSession)
    );
}

#[test]
fn same_metadata_and_checksum_cannot_replace_a_simple_fragment() {
    let first = fountain_fragment(1, 2, 2, 0x1234_5678, &[0xaa]);
    let conflicting = fountain_fragment(1, 2, 2, 0x1234_5678, &[0xbb]);
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&first, Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
    assert_eq!(
        decoder.receive(&conflicting, Duration::from_secs(1)),
        Err(Error::MixedSession)
    );
}

#[test]
fn any_receive_error_clears_the_pending_session() {
    let first_message = request(22, 3000);
    let first = encode_ur_fragments(&first_message).unwrap();
    let second = encode_ur_fragments(&request(23, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    decoder.receive(&first[0], Duration::ZERO).unwrap();
    assert_eq!(
        decoder.receive(&second[1], Duration::from_secs(1)),
        Err(Error::MixedSession)
    );
    let mut completed = None;
    for (index, fragment) in first.iter().enumerate() {
        let status = decoder
            .receive(fragment, Duration::from_secs(index as u64 + 2))
            .unwrap();
        if let ReceiveStatus::Complete(message) = status {
            completed = Some(message);
        }
    }
    assert_eq!(completed, Some(first_message));
}

#[test]
fn cancellation_discards_pending_session() {
    let first = encode_ur_fragments(&request(25, 3000)).unwrap();
    let second_message = request(26, 3000);
    let second = encode_ur_fragments(&second_message).unwrap();
    let mut decoder = UrReassembler::new();
    decoder.receive(&first[0], Duration::ZERO).unwrap();
    decoder.cancel();
    let mut completed = None;
    for fragment in second {
        if let ReceiveStatus::Complete(message) =
            decoder.receive(&fragment, Duration::from_secs(1)).unwrap()
        {
            completed = Some(message);
        }
    }
    assert_eq!(completed, Some(second_message));
}

#[test]
fn encode_revalidates_publicly_mutable_typed_fields() {
    let Message::SigningRequest(mut request) = request(24, 20) else {
        unreachable!()
    };
    request.request_digest.0[0] ^= 1;
    assert_eq!(
        Message::SigningRequest(request).encode(),
        Err(Error::RequestDigestMismatch)
    );

    let mut account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0; 32]),
        "uviewtest1synthetic".to_owned(),
        AccountCapabilities(3),
    )
    .unwrap();
    account.account_commitment.0[0] ^= 1;
    assert_eq!(
        Message::AccountExport(account).encode(),
        Err(Error::AccountCommitmentMismatch)
    );
}

#[test]
fn rejects_invalid_framing_wrong_type_and_excessive_sequence_before_ur_decode() {
    let fragments = encode_ur_fragments(&request(30, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    assert_eq!(
        decoder.receive("not-a-ur", Duration::ZERO),
        Err(Error::InvalidUrType)
    );
    let wrong_type = fragments[0].replacen("ur:bytes/", "ur:crypto-psbt/", 1);
    assert_eq!(
        decoder.receive(&wrong_type, Duration::from_secs(1)),
        Err(Error::InvalidUrType)
    );

    let rest = fragments[0].strip_prefix("ur:bytes/").unwrap();
    let (_, tail) = rest.split_once('/').unwrap();
    let high = format!("ur:bytes/1025-4/{tail}");
    assert_eq!(
        decoder.receive(&high, Duration::from_secs(2)),
        Err(Error::SequenceNumberLimit(1025))
    );
    assert_eq!(
        decoder.receive(&noncanonical_fountain_fragment(), Duration::from_secs(3)),
        Err(Error::InvalidUrFraming)
    );
}

#[test]
fn rejects_fragment_and_pczt_over_limits() {
    SigningRequest::new(
        RequestId([0; 32]),
        NetworkId::Testnet,
        AccountCommitment([0; 32]),
        vec![0; MAX_PCZT_BYTES],
    )
    .unwrap();
    assert!(matches!(
        SigningRequest::new(
            RequestId([0; 32]),
            NetworkId::Testnet,
            AccountCommitment([0; 32]),
            vec![0; MAX_PCZT_BYTES + 1]
        ),
        Err(Error::PcztTooLarge(_))
    ));
    let mut decoder = UrReassembler::new();
    let oversized = "x".repeat(MAX_UR_FRAGMENT_BYTES + 1);
    assert_eq!(
        decoder.receive(&oversized, Duration::ZERO),
        Err(Error::UrFragmentTooLarge(MAX_UR_FRAGMENT_BYTES + 1))
    );
    assert!(matches!(
        UrFragmentEncoder::new(&request(1, MAX_PCZT_BYTES), 1),
        Err(Error::FragmentCountLimit(value)) if value > MAX_FRAGMENT_COUNT
    ));
}

#[test]
fn fountain_metadata_limits_accept_max_and_reject_max_plus_one() {
    let max_count = fountain_fragment(1, MAX_FRAGMENT_COUNT, MAX_FRAGMENT_COUNT, 7, &[0]);
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&max_count, Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));

    let over_count = fountain_fragment(1, MAX_FRAGMENT_COUNT + 1, 1, 7, &[0]);
    assert!(matches!(
        decoder.receive(&over_count, Duration::from_secs(1)),
        Err(Error::FragmentCountLimit(value)) if value == MAX_FRAGMENT_COUNT + 1
    ));

    let max_data = fountain_fragment(1, 1, 1, 8, &vec![0; MAX_FRAGMENT_DATA_BYTES]);
    let mut decoder = UrReassembler::new();
    assert!(matches!(
        decoder.receive(&max_data, Duration::ZERO),
        Err(Error::InvalidUrBytesCbor)
    ));
    let over_data = fountain_fragment(1, 1, 1, 8, &vec![0; MAX_FRAGMENT_DATA_BYTES + 1]);
    assert!(matches!(
        decoder.receive(&over_data, Duration::from_secs(1)),
        Err(Error::FragmentDataLimit(value)) if value == MAX_FRAGMENT_DATA_BYTES + 1
    ));
}

#[test]
fn timeout_resets_pending_session_and_requires_retry() {
    let fragments = encode_ur_fragments(&request(40, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    decoder.receive(&fragments[0], Duration::ZERO).unwrap();
    assert_eq!(
        decoder.receive(&fragments[1], SESSION_TIMEOUT),
        Err(Error::SessionTimedOut)
    );
    assert!(matches!(
        decoder.receive(&fragments[1], SESSION_TIMEOUT).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
}

#[test]
fn monotonic_time_regression_is_rejected_and_clears_session() {
    let fragments = encode_ur_fragments(&request(41, 3000)).unwrap();
    let mut decoder = UrReassembler::new();
    decoder
        .receive(&fragments[0], Duration::from_secs(10))
        .unwrap();
    assert_eq!(
        decoder.receive(&fragments[1], Duration::from_secs(9)),
        Err(Error::ClockWentBackwards)
    );
    assert!(matches!(
        decoder
            .receive(&fragments[0], Duration::from_secs(9))
            .unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
}

#[test]
fn untimed_session_ignores_timeout_but_rejects_later_clock_regression() {
    let fragments = encode_ur_fragments(&request(42, 3000)).unwrap();
    let mut decoder = UrReassembler::new_untimed();
    let started = Duration::from_secs(10);
    decoder.receive(&fragments[0], started).unwrap();
    assert!(matches!(
        decoder
            .receive(
                &fragments[0],
                started + SESSION_TIMEOUT + Duration::from_secs(1)
            )
            .unwrap(),
        ReceiveStatus::Duplicate { .. }
    ));
    assert_eq!(
        decoder.receive(&fragments[1], started + SESSION_TIMEOUT),
        Err(Error::ClockWentBackwards)
    );
}

#[test]
fn untimed_session_keeps_fragment_and_attempt_limits() {
    let mut decoder = UrReassembler::new_untimed();
    let oversized = "x".repeat(MAX_UR_FRAGMENT_BYTES + 1);
    assert_eq!(
        decoder.receive(&oversized, Duration::from_secs(1)),
        Err(Error::UrFragmentTooLarge(MAX_UR_FRAGMENT_BYTES + 1))
    );

    let fragment = UrFragmentEncoder::new(&request(43, 1), 2)
        .unwrap()
        .next_fragment()
        .unwrap();
    for attempt in 0..MAX_INGEST_ATTEMPTS {
        assert!(
            decoder
                .receive(
                    &fragment,
                    SESSION_TIMEOUT + Duration::from_secs(attempt as u64 + 2),
                )
                .is_ok(),
            "attempt {attempt}"
        );
    }
    assert_eq!(
        decoder.receive(
            &fragment,
            SESSION_TIMEOUT + Duration::from_secs(MAX_INGEST_ATTEMPTS as u64 + 2),
        ),
        Err(Error::IngestAttemptLimit)
    );
}

#[test]
fn repeated_duplicates_are_bounded_by_ingest_count() {
    let fragment = UrFragmentEncoder::new(&request(50, 1), 2)
        .unwrap()
        .next_fragment()
        .unwrap();
    assert!(fragment.len() * MAX_INGEST_ATTEMPTS < MAX_CUMULATIVE_UR_BYTES);
    let mut decoder = UrReassembler::new();
    for attempt in 0..MAX_INGEST_ATTEMPTS {
        let result = decoder.receive(&fragment, Duration::from_secs(1));
        assert!(result.is_ok(), "attempt {attempt}");
    }
    assert_eq!(
        decoder.receive(&fragment, Duration::from_secs(1)),
        Err(Error::IngestAttemptLimit)
    );
}

#[test]
fn repeated_valid_duplicates_are_bounded_by_cumulative_bytes() {
    let fragment = UrFragmentEncoder::new(&request(51, MAX_PCZT_BYTES), MAX_FRAGMENT_DATA_BYTES)
        .unwrap()
        .next_fragment()
        .unwrap();
    let mut decoder = UrReassembler::new();
    let accepted = MAX_CUMULATIVE_UR_BYTES / fragment.len();
    assert!(accepted < MAX_INGEST_ATTEMPTS);
    for _ in 0..accepted {
        decoder.receive(&fragment, Duration::ZERO).unwrap();
    }
    assert_eq!(
        decoder.receive(&fragment, Duration::ZERO),
        Err(Error::CumulativeByteLimit)
    );
}

#[test]
fn malformed_bytewords_checksum_is_rejected() {
    let mut fragment = encode_ur_fragments(&request(60, 3000)).unwrap()[0].clone();
    let replacement = if fragment.ends_with('a') { 'b' } else { 'a' };
    fragment.pop();
    fragment.push(replacement);
    let mut decoder = UrReassembler::new();
    assert_eq!(
        decoder.receive(&fragment, Duration::ZERO),
        Err(Error::InvalidUrFraming)
    );
}

#[test]
fn completed_envelope_size_has_a_distinct_resource_error_and_resets() {
    fn raw_frames(envelope: &[u8], trailing: bool) -> Vec<String> {
        let mut wrapper = minicbor::Encoder::new(Vec::new());
        wrapper.bytes(envelope).unwrap();
        let mut payload = wrapper.into_writer();
        if trailing {
            payload.push(0);
        }
        let mut encoder = ur::Encoder::new(&payload, 1024, UR_TYPE).unwrap();
        (0..encoder.fragment_count())
            .map(|_| encoder.next_part().unwrap())
            .collect()
    }
    let mut receiver = UrReassembler::new();
    for (size, trailing, expected) in [
        (
            MAX_ENVELOPE_BYTES,
            false,
            Error::UnsupportedMessageKind(255),
        ),
        (
            MAX_ENVELOPE_BYTES + 1,
            false,
            Error::EnvelopeTooLarge(MAX_ENVELOPE_BYTES + 1),
        ),
        (MAX_ENVELOPE_BYTES, true, Error::InvalidUrBytesCbor),
        (MAX_ENVELOPE_BYTES + 1, true, Error::InvalidUrBytesCbor),
    ] {
        let mut envelope = vec![0; size];
        envelope[..4].copy_from_slice(&[0x82, 1, 0x18, 255]);
        let frames = raw_frames(&envelope, trailing);
        assert!(frames.len() <= MAX_FRAGMENT_COUNT as usize);
        for frame in &frames[..frames.len() - 1] {
            assert!(matches!(
                receiver.receive(frame, Duration::ZERO),
                Ok(ReceiveStatus::Incomplete { .. })
            ));
        }
        assert_eq!(
            receiver.receive(frames.last().unwrap(), Duration::ZERO),
            Err(expected)
        );
        let recovery = request(91, 1000);
        let mut complete = None;
        for frame in encode_ur_fragments(&recovery).unwrap() {
            complete = Some(receiver.receive(&frame, Duration::ZERO).unwrap());
        }
        assert_eq!(complete, Some(ReceiveStatus::Complete(recovery)));
    }
}

#[test]
fn one_time_capability_is_inclusive_and_keeps_unknown_wire_bits() {
    let feature = AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
    assert_eq!(feature, 0x10);
    let required = AccountCapabilities::LEGACY_ORDINARY_MASK
        | AccountCapabilities::SIGN_SHARED_SPEND_V2
        | feature;
    for raw in [
        required,
        required | AccountCapabilities::SIGN_INDEPENDENT_SPEND_BUNDLE_V1,
        required | (1 << 31),
    ] {
        let caps = AccountCapabilities::new(raw).unwrap();
        assert!(caps.supports(required));
        assert_eq!(caps.0, raw);
        assert_eq!(caps.known_bits(), raw & AccountCapabilities::KNOWN_MASK);
        assert!(!caps.supports(1 << 31));
    }
    assert!(
        !AccountCapabilities::new(required & !feature)
            .unwrap()
            .supports(feature)
    );
    assert!(!AccountCapabilities::new(1 << 31).unwrap().supports(feature));
}
