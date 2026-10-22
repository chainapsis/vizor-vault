use std::{fs, path::PathBuf, time::Duration};

use vault_protocol::{
    DEFAULT_FRAGMENT_DATA_BYTES, Error, MAX_CUMULATIVE_UR_BYTES, MAX_FRAGMENT_COUNT,
    MAX_INGEST_ATTEMPTS, MAX_SEQUENCE_NUMBER, MAX_UR_FRAGMENT_BYTES, Message, SESSION_TIMEOUT,
    UrFragmentEncoder,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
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

fn fixture_requests() -> Vec<SigningRoundRequest> {
    let mut requests = Vec::new();
    for (case, round_count) in CASES {
        for round in 0..*round_count {
            let bytes = fs::read(
                fixture_root()
                    .join(case)
                    .join(format!("rounds/{round:03}-request.cbor")),
            )
            .unwrap();
            requests.push(SigningRoundRequest::decode(&bytes).unwrap());
        }
    }
    assert_eq!(requests.len(), 14);
    requests
}

fn fragments(request: &SigningRoundRequest, fragment_bytes: usize) -> Vec<String> {
    let mut encoder =
        UrFragmentEncoder::for_signing_round_request(request, fragment_bytes).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn reassemble(
    reassembler: &mut SigningRoundRequestReassembler,
    fragments: &[String],
) -> SigningRoundRequest {
    reassemble_from(reassembler, fragments, 0)
}

fn reassemble_from(
    reassembler: &mut SigningRoundRequestReassembler,
    fragments: &[String],
    start_ms: u64,
) -> SigningRoundRequest {
    let mut completed = None;
    for (index, fragment) in fragments.iter().enumerate() {
        match reassembler
            .receive(fragment, Duration::from_millis(start_ms + index as u64))
            .unwrap()
        {
            SigningRoundRequestReceiveStatus::Pending { .. } => {}
            SigningRoundRequestReceiveStatus::Duplicate { .. } => {
                panic!("primary cycle contains a duplicate")
            }
            SigningRoundRequestReceiveStatus::Complete(request) => completed = Some(*request),
        }
    }
    completed.expect("primary cycle completes")
}

fn single_fragment(envelope: &[u8]) -> String {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder.bytes(envelope).unwrap();
    ur::encode(&encoder.into_writer(), vault_protocol::UR_TYPE)
}

fn multipart_fragment(
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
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
        .u32(0)
        .unwrap()
        .bytes(part_data)
        .unwrap();
    let encoded = ur::encode(&encoder.into_writer(), vault_protocol::UR_TYPE);
    let payload = encoded.strip_prefix("ur:bytes/").unwrap();
    format!("ur:bytes/{sequence}-{sequence_count}/{payload}")
}

#[test]
fn frozen_round_requests_reassemble_primary_and_repeated_fragments() {
    for request in fixture_requests() {
        let primary = fragments(&request, DEFAULT_FRAGMENT_DATA_BYTES);
        assert_eq!(
            reassemble(&mut SigningRoundRequestReassembler::new(), &primary),
            request
        );

        let repeated = fragments(&request, 128);
        assert!(repeated.len() > 1);
        let mut reassembler = SigningRoundRequestReassembler::new();
        assert!(matches!(
            reassembler.receive(&repeated[0], Duration::ZERO).unwrap(),
            SigningRoundRequestReceiveStatus::Pending { .. }
        ));
        assert!(matches!(
            reassembler
                .receive(&repeated[0], Duration::from_millis(1))
                .unwrap(),
            SigningRoundRequestReceiveStatus::Duplicate { .. }
        ));
        let decoded = reassemble_from(&mut reassembler, &repeated[1..], 2);
        assert_eq!(decoded, request);
    }
}

#[test]
fn global_message_decoder_stays_closed_to_round_requests() {
    for request in fixture_requests() {
        assert!(Message::decode(&request.encode().unwrap()).is_err());
        for child in request.children() {
            let legacy = Message::SigningRequest(child.request().clone());
            assert_eq!(Message::decode(&legacy.encode().unwrap()).unwrap(), legacy);
        }
    }
}

#[test]
fn wrong_kind_malformed_and_mixed_sessions_fail_closed_and_reset() {
    let requests = fixture_requests();
    let valid = fragments(&requests[0], 128);

    let mut wrong_kind = requests[0].encode().unwrap();
    assert_eq!(wrong_kind[0], 0x8b);
    assert_eq!(wrong_kind[1], 1);
    assert_eq!(wrong_kind[2], 2);
    wrong_kind[2] = 3;
    let mut reassembler = SigningRoundRequestReassembler::new();
    assert_eq!(
        reassembler.receive(&single_fragment(&wrong_kind), Duration::ZERO),
        Err(Error::UnsupportedMessageKind(3))
    );
    assert_eq!(reassemble(&mut reassembler, &valid), requests[0]);

    assert!(
        reassembler
            .receive(&single_fragment(&[0x81]), Duration::ZERO)
            .is_err()
    );
    assert_eq!(reassemble(&mut reassembler, &valid), requests[0]);

    let other = fragments(&requests[1], 128);
    assert!(matches!(
        reassembler.receive(&valid[0], Duration::ZERO).unwrap(),
        SigningRoundRequestReceiveStatus::Pending { .. }
    ));
    assert_eq!(
        reassembler.receive(&other[0], Duration::from_millis(1)),
        Err(Error::MixedSession)
    );
    assert_eq!(reassemble(&mut reassembler, &valid), requests[0]);
}

#[test]
fn transport_limits_cancel_and_reset_preserve_fresh_session_reuse() {
    let request = fixture_requests().remove(0);
    let request_fragments = fragments(&request, 32);
    let first = &request_fragments[0];
    let mut reassembler = SigningRoundRequestReassembler::new();

    assert_eq!(
        reassembler.receive(&"x".repeat(MAX_UR_FRAGMENT_BYTES + 1), Duration::ZERO),
        Err(Error::UrFragmentTooLarge(MAX_UR_FRAGMENT_BYTES + 1))
    );
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    assert!(matches!(
        reassembler.receive(first, Duration::ZERO).unwrap(),
        SigningRoundRequestReceiveStatus::Pending { .. }
    ));
    assert_eq!(
        reassembler.receive(first, SESSION_TIMEOUT),
        Err(Error::SessionTimedOut)
    );
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    assert!(matches!(
        reassembler.receive(first, Duration::ZERO).unwrap(),
        SigningRoundRequestReceiveStatus::Pending { .. }
    ));
    reassembler.cancel();
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    assert!(matches!(
        reassembler.receive(first, Duration::ZERO).unwrap(),
        SigningRoundRequestReceiveStatus::Pending { .. }
    ));
    reassembler.reset();
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    for attempt in 0..MAX_INGEST_ATTEMPTS {
        let status = reassembler
            .receive(first, Duration::from_millis(attempt as u64))
            .unwrap();
        if attempt == 0 {
            assert!(matches!(
                status,
                SigningRoundRequestReceiveStatus::Pending { .. }
            ));
        } else {
            assert!(matches!(
                status,
                SigningRoundRequestReceiveStatus::Duplicate { .. }
            ));
        }
    }
    assert_eq!(
        reassembler.receive(first, Duration::from_secs(1)),
        Err(Error::IngestAttemptLimit)
    );
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    let empty_part = multipart_fragment(1, 1, 1, &[]);
    assert_eq!(
        reassembler.receive(&empty_part, Duration::ZERO),
        Err(Error::FragmentDataLimit(0))
    );
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    let (_, suffix) = first.split_once('/').unwrap();
    let (_, payload) = suffix.split_once('/').unwrap();
    let excessive_count = format!("ur:bytes/1-{}/{payload}", MAX_FRAGMENT_COUNT + 1);
    assert_eq!(
        reassembler.receive(&excessive_count, Duration::ZERO),
        Err(Error::FragmentCountLimit(MAX_FRAGMENT_COUNT + 1))
    );
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    let excessive_sequence = format!("ur:bytes/{}-1/{payload}", MAX_SEQUENCE_NUMBER + 1);
    assert_eq!(
        reassembler.receive(&excessive_sequence, Duration::ZERO),
        Err(Error::SequenceNumberLimit(MAX_SEQUENCE_NUMBER + 1))
    );
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);

    let large_fragments = fragments(&request, 1024);
    let large_first = &large_fragments[0];
    assert!(large_first.len() > 1024);
    let mut cumulative_rejected = false;
    for attempt in 0..MAX_INGEST_ATTEMPTS {
        match reassembler.receive(large_first, Duration::from_millis(attempt as u64)) {
            Ok(_) => {}
            Err(Error::CumulativeByteLimit) => {
                cumulative_rejected = true;
                break;
            }
            result => panic!("unexpected cumulative-byte result: {result:?}"),
        }
    }
    assert!(large_first.len() * MAX_INGEST_ATTEMPTS > MAX_CUMULATIVE_UR_BYTES);
    assert!(cumulative_rejected);
    assert_eq!(reassemble(&mut reassembler, &request_fragments), request);
}
