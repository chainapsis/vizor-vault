use std::time::Duration;

use vault_protocol::{
    AccountCommitment, Error, Message, NetworkId, RequestId, SigningRequest, UrMessageType,
    UrReassembler, ur_message_type,
};

fn signing_request() -> Message {
    Message::SigningRequest(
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
fn current_protocol_has_exactly_seven_distinct_typed_families() {
    let mut names = UrMessageType::ALL.map(UrMessageType::as_str).to_vec();
    names.sort_unstable();
    names.dedup();
    assert_eq!(names.len(), 7);
    assert!(names.iter().all(|name| !name.is_empty()));

    for family in UrMessageType::ALL {
        let fragment = format!("ur:{}/deadbeef", family.as_str());
        assert_eq!(ur_message_type(&fragment), family);
    }
}

#[test]
fn removed_and_generic_ur_families_are_unsupported_requests() {
    let removed = [
        "ur:bytes/deadbeef",
        "ur:zos-linked-tex-request/deadbeef",
        "ur:zos-linked-tex-response/deadbeef",
        "ur:zos-transparent-operation-request/deadbeef",
        "ur:zos-transparent-operation-response/deadbeef",
        "ur:zos-account-pairing/deadbeef",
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
        Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), &body),
        Ok(signing_request()),
    );
    for family in UrMessageType::ALL {
        if family != UrMessageType::SignRequest {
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
    assert_eq!(&body[..3], &[0xa6, 0x01, 0x01]);
    body[2] = 2;
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), &body),
        Err(Error::UnsupportedVersion(2)),
    );
}
