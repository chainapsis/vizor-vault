use std::{fs, path::PathBuf, time::Duration};

use vault_protocol::{
    Error, Message, ReceiveStatus, ReviewHash, UrFragmentEncoder, UrMessageType, UrReassembler,
    signing_round::{SigningRoundRequest, SigningRoundResponse},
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
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1")
}

fn fixture_rounds() -> Vec<(SigningRoundRequest, SigningRoundResponse)> {
    let mut rounds = Vec::new();
    for (case, round_count) in CASES {
        for round in 0..*round_count {
            let root = fixture_root().join(case).join("rounds");
            let request = fs::read(root.join(format!("{round:03}-request.cbor"))).unwrap();
            let response = fs::read(root.join(format!("{round:03}-response.cbor"))).unwrap();
            let Message::SigningRoundRequest(request) =
                Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &request)
                    .unwrap()
            else {
                panic!("request family")
            };
            let Message::SigningRoundResponse(response) =
                Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), &response)
                    .unwrap()
            else {
                panic!("response family")
            };
            rounds.push((*request, *response));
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

fn reassemble(fragments: &[String]) -> SigningRoundResponse {
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
    let mut complete = None;
    for (index, fragment) in fragments.iter().enumerate() {
        match receiver
            .receive(fragment, Duration::from_millis(index as u64))
            .unwrap()
        {
            ReceiveStatus::Complete(Message::SigningRoundResponse(response)) => {
                complete = Some(*response)
            }
            ReceiveStatus::Complete(_) => panic!("wrong family"),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    complete.expect("round response must complete")
}

#[test]
fn frozen_round_response_maps_reassemble_in_primary_and_reverse_order() {
    for (_, response) in fixture_rounds() {
        let primary = fragments(&response, 800);
        assert_eq!(reassemble(&primary), response);

        let mut reversed = fragments(&response, 128);
        assert!(reversed.len() > 1);
        reversed.reverse();
        assert_eq!(reassemble(&reversed), response);
    }
}

#[test]
fn round_response_decoder_is_typed_and_does_not_fall_back_to_sign_response() {
    for (_, response) in fixture_rounds() {
        let body = response.encode().unwrap();
        assert_eq!(
            Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), &body),
            Ok(Message::SigningRoundResponse(Box::new(response))),
        );
        assert!(Message::decode_for_ur_type("vv-sign-response", &body).is_err());
    }
}

#[test]
fn fixture_responses_verify_all_request_review_and_prefix_bindings() {
    for (request, response) in fixture_rounds() {
        response
            .verify_binding(
                &request,
                response.aggregate_review_hash(),
                response.accepted_prefix_digest(),
            )
            .unwrap();
        assert_eq!(
            response.verify_binding(
                &request,
                ReviewHash([0xff; 32]),
                response.accepted_prefix_digest()
            ),
            Err(Error::InvalidSigningRound("review binding")),
        );
    }
}

#[test]
fn duplicate_fragment_does_not_advance_round_response_progress() {
    let fragments = fragments(&fixture_rounds()[0].1, 128);
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
    let first = receiver.receive(&fragments[0], Duration::ZERO).unwrap();
    let ReceiveStatus::Incomplete {
        unique_fragments,
        expected_fragments,
    } = first
    else {
        panic!("multipart fixture")
    };
    assert_eq!(unique_fragments, 1);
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
fn response_receiver_rejects_request_and_removed_ur_families() {
    let response = &fixture_rounds()[0].1;
    let round = fragments(response, 128);
    let request_family = round[0].replacen(
        UrMessageType::RoundResponse.as_str(),
        UrMessageType::RoundRequest.as_str(),
        1,
    );
    let legacy = round[0].replacen(UrMessageType::RoundResponse.as_str(), "bytes", 1);
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
    assert_eq!(
        receiver.receive(&request_family, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
    assert_eq!(
        receiver.receive(&legacy, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
}

#[test]
fn response_encoder_exhausts_after_the_frames_upstream_would_emit() {
    let response = Message::SigningRoundResponse(Box::new(fixture_rounds().remove(0).1));
    let body = response.encode().unwrap();
    for piece in [16, 40, 128] {
        let mut encoder = UrFragmentEncoder::new(&response, piece).unwrap();
        let count = encoder.fragment_count();
        assert!(count > 1);
        let kind = UrMessageType::RoundResponse.as_str();
        let mut upstream = ur::Encoder::new(&body, piece, kind).unwrap();
        // The primary frames, then as many repair frames.
        for _ in 0..2 * count {
            assert_eq!(
                encoder.next_fragment().unwrap(),
                upstream.next_part().unwrap()
            );
        }
        assert_eq!(encoder.next_fragment(), Err(Error::EncoderExhausted));
    }
    let mut single = UrFragmentEncoder::new(&response, body.len()).unwrap();
    single.next_fragment().unwrap();
    assert_eq!(single.next_fragment(), Err(Error::EncoderExhausted));
}

#[test]
fn a_single_frame_has_no_repair_frames_and_two_frames_have_no_low_degree_pool() {
    let response = Message::SigningRoundResponse(Box::new(fixture_rounds().remove(0).1));
    let body = response.encode().unwrap();
    let mut single = UrFragmentEncoder::new(&response, body.len()).unwrap();
    assert_eq!(single.fragment_count(), 1);
    assert_eq!(single.repair_tail(256), Ok(Vec::new()));
    let only = single.fragment_with_sequence(1).unwrap();
    assert_eq!(
        single.fragment_with_sequence(2),
        Err(Error::SequenceNumberLimit(2))
    );
    assert_eq!(single.next_fragment().unwrap(), only);

    // Two pieces mix at most two, so the repair frames follow in sequence order.
    let pair = UrFragmentEncoder::new(&response, body.len().div_ceil(2)).unwrap();
    assert_eq!(pair.fragment_count(), 2);
    assert_eq!(pair.repair_tail(4).unwrap(), vec![1, 3, 2, 4, 1, 5, 2, 6]);
}

#[test]
fn structural_completion_does_not_claim_signature_or_binding_verification() {
    let (request, response) = fixture_rounds().remove(0);
    let expected_aggregate = response.aggregate_review_hash();
    let expected_prefix = response.accepted_prefix_digest();

    let mut changed_signature = response.encode().unwrap();
    *changed_signature.last_mut().unwrap() ^= 1;
    let Message::SigningRoundResponse(decoded) =
        Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), &changed_signature)
            .unwrap()
    else {
        panic!("response family")
    };
    assert_eq!(decoded.encode().unwrap(), changed_signature,);
    decoded
        .verify_binding(&request, expected_aggregate, expected_prefix)
        .unwrap();

    let mut changed_binding = Message::SigningRoundResponse(Box::new(response))
        .encode()
        .unwrap();
    let offset = changed_binding
        .windows(32)
        .position(|window| window == expected_aggregate.as_bytes())
        .expect("aggregate review hash appears exactly");
    changed_binding[offset] ^= 1;
    let Message::SigningRoundResponse(decoded) =
        Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), &changed_binding)
            .unwrap()
    else {
        panic!("response family")
    };
    assert!(
        decoded
            .verify_binding(&request, expected_aggregate, expected_prefix)
            .is_err()
    );
}

#[test]
fn response_density_can_change_at_every_partial_frame() {
    let (_, response) = fixture_rounds().remove(0);
    let expected = response.encode().unwrap();
    let levels = [400, 200, 100].map(|size| fragments(&response, size));
    for (source_level, source) in levels.iter().enumerate() {
        let actual = Message::SigningRoundResponse(Box::new(reassemble(source)));
        assert_eq!(actual.encode().unwrap(), expected);
        for partial in 1..source.len() {
            for (target_level, target) in levels.iter().enumerate() {
                if source_level == target_level {
                    continue;
                }
                let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
                for frame in &source[..partial] {
                    assert!(matches!(
                        receiver.receive(frame, Duration::ZERO).unwrap(),
                        ReceiveStatus::Incomplete { .. }
                    ));
                }
                if let [single] = target.as_slice() {
                    let Ok(ReceiveStatus::Complete(actual)) =
                        receiver.receive(single, Duration::ZERO)
                    else {
                        panic!("single frame did not replace matching multipart data")
                    };
                    assert_eq!(actual.encode().unwrap(), expected);
                    continue;
                }
                assert_eq!(
                    receiver.receive(&target[0], Duration::ZERO),
                    Ok(ReceiveStatus::Incomplete {
                        unique_fragments: 1,
                        expected_fragments: target.len() as u32,
                    })
                );
                for (index, frame) in target.iter().enumerate().skip(1) {
                    let status = receiver.receive(frame, Duration::ZERO).unwrap();
                    if index + 1 == target.len() {
                        let ReceiveStatus::Complete(actual) = status else {
                            panic!("replacement geometry did not complete")
                        };
                        assert_eq!(actual.encode().unwrap(), expected);
                    } else {
                        assert!(matches!(status, ReceiveStatus::Incomplete { .. }));
                    }
                }
            }
        }
    }
}
