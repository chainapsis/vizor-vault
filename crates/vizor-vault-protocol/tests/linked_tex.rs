#[path = "support/round_messages.rs"]
mod round_messages;
use std::time::Duration;

use vizor_vault_protocol::{
    AccountCommitment, Error, Message, MessageKind, NetworkId, QrReassembler, RequestId,
    SigningRequest, frame_kind,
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
    let mut names = MessageKind::ALL.map(|kind| kind as u8).to_vec();
    names.sort_unstable();
    names.dedup();
    assert_eq!(names.len(), 3);
    assert!(names.iter().all(|name| *name != 0));

    for family in MessageKind::ALL {
        let fragment = [8, 1, 16, family as u8];
        assert_eq!(frame_kind(&fragment), family);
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
        assert_eq!(frame_kind(fragment.as_bytes()), MessageKind::Unknown);
        assert_eq!(
            QrReassembler::new_requests().receive(fragment.as_bytes(), Duration::ZERO),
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
        for family in MessageKind::ALL {
            assert!(
                Message::decode_for_kind(family, &bytes).is_err(),
                "{:?} accepted an old array envelope",
                family,
            );
        }
    }
}

#[test]
fn typed_body_cannot_be_reinterpreted_as_another_family() {
    let body = signing_request().encode().unwrap();
    assert_eq!(
        Message::decode_for_kind(MessageKind::RoundRequest, &body),
        Ok(signing_request()),
    );
    for family in MessageKind::ALL {
        if family != MessageKind::RoundRequest {
            assert!(
                Message::decode_for_kind(family, &body).is_err(),
                "{:?} reinterpreted a sign request",
                family,
            );
        }
    }
    assert_eq!(
        Message::decode_for_kind(MessageKind::Unknown, &body),
        Err(Error::UnsupportedRequest),
    );
}

#[test]
fn the_request_body_rejects_an_independent_version_field() {
    let mut body = signing_request().encode().unwrap();
    body.splice(..0, [8, 2]);
    assert_eq!(
        Message::decode_for_kind(MessageKind::RoundRequest, &body),
        Err(Error::InvalidProtobuf),
    );
}

#[test]
fn round_response_is_a_distinct_current_family() {
    let response = round_messages::response(
        &signing_request(),
        vec![vizor_vault_protocol::ActionSignature {
            pool: vizor_vault_protocol::PoolId::Ironwood,
            action_index: 0,
            signature: [4; 64].into(),
        }],
    );
    assert_eq!(response.message_type(), MessageKind::RoundResponse);
}
