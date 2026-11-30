use std::{fs, path::PathBuf, time::Duration};

use vault_protocol::{
    Error, MAX_SEQUENCE_NUMBER, Message, ReceiveStatus, SESSION_TIMEOUT, UrFragmentEncoder,
    UrMessageType, UrReassembler, signing_round::SigningRoundRequest,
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
            let Message::SigningRoundRequest(request) =
                Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &bytes).unwrap()
            else {
                panic!("round request fixture decoded as another family")
            };
            requests.push(*request);
        }
    }
    assert_eq!(requests.len(), 14);
    requests
}

fn fragments(request: &SigningRoundRequest, fragment_bytes: usize) -> Vec<String> {
    let message = Message::SigningRoundRequest(Box::new(request.clone()));
    let mut encoder = UrFragmentEncoder::new(&message, fragment_bytes).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn reassemble(fragments: &[String], start_ms: u64) -> SigningRoundRequest {
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundRequest);
    let mut complete = None;
    for (index, fragment) in fragments.iter().enumerate() {
        match receiver
            .receive(fragment, Duration::from_millis(start_ms + index as u64))
            .unwrap()
        {
            ReceiveStatus::Complete(Message::SigningRoundRequest(request)) => {
                complete = Some(*request)
            }
            ReceiveStatus::Complete(_) => panic!("wrong family"),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    complete.expect("round request must complete")
}

#[test]
fn frozen_round_request_maps_reassemble_in_primary_and_reverse_order() {
    for request in fixture_requests() {
        let primary = fragments(&request, 800);
        assert_eq!(reassemble(&primary, 0), request);

        let mut reversed = fragments(&request, 128);
        assert!(reversed.len() > 1);
        reversed.reverse();
        assert_eq!(reassemble(&reversed, 0), request);
    }
}

#[test]
fn round_request_decoder_is_typed_and_does_not_fall_back_to_sign_request() {
    for request in fixture_requests() {
        let body = Message::SigningRoundRequest(Box::new(request.clone()))
            .encode()
            .unwrap();
        assert_eq!(
            Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &body),
            Ok(Message::SigningRoundRequest(Box::new(request))),
        );
        assert!(Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), &body).is_err());
    }
}

#[test]
fn duplicate_fragment_does_not_advance_round_progress() {
    let fragments = fragments(&fixture_requests()[0], 128);
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundRequest);
    let first = receiver.receive(&fragments[0], Duration::ZERO).unwrap();
    let ReceiveStatus::Incomplete {
        unique_fragments,
        expected_fragments,
    } = first
    else {
        panic!("multipart fixture")
    };
    assert_eq!(unique_fragments, 1);
    assert!(expected_fragments > 1);
    assert_eq!(
        receiver
            .receive(&fragments[0], Duration::from_millis(1))
            .unwrap(),
        ReceiveStatus::Duplicate {
            unique_fragments: 1,
            expected_fragments,
        },
    );
}

#[test]
fn round_receiver_rejects_other_current_and_removed_families() {
    let request = &fixture_requests()[0];
    let round = fragments(request, 128);
    let sign = round[0].replacen(
        UrMessageType::RoundRequest.as_str(),
        UrMessageType::SignRequest.as_str(),
        1,
    );
    let legacy = round[0].replacen(UrMessageType::RoundRequest.as_str(), "bytes", 1);
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundRequest);
    assert_eq!(
        receiver.receive(&sign, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
    assert_eq!(
        receiver.receive(&legacy, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
}

#[test]
fn mixed_round_sessions_fail_closed_and_reset() {
    let requests = fixture_requests();
    let first = fragments(&requests[0], 128);
    let second = fragments(&requests[1], 128);
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundRequest);
    assert!(matches!(
        receiver.receive(&first[0], Duration::ZERO).unwrap(),
        ReceiveStatus::Incomplete { .. }
    ));
    assert_eq!(
        receiver.receive(&second[0], Duration::from_millis(1)),
        Err(Error::MixedSession),
    );
    assert_eq!(reassemble(&first, 2), requests[0]);
}

#[test]
fn round_request_timeout_and_clock_regression_are_enforced() {
    let fragments = fragments(&fixture_requests()[0], 128);
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundRequest);
    receiver.receive(&fragments[0], Duration::ZERO).unwrap();
    assert_eq!(
        receiver.receive(&fragments[1], SESSION_TIMEOUT),
        Err(Error::SessionTimedOut),
    );

    receiver
        .receive(&fragments[0], Duration::from_secs(10))
        .unwrap();
    assert_eq!(
        receiver.receive(&fragments[1], Duration::from_secs(9)),
        Err(Error::ClockWentBackwards),
    );
}

#[test]
fn excessive_round_sequence_is_rejected_before_fountain_decode() {
    let first = fragments(&fixture_requests()[0], 128)[0].clone();
    let prefix = format!("ur:{}/", UrMessageType::RoundRequest.as_str());
    let rest = first.strip_prefix(&prefix).unwrap();
    let (_, body) = rest.split_once('/').unwrap();
    let excessive = format!("{prefix}{}-1/{body}", MAX_SEQUENCE_NUMBER.saturating_add(1));
    assert_eq!(
        UrReassembler::new_for(UrMessageType::RoundRequest).receive(&excessive, Duration::ZERO),
        Err(Error::SequenceNumberLimit(MAX_SEQUENCE_NUMBER + 1)),
    );
}
