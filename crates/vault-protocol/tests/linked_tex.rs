#[path = "support/round_messages.rs"]
mod round_messages;
use std::time::Duration;

use vault_protocol::{
    AccountCommitment, Error, Message, NetworkId, RequestId, SigningRequest, UrMessageType,
    UrReassembler, ur_message_type,
};

fn signing_request() -> Message {
    round_messages::round(
        SigningRequest::new(
            RequestId([0x11; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x22; 32]),
            vec![0x33; 48],
        )
        .unwrap(),
    )
}

#[test]
fn current_protocol_has_exactly_three_distinct_typed_families() {
    let mut names = UrMessageType::ALL.map(UrMessageType::as_str).to_vec();
    names.sort_unstable();
    names.dedup();
    assert_eq!(names.len(), 3);
    assert!(names.iter().all(|name| !name.is_empty()));

    for family in UrMessageType::ALL {
        let fragment = vault_protocol::qr_frame_text(&[8, 1, 16, family as u8]).unwrap();
        assert_eq!(ur_message_type(&fragment), family);
    }
}

#[test]
fn removed_and_generic_ur_families_are_unsupported_requests() {
    let removed = [
        "ur:bytes/deadbeef",
        "ur:vv-round-request/deadbeef",
        "ur:vv-account/deadbeef",
        "ur:vv-round-response/deadbeef",
        "ur:vv-sign-request/deadbeef",
        "ur:vv-sign-response/deadbeef",
        "ur:vv-batch-request/deadbeef",
        "ur:vv-batch-response/deadbeef",
        "ur:vv-linked-tex-request/deadbeef",
        "ur:vv-linked-tex-response/deadbeef",
        "ur:vv-transparent-operation-request/deadbeef",
        "ur:vv-transparent-operation-response/deadbeef",
        "ur:vv-account-pairing/deadbeef",
    ];
    for fragment in removed {
        assert_eq!(ur_message_type(fragment), UrMessageType::Unknown);
        assert_eq!(
            UrReassembler::new_requests().receive(fragment, Duration::ZERO),
            Err(Error::UnsupportedRequest),
            "{fragment}",
        );
    }
}

#[test]
fn old_array_envelopes_are_not_admitted_by_any_current_family() {
    let old_envelopes = [
        vec![0x82, 0x01, 0x07],
        vec![0x82, 0x01, 0x08],
        vec![0x82, 0x01, 0x0e],
        vec![0x83, 0x01, 0x09, 0x40],
    ];
    for bytes in old_envelopes {
        for family in UrMessageType::ALL {
            assert_eq!(
                Message::decode_for_ur_type(family.as_str(), &bytes),
                Err(Error::CborShape),
                "{} accepted an old array envelope",
                family.as_str(),
            );
        }
    }
}

#[test]
fn typed_body_cannot_be_reinterpreted_as_another_family() {
    let body = signing_request().encode().unwrap();
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &body),
        Ok(signing_request()),
    );
    for family in UrMessageType::ALL {
        if family != UrMessageType::RoundRequest {
            assert!(
                Message::decode_for_ur_type(family.as_str(), &body).is_err(),
                "{} reinterpreted a sign request",
                family.as_str(),
            );
        }
    }
    assert_eq!(
        Message::decode_for_ur_type("bytes", &body),
        Err(Error::UnsupportedRequest),
    );
}

#[test]
fn each_typed_family_rejects_an_independent_version_change() {
    let mut body = signing_request().encode().unwrap();
    assert_eq!(body[1], 2);
    body[0] += 1;
    body.splice(1..1, [1, 2]);
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &body),
        Err(Error::CborShape),
    );
}

#[test]
fn round_response_is_a_distinct_current_family() {
    let response = round_messages::response(
        &signing_request(),
        vec![vault_protocol::ActionSignature {
            pool: vault_protocol::PoolId::Ironwood,
            action_index: 0,
            signature: [4; 64].into(),
        }],
    );
    assert_eq!(response.message_type(), UrMessageType::RoundResponse);
}
