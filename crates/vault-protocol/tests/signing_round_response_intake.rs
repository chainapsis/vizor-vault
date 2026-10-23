use std::{fs, path::PathBuf, time::Duration};

use vault_protocol::{
    ActionSignature, DEFAULT_FRAGMENT_DATA_BYTES, Error, MAX_CUMULATIVE_UR_BYTES,
    MAX_FRAGMENT_COUNT, MAX_FRAGMENT_DATA_BYTES, MAX_INGEST_ATTEMPTS, MAX_SEQUENCE_NUMBER,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, MAX_UR_FRAGMENT_BYTES, MAX_UR_PAYLOAD_BYTES, Message,
    PoolId, RequestDigest, RequestId, SESSION_TIMEOUT, SigningResponse, UrFragmentEncoder,
    UrReassembler,
    signing_round::{
        SigningRoundRequest, SigningRoundResponse, SigningRoundResponseReassembler,
        SigningRoundResponseReceiveStatus,
    },
};

const CASES: &[(&str, usize)] = &[
    ("mainnet/base-ordinary-ironwood", 1),
    ("mainnet/base-independent-two-round", 2),
    ("mainnet/base-owned-transparent-two-round", 2),
    ("mainnet/nfkd-hidden-owned-transparent-two-round", 2),
    ("testnet/base-ordinary-ironwood", 1),
    ("testnet/base-independent-two-round", 2),
    ("testnet/base-owned-transparent-two-round", 2),
    ("testnet/nfkd-hidden-owned-transparent-two-round", 2),
];

fn fixture_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../vault-core/tests/fixtures/signing-round-v1")
}

fn fixture_rounds() -> Vec<(SigningRoundRequest, SigningRoundResponse)> {
    let mut rounds = Vec::new();
    for (case, round_count) in CASES {
        for round in 0..*round_count {
            let root = fixture_root().join(case).join("rounds");
            let request = fs::read(root.join(format!("{round:03}-request.cbor"))).unwrap();
            let response = fs::read(root.join(format!("{round:03}-response.cbor"))).unwrap();
            rounds.push((
                SigningRoundRequest::decode(&request).unwrap(),
                SigningRoundResponse::decode(&response).unwrap(),
            ));
        }
    }
    assert_eq!(rounds.len(), 14);
    rounds
}

fn fragments(response: &SigningRoundResponse, fragment_bytes: usize) -> Vec<String> {
    let mut encoder =
        UrFragmentEncoder::for_signing_round_response(response, fragment_bytes).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn raw_fragments(envelope: &[u8], fragment_bytes: usize) -> Vec<String> {
    let mut wrapper = minicbor::Encoder::new(Vec::new());
    wrapper.bytes(envelope).unwrap();
    let wrapper = wrapper.into_writer();
    if wrapper.len() <= fragment_bytes {
        return vec![outer_fragment(&wrapper)];
    }
    let mut encoder = ur::Encoder::new(&wrapper, fragment_bytes, vault_protocol::UR_TYPE).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_part().unwrap())
        .collect()
}

fn reassemble(
    reassembler: &mut SigningRoundResponseReassembler,
    fragments: &[String],
    start_ms: u64,
) -> SigningRoundResponse {
    let mut completed = None;
    for (index, fragment) in fragments.iter().enumerate() {
        match reassembler
            .receive(
                fragment,
                Duration::from_millis(start_ms + u64::try_from(index).unwrap()),
            )
            .unwrap()
        {
            SigningRoundResponseReceiveStatus::Pending { .. } => {}
            SigningRoundResponseReceiveStatus::Duplicate { .. } => {
                panic!("primary cycle contains a duplicate")
            }
            SigningRoundResponseReceiveStatus::Complete(response) => {
                assert_eq!(index + 1, fragments.len(), "completion must be final");
                assert!(completed.replace(*response).is_none(), "completion once");
            }
        }
    }
    completed.expect("primary cycle completes")
}

fn reassemble_error(
    reassembler: &mut SigningRoundResponseReassembler,
    fragments: &[String],
    expected: Error,
) {
    for (index, fragment) in fragments.iter().enumerate() {
        let result = reassembler.receive(fragment, Duration::from_millis(index as u64));
        if index + 1 == fragments.len() {
            assert_eq!(result, Err(expected.clone()));
        } else {
            assert!(matches!(
                result,
                Ok(SigningRoundResponseReceiveStatus::Pending { .. })
                    | Ok(SigningRoundResponseReceiveStatus::Duplicate { .. })
            ));
        }
    }
}

fn single_fragment(envelope: &[u8]) -> String {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder.bytes(envelope).unwrap();
    ur::encode(&encoder.into_writer(), vault_protocol::UR_TYPE)
}

fn outer_fragment(payload: &[u8]) -> String {
    ur::encode(payload, vault_protocol::UR_TYPE)
}

fn canonical_outer_with_inner_len(inner_len: usize) -> String {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder.bytes(&vec![0; inner_len]).unwrap();
    outer_fragment(&encoder.into_writer())
}

fn encode_response_with_children(
    template: &SigningRoundResponse,
    children: &[(u32, Vec<u8>)],
) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(11)
        .unwrap()
        .u8(1)
        .unwrap()
        .u8(3)
        .unwrap()
        .bytes(template.operation_id().as_bytes())
        .unwrap()
        .u8(template.network() as u8)
        .unwrap()
        .bytes(template.account_commitment().as_bytes())
        .unwrap()
        .bytes(template.manifest_digest().as_bytes())
        .unwrap()
        .u32(template.round_index())
        .unwrap()
        .bytes(template.round_digest().as_bytes())
        .unwrap()
        .bytes(template.aggregate_review_hash().as_bytes())
        .unwrap()
        .bytes(template.accepted_prefix_digest().as_bytes())
        .unwrap()
        .array(children.len() as u64)
        .unwrap();
    for (ordinal, child) in children {
        encoder
            .array(2)
            .unwrap()
            .u32(*ordinal)
            .unwrap()
            .bytes(child)
            .unwrap();
    }
    encoder.into_writer()
}

fn multipart_fragment(
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    checksum: u32,
    part_data: &[u8],
) -> String {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(5)
        .unwrap()
        .u32(sequence)
        .unwrap()
        .u32(sequence_count)
        .unwrap()
        .u32(message_length)
        .unwrap()
        .u32(checksum)
        .unwrap()
        .bytes(part_data)
        .unwrap();
    let encoded = ur::encode(&encoder.into_writer(), vault_protocol::UR_TYPE);
    let payload = encoded.strip_prefix("ur:bytes/").unwrap();
    format!("ur:bytes/{sequence}-{sequence_count}/{payload}")
}

#[test]
fn closed_responses_reassemble_all_frozen_rounds_and_reuse() {
    let mut reassembler = SigningRoundResponseReassembler::new();
    for (_, response) in fixture_rounds() {
        let expected = response.encode().unwrap();
        assert_eq!(response.encode_sensitive().unwrap().as_slice(), expected);
        let single = fragments(&response, MAX_FRAGMENT_DATA_BYTES);
        assert_eq!(single.len(), 1);
        let decoded = reassemble(&mut reassembler, &single, 0);
        assert_eq!(decoded.encode_sensitive().unwrap().as_slice(), expected);

        let primary = fragments(&response, DEFAULT_FRAGMENT_DATA_BYTES);
        let decoded = reassemble(&mut reassembler, &primary, 0);
        assert_eq!(decoded.encode_sensitive().unwrap().as_slice(), expected);

        let multipart = fragments(&response, 128);
        assert!(multipart.len() > 1);
        let (unique_fragments, expected_fragments) =
            match reassembler.receive(&multipart[0], Duration::ZERO).unwrap() {
                SigningRoundResponseReceiveStatus::Pending {
                    unique_fragments,
                    expected_fragments,
                } => (unique_fragments, expected_fragments),
                status => panic!("unexpected first-fragment status: {status:?}"),
            };
        assert_eq!(unique_fragments, 1);
        assert_eq!(expected_fragments as usize, multipart.len());
        assert_eq!(
            reassembler
                .receive(&multipart[0], Duration::from_millis(1))
                .unwrap(),
            SigningRoundResponseReceiveStatus::Duplicate {
                unique_fragments,
                expected_fragments,
            }
        );
        let decoded = reassemble(&mut reassembler, &multipart[1..], 2);
        assert_eq!(decoded.encode_sensitive().unwrap().as_slice(), expected);

        let mut reversed = multipart.clone();
        reversed.reverse();
        let decoded = reassemble(&mut reassembler, &reversed, 0);
        assert_eq!(decoded.encode_sensitive().unwrap().as_slice(), expected);
    }
}

#[test]
fn response_intake_is_closed_from_global_and_other_typed_codecs() {
    for (request, response) in fixture_rounds() {
        let request_bytes = request.encode().unwrap();
        let response_bytes = response.encode().unwrap();
        assert!(Message::decode(&request_bytes).is_err());
        assert!(Message::decode(&response_bytes).is_err());
        assert!(
            UrReassembler::new()
                .receive(&single_fragment(&request_bytes), Duration::ZERO)
                .is_err()
        );
        assert!(
            UrReassembler::new()
                .receive(&single_fragment(&response_bytes), Duration::ZERO)
                .is_err()
        );
        assert!(
            SigningRoundResponseReassembler::new()
                .receive(&single_fragment(&request_bytes), Duration::ZERO)
                .is_err()
        );
        let legacy = Message::SigningResponse(response.children()[0].response().clone());
        let legacy_bytes = legacy.encode().unwrap();
        assert_eq!(Message::decode(&legacy_bytes).unwrap(), legacy);
        assert!(
            SigningRoundResponseReassembler::new()
                .receive(&single_fragment(&legacy_bytes), Duration::ZERO)
                .is_err()
        );
    }
}

#[test]
fn malformed_wrong_kind_and_mixed_response_sessions_reset() {
    let rounds = fixture_rounds();
    let valid = fragments(&rounds[0].1, 128);
    let mut wrong_kind = rounds[0].1.encode().unwrap();
    assert_eq!(&wrong_kind[..3], &[0x8b, 1, 3]);
    wrong_kind[2] = 2;
    let mut reassembler = SigningRoundResponseReassembler::new();
    assert_eq!(
        reassembler.receive(&single_fragment(&wrong_kind), Duration::ZERO),
        Err(Error::UnsupportedMessageKind(2))
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        rounds[0].1.encode().unwrap()
    );

    let mut wrong_version = rounds[0].1.encode().unwrap();
    wrong_version[1] = 2;
    assert_eq!(
        reassembler.receive(&single_fragment(&wrong_version), Duration::ZERO),
        Err(Error::UnsupportedVersion(2))
    );

    let canonical = rounds[0].1.encode().unwrap();
    let mut nonminimal = Vec::with_capacity(canonical.len() + 1);
    nonminimal.extend_from_slice(&[0x98, 0x0b]);
    nonminimal.extend_from_slice(&canonical[1..]);
    assert_eq!(
        reassembler.receive(&single_fragment(&nonminimal), Duration::ZERO),
        Err(Error::NonCanonicalCbor)
    );

    for malformed in [
        vec![0x81],
        {
            let mut bytes = rounds[0].1.encode().unwrap();
            bytes.push(0);
            bytes
        },
        {
            let mut bytes = rounds[0].1.encode().unwrap();
            bytes[0] = 0x9f;
            bytes
        },
    ] {
        assert!(
            reassembler
                .receive(&single_fragment(&malformed), Duration::ZERO)
                .is_err()
        );
        assert_eq!(
            reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
            rounds[0].1.encode().unwrap()
        );
    }

    let other = fragments(&rounds[1].1, 128);
    assert!(matches!(
        reassembler.receive(&valid[0], Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending { .. }
    ));
    assert_eq!(
        reassembler.receive(&other[0], Duration::from_millis(1)),
        Err(Error::MixedSession)
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        rounds[0].1.encode().unwrap()
    );
}

#[test]
fn outer_ur_bytes_cbor_and_response_shape_errors_reset_for_fresh_reuse() {
    let response = fixture_rounds().remove(0).1;
    let response_bytes = response.encode().unwrap();
    let valid = fragments(&response, 128);
    let mut reassembler = SigningRoundResponseReassembler::new();

    let length = u32::try_from(response_bytes.len()).unwrap();
    let mut nonminimal_outer = vec![0x5a];
    nonminimal_outer.extend_from_slice(&length.to_be_bytes());
    nonminimal_outer.extend_from_slice(&response_bytes);
    assert_eq!(
        reassembler.receive(&outer_fragment(&nonminimal_outer), Duration::ZERO),
        Err(Error::NonCanonicalCbor)
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response_bytes
    );

    let mut indefinite_outer = vec![0x5f, 0x59];
    indefinite_outer.extend_from_slice(&(length as u16).to_be_bytes());
    indefinite_outer.extend_from_slice(&response_bytes);
    indefinite_outer.push(0xff);
    assert_eq!(
        reassembler.receive(&outer_fragment(&indefinite_outer), Duration::ZERO),
        Err(Error::InvalidUrBytesCbor)
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response_bytes
    );

    let mut trailing_outer = minicbor::Encoder::new(Vec::new());
    trailing_outer
        .bytes(&response_bytes)
        .unwrap()
        .u8(0)
        .unwrap();
    assert_eq!(
        reassembler.receive(
            &outer_fragment(&trailing_outer.into_writer()),
            Duration::ZERO,
        ),
        Err(Error::InvalidUrBytesCbor)
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response_bytes
    );

    let child = response.children()[0].response();
    let child_bytes = Message::SigningResponse(child.clone()).encode().unwrap();
    let first = response.children()[0].global_ordinal();
    let out_of_order = encode_response_with_children(
        &response,
        &[(first, child_bytes.clone()), (first, child_bytes.clone())],
    );
    reassemble_error(
        &mut reassembler,
        &raw_fragments(&out_of_order, 256),
        Error::InvalidSigningRound("child order"),
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response_bytes
    );

    let duplicate_child = encode_response_with_children(
        &response,
        &[
            (first, child_bytes.clone()),
            (first.checked_add(1).unwrap(), child_bytes),
        ],
    );
    reassemble_error(
        &mut reassembler,
        &raw_fragments(&duplicate_child, 256),
        Error::InvalidSigningRound("duplicate child response"),
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response_bytes
    );

    let signatures = |count: usize, start: u32| {
        (0..count)
            .map(|offset| ActionSignature {
                pool: PoolId::Transparent,
                action_index: start + u32::try_from(offset).unwrap(),
                signature: [u8::try_from(offset).unwrap(); 64],
            })
            .collect::<Vec<_>>()
    };
    let first_count = MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES / 2 + 1;
    let second_count = MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES - first_count + 1;
    let first_response = SigningResponse::new(
        child.request_id,
        child.account_commitment,
        child.request_digest,
        child.review_hash,
        signatures(first_count, 0),
    )
    .unwrap();
    let mut second_request_id = *child.request_id.as_bytes();
    second_request_id[0] ^= 1;
    let mut second_request_digest = *child.request_digest.as_bytes();
    second_request_digest[0] ^= 1;
    let second_response = SigningResponse::new(
        RequestId::new(second_request_id),
        child.account_commitment,
        RequestDigest::new(second_request_digest),
        child.review_hash,
        signatures(second_count, 0),
    )
    .unwrap();
    assert_ne!(first_response.request_id, second_response.request_id);
    assert_ne!(
        first_response.request_digest,
        second_response.request_digest
    );
    let first_child = Message::SigningResponse(first_response).encode().unwrap();
    let second_child = Message::SigningResponse(second_response).encode().unwrap();
    let excessive = encode_response_with_children(
        &response,
        &[
            (first, first_child),
            (first.checked_add(1).unwrap(), second_child),
        ],
    );
    reassemble_error(
        &mut reassembler,
        &raw_fragments(&excessive, 512),
        Error::ActionSignatureCount(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES + 1),
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response_bytes
    );
}

#[test]
fn response_fragment_metadata_and_framing_conflicts_fail_closed() {
    let response = fixture_rounds().remove(0).1;
    let valid = fragments(&response, 128);
    let mut reassembler = SigningRoundResponseReassembler::new();

    let first = multipart_fragment(1, 2, 2, 7, &[1]);
    assert!(matches!(
        reassembler.receive(&first, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending {
            unique_fragments: 1,
            expected_fragments: 2
        }
    ));
    let conflicting_checksum = multipart_fragment(2, 2, 2, 8, &[2]);
    assert_eq!(
        reassembler.receive(&conflicting_checksum, Duration::from_millis(1)),
        Err(Error::MixedSession)
    );

    assert!(matches!(
        reassembler.receive(&first, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending { .. }
    ));
    let conflicting_primary = multipart_fragment(1, 2, 2, 7, &[9]);
    assert_eq!(
        reassembler.receive(&conflicting_primary, Duration::from_millis(1)),
        Err(Error::MixedSession)
    );

    let invalid_type = first.replacen("ur:bytes/", "ur:crypto-signature/", 1);
    assert_eq!(
        reassembler.receive(&invalid_type, Duration::ZERO),
        Err(Error::InvalidUrType)
    );
    let noncanonical_sequence = first.replacen("ur:bytes/1-2/", "ur:bytes/01-2/", 1);
    assert_eq!(
        reassembler.receive(&noncanonical_sequence, Duration::ZERO),
        Err(Error::InvalidUrFraming)
    );
    let mismatched_header = first.replacen("ur:bytes/1-2/", "ur:bytes/2-2/", 1);
    assert_eq!(
        reassembler.receive(&mismatched_header, Duration::ZERO),
        Err(Error::InvalidUrFraming)
    );
    assert_eq!(
        reassemble(&mut reassembler, &valid, 0).encode().unwrap(),
        response.encode().unwrap()
    );
}

#[test]
fn response_transport_limits_time_cancel_and_reset_match_the_shared_machine() {
    let response = fixture_rounds().remove(0).1;
    let response_fragments = fragments(&response, 32);
    let first = &response_fragments[0];
    let expected = response.encode().unwrap();
    let mut reassembler = SigningRoundResponseReassembler::new();

    let largest_reachable_fragment = canonical_outer_with_inner_len(2036);
    assert_eq!(largest_reachable_fragment.len(), MAX_UR_FRAGMENT_BYTES - 1);
    assert_eq!(largest_reachable_fragment.len() % 2, 1);
    assert_eq!(
        reassembler.receive(&largest_reachable_fragment, Duration::ZERO),
        Err(Error::CborDecode)
    );
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );

    let first_rejected_fragment = canonical_outer_with_inner_len(2037);
    assert_eq!(first_rejected_fragment.len(), MAX_UR_FRAGMENT_BYTES + 1);
    assert_eq!(first_rejected_fragment.len() % 2, 1);
    assert_eq!(
        reassembler.receive(&first_rejected_fragment, Duration::ZERO),
        Err(Error::UrFragmentTooLarge(MAX_UR_FRAGMENT_BYTES + 1))
    );
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );

    assert!(matches!(
        reassembler.receive(first, Duration::from_secs(4)).unwrap(),
        SigningRoundResponseReceiveStatus::Pending { .. }
    ));
    assert_eq!(
        reassembler.receive(first, Duration::from_secs(3)),
        Err(Error::ClockWentBackwards)
    );
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );

    assert!(matches!(
        reassembler.receive(first, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending { .. }
    ));
    assert!(matches!(
        reassembler
            .receive(first, SESSION_TIMEOUT - Duration::from_millis(1))
            .unwrap(),
        SigningRoundResponseReceiveStatus::Duplicate { .. }
    ));
    assert_eq!(
        reassembler.receive(first, SESSION_TIMEOUT),
        Err(Error::SessionTimedOut)
    );
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );

    assert!(matches!(
        reassembler.receive(first, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending { .. }
    ));
    reassembler.cancel();
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );
    assert!(matches!(
        reassembler.receive(first, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending { .. }
    ));
    reassembler.reset();
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );

    for attempt in 0..MAX_INGEST_ATTEMPTS {
        let status = reassembler
            .receive(first, Duration::from_millis(attempt as u64))
            .unwrap();
        assert!(matches!(
            status,
            SigningRoundResponseReceiveStatus::Pending { .. }
                | SigningRoundResponseReceiveStatus::Duplicate { .. }
        ));
    }
    assert_eq!(
        reassembler.receive(first, Duration::from_secs(1)),
        Err(Error::IngestAttemptLimit)
    );

    let empty = multipart_fragment(1, 1, 1, 0, &[]);
    assert_eq!(
        reassembler.receive(&empty, Duration::ZERO),
        Err(Error::FragmentDataLimit(0))
    );

    let max_part = multipart_fragment(1, 2, 3072, 0, &vec![0; MAX_FRAGMENT_DATA_BYTES]);
    assert!(max_part.len() < MAX_UR_FRAGMENT_BYTES);
    assert_eq!(
        reassembler.receive(&max_part, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending {
            unique_fragments: 1,
            expected_fragments: 2,
        }
    );
    reassembler.cancel();
    let excessive_part = multipart_fragment(1, 2, 3074, 0, &vec![0; 1537]);
    assert_eq!(
        reassembler.receive(&excessive_part, Duration::ZERO),
        Err(Error::FragmentDataLimit(1537))
    );

    let max_count = multipart_fragment(1, MAX_FRAGMENT_COUNT, MAX_FRAGMENT_COUNT, 0, &[0]);
    assert_eq!(
        reassembler.receive(&max_count, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending {
            unique_fragments: 1,
            expected_fragments: MAX_FRAGMENT_COUNT,
        }
    );
    reassembler.cancel();

    let max_sequence = multipart_fragment(
        MAX_SEQUENCE_NUMBER,
        MAX_FRAGMENT_COUNT,
        MAX_FRAGMENT_COUNT,
        0,
        &[0],
    );
    assert_eq!(
        reassembler.receive(&max_sequence, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending {
            unique_fragments: 1,
            expected_fragments: MAX_FRAGMENT_COUNT,
        }
    );
    reassembler.cancel();

    let max_payload_part = MAX_UR_PAYLOAD_BYTES.div_ceil(MAX_FRAGMENT_COUNT as usize);
    let max_claimed = multipart_fragment(
        1,
        MAX_FRAGMENT_COUNT,
        MAX_UR_PAYLOAD_BYTES as u32,
        0,
        &vec![0; max_payload_part],
    );
    assert_eq!(
        reassembler.receive(&max_claimed, Duration::ZERO).unwrap(),
        SigningRoundResponseReceiveStatus::Pending {
            unique_fragments: 1,
            expected_fragments: MAX_FRAGMENT_COUNT,
        }
    );
    reassembler.cancel();
    let excessive_claimed = multipart_fragment(
        1,
        MAX_FRAGMENT_COUNT,
        MAX_UR_PAYLOAD_BYTES as u32 + 1,
        0,
        &vec![0; max_payload_part],
    );
    assert_eq!(
        reassembler.receive(&excessive_claimed, Duration::ZERO),
        Err(Error::ClaimedMessageLength(MAX_UR_PAYLOAD_BYTES as u32 + 1))
    );
    let zero_length = multipart_fragment(1, 2, 0, 0, &[1]);
    assert_eq!(
        reassembler.receive(&zero_length, Duration::ZERO),
        Err(Error::ClaimedMessageLength(0))
    );
    let (_, suffix) = first.split_once('/').unwrap();
    let (_, payload) = suffix.split_once('/').unwrap();
    let excessive_count = format!("ur:bytes/1-{}/{payload}", MAX_FRAGMENT_COUNT + 1);
    assert_eq!(
        reassembler.receive(&excessive_count, Duration::ZERO),
        Err(Error::FragmentCountLimit(MAX_FRAGMENT_COUNT + 1))
    );
    let excessive_sequence = format!("ur:bytes/{}-1/{payload}", MAX_SEQUENCE_NUMBER + 1);
    assert_eq!(
        reassembler.receive(&excessive_sequence, Duration::ZERO),
        Err(Error::SequenceNumberLimit(MAX_SEQUENCE_NUMBER + 1))
    );

    let large = multipart_fragment(1, 2, 3072, 0, &vec![0; 1536]);
    let mut cumulative_rejected = false;
    for attempt in 0..MAX_INGEST_ATTEMPTS {
        match reassembler.receive(&large, Duration::from_millis(attempt as u64)) {
            Ok(_) => {}
            Err(Error::CumulativeByteLimit) => {
                cumulative_rejected = true;
                break;
            }
            result => panic!("unexpected cumulative-byte result: {result:?}"),
        }
    }
    assert!(large.len() * MAX_INGEST_ATTEMPTS > MAX_CUMULATIVE_UR_BYTES);
    assert!(cumulative_rejected);
    assert_eq!(
        reassemble(&mut reassembler, &response_fragments, 0)
            .encode()
            .unwrap(),
        expected
    );
}

#[test]
fn structural_completion_does_not_claim_signature_or_binding_verification() {
    let (request, response) = fixture_rounds().remove(0);
    let expected_aggregate = response.aggregate_review_hash();
    let expected_prefix = response.accepted_prefix_digest();
    let expected_children = response
        .children()
        .iter()
        .map(|child| (child.global_ordinal(), child.response().review_hash))
        .collect::<Vec<_>>();
    response
        .verify_binding(
            &request,
            expected_aggregate,
            expected_prefix,
            &expected_children,
        )
        .unwrap();

    let mut changed_signature = response.encode().unwrap();
    *changed_signature.last_mut().unwrap() ^= 1;
    let decoded = SigningRoundResponse::decode(&changed_signature).unwrap();
    assert_eq!(
        reassemble(
            &mut SigningRoundResponseReassembler::new(),
            &fragments(&decoded, 128),
            0,
        )
        .encode()
        .unwrap(),
        changed_signature
    );

    let mut changed_binding = response.encode().unwrap();
    let needle = expected_aggregate.as_bytes();
    let offset = changed_binding
        .windows(needle.len())
        .position(|window| window == needle)
        .expect("aggregate review hash is encoded exactly");
    changed_binding[offset] ^= 1;
    let decoded = SigningRoundResponse::decode(&changed_binding).unwrap();
    assert!(
        decoded
            .verify_binding(
                &request,
                expected_aggregate,
                expected_prefix,
                &expected_children,
            )
            .is_err()
    );
}
