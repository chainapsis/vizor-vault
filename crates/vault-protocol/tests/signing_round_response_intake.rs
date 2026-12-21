#[path = "support/retained_response_facts.rs"]
mod retained_response_facts;
use std::{fs, path::PathBuf, time::Duration};

use vault_protocol::{
    Error, Message, ReceiveStatus, ReviewHash, UrFragmentEncoder, UrMessageType, UrReassembler,
    signing_round::{SigningRoundRequest, SigningRoundResponse},
};

#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;
#[path = "support/retained_round_facts.rs"]
mod retained;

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
            let mut id = [0x91; 32];
            id[0] = rounds.len() as u8;
            let request = retained::request(&request, id);
            let response = retained_response_facts::structural_response(&response, &request);
            rounds.push((request, response));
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
fn structural_responses_verify_request_and_review_bindings() {
    for (request, response) in fixture_rounds() {
        response
            .verify_binding(&request, response.aggregate_review_hash())
            .unwrap();
        assert_eq!(
            response.verify_binding(&request, ReviewHash([0xff; 32])),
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
    let request = fixture_rounds().remove(0).0;
    let request_family = UrFragmentEncoder::for_signing_round_request(&request, 600)
        .unwrap()
        .next_fragment()
        .unwrap();
    let legacy = "ur:vv-round-response/deadbeef";
    let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
    assert_eq!(
        receiver.receive(&request_family, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
    assert_eq!(
        receiver.receive(legacy, Duration::ZERO),
        Err(Error::UnsupportedRequest),
    );
}

#[test]
fn response_encoder_reconstructs_from_every_entry_point_then_exhausts() {
    let response = fixture_rounds().remove(0).1;
    for piece in [16, 40, 128] {
        let mut encoder = UrFragmentEncoder::for_signing_round_response(&response, piece).unwrap();
        let count = encoder.fragment_count();
        assert!(count > 1);
        let frames = (1..=2 * count)
            .map(|seq| {
                let frame = encoder.next_fragment().unwrap();
                assert!(frame == encoder.fragment_with_sequence(seq as u32).unwrap());
                frame
            })
            .collect::<Vec<_>>();
        assert_eq!(encoder.next_fragment(), Err(Error::EncoderExhausted));
        for start in 0..frames.len() {
            let scan = frames
                .iter()
                .cycle()
                .skip(start)
                .take(count)
                .cloned()
                .collect::<Vec<_>>();
            assert_eq!(reassemble(&scan), response);
        }
    }
}

#[test]
fn single_response_has_no_repair_sequence() {
    let response = fixture_rounds().remove(0).1;
    let mut single = UrFragmentEncoder::for_signing_round_response(&response, 800).unwrap();
    assert_eq!(single.fragment_count(), 1);
    let only = single.fragment_with_sequence(1).unwrap();
    assert_eq!(
        single.fragment_with_sequence(2),
        Err(Error::SequenceNumberLimit(2))
    );
    assert!(single.next_fragment().unwrap() == only);
    assert_eq!(single.next_fragment(), Err(Error::EncoderExhausted));
}

#[test]
fn structural_completion_does_not_claim_signature_or_binding_verification() {
    let (request, response) = fixture_rounds().remove(0);
    let expected_aggregate = response.aggregate_review_hash();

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
        .verify_binding(&request, expected_aggregate)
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
            .verify_binding(&request, expected_aggregate)
            .is_err()
    );
}

#[test]
fn response_density_change_preserves_repair_and_primary_shards() {
    let response = SigningRoundResponse::decode(include_bytes!(
        "../../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/response.cbor"
    )).unwrap();
    let dense = UrFragmentEncoder::for_signing_round_response(
        &response,
        vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
    )
    .unwrap();
    let n = dense.fragment_count();
    assert!(n > 1);
    let coarse = UrFragmentEncoder::for_signing_round_response(
        &response,
        vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
    )
    .unwrap()
    .with_packing(1)
    .unwrap();
    assert_eq!(coarse.fragment_count(), n * 2);
    for start in 0..2 * n {
        for change in 1..n {
            let mut scan = Vec::new();
            for i in start..start + change {
                scan.push(
                    dense
                        .fragment_with_sequence((i % (2 * n) + 1) as u32)
                        .unwrap(),
                );
            }
            for i in 2 * (start + change)..2 * (start + n) {
                scan.push(
                    coarse
                        .fragment_with_sequence((i % (4 * n) + 1) as u32)
                        .unwrap(),
                );
            }
            assert_eq!(reassemble(&scan), response);
        }
    }
}
