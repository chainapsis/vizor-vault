//! The request for post-quantum public keys and its response on the wire.

use std::time::Duration;

use minicbor::Encoder;
use vault_protocol::{
    AccountCommitment, Error, Message, NetworkId, ReassemblyLifetime, RequestId, SeedFingerprint,
    UrFragmentEncoder, UrMessageType, UrReassembler,
    pq_keys::{MAX_PQ_KEYS, PQ_KEY_INDEX_END, PQ_PUBLIC_KEY_BYTES, PqKeysRequest, PqKeysResponse},
    pq_transparent::{PqTransparentReassembler, PqTransparentReceiveStatus, PqTransparentRequest},
    ur_message_type,
};

type Key = [u8; PQ_PUBLIC_KEY_BYTES];

const ID: RequestId = RequestId::new([1; 32]);
const ACCOUNT: AccountCommitment = AccountCommitment::new([2; 32]);

fn request_of(start: u32, count: u8) -> Result<PqKeysRequest, Error> {
    PqKeysRequest::new(ID, NetworkId::Testnet, ACCOUNT, start, count)
}

fn request() -> PqKeysRequest {
    request_of(300, 2).unwrap()
}

fn response() -> PqKeysResponse {
    response_to(&request(), &[[5; 40], [6; 40]]).unwrap()
}

fn response_to(request: &PqKeysRequest, keys: &[Key]) -> Result<PqKeysResponse, Error> {
    PqKeysResponse::new(request, SeedFingerprint::new([4; 32]), 1, 0, keys.to_vec())
}

/// The request map, written without this crate's encoder.
fn request_body(network: u64, start: u64, count: u64) -> Vec<u8> {
    let mut bytes = Vec::new();
    let mut e = Encoder::new(&mut bytes);
    e.map(5).unwrap();
    e.u8(2).unwrap().bytes(&[1; 32]).unwrap();
    e.u8(3).unwrap().u64(network).unwrap();
    e.u8(4).unwrap().bytes(&[2; 32]).unwrap();
    e.u8(5).unwrap().u64(start).unwrap();
    e.u8(6).unwrap().u64(count).unwrap();
    bytes
}

/// The response map, written without this crate's encoder.
fn response_body(start: u64, keys: &[&[u8]]) -> Vec<u8> {
    let mut bytes = Vec::new();
    let mut e = Encoder::new(&mut bytes);
    e.map(9).unwrap();
    e.u8(2).unwrap().bytes(&[1; 32]).unwrap();
    let digest = request().request_digest();
    e.u8(3).unwrap().bytes(digest.as_bytes()).unwrap();
    e.u8(4).unwrap().u8(2).unwrap();
    e.u8(5).unwrap().bytes(&[2; 32]).unwrap();
    e.u8(6).unwrap().bytes(&[4; 32]).unwrap();
    e.u8(7).unwrap().u8(1).unwrap();
    e.u8(8).unwrap().u8(0).unwrap();
    e.u8(9).unwrap().u64(start).unwrap();
    e.u8(10).unwrap().array(keys.len() as u64).unwrap();
    for key in keys {
        e.bytes(key).unwrap();
    }
    bytes
}

#[test]
fn the_documented_maps_are_the_exact_encodings() {
    let body = request_body(2, 300, 2);
    assert_eq!(*request().encode().unwrap(), body);
    assert_eq!(PqKeysRequest::decode(&body).unwrap(), request());

    let body = response_body(300, &[&[5; 40], &[6; 40]]);
    assert_eq!(*response().encode().unwrap(), body);
    assert_eq!(PqKeysResponse::decode(&body).unwrap(), response());
}

#[test]
fn a_range_has_1_to_10_keys_and_stays_below_the_last_index() {
    let last = MAX_PQ_KEYS as u32;
    for (start, count) in [
        (0, 1),
        (0, last),
        (PQ_KEY_INDEX_END - 1, 1),
        (PQ_KEY_INDEX_END - last, last),
    ] {
        request_of(start, count as u8).unwrap();
        PqKeysRequest::decode(&request_body(2, start.into(), count.into())).unwrap();
    }
    for (start, count) in [
        (0, 0),
        (0, 11),
        (0, 255),
        (PQ_KEY_INDEX_END, 1),
        (PQ_KEY_INDEX_END - 1, 2),
        (PQ_KEY_INDEX_END - last + 1, last),
        (1 << 31, 1),
        (u32::MAX, 1),
    ] {
        assert_eq!(request_of(start, count as u8), Err(Error::CborShape));
        assert_eq!(
            PqKeysRequest::decode(&request_body(2, start.into(), count.into())),
            Err(Error::CborShape)
        );
    }
    // Values that fit no field.
    for (start, count) in [(1 << 32, 1), (0, 256), (0, u64::MAX)] {
        assert_eq!(
            PqKeysRequest::decode(&request_body(2, start, count)),
            Err(Error::CborShape)
        );
    }
}

#[test]
fn a_response_holds_exactly_the_requested_keys() {
    for count in [0, 1, 3] {
        assert_eq!(
            response_to(&request(), &vec![[5; 40]; count]),
            Err(Error::CborShape)
        );
    }
    let key: &[u8] = &[5; 40];
    PqKeysResponse::decode(&response_body(0, &[key; MAX_PQ_KEYS])).unwrap();
    assert_eq!(
        PqKeysResponse::decode(&response_body(0, &[key; MAX_PQ_KEYS + 1])),
        Err(Error::ResourceLimit)
    );
    assert_eq!(
        PqKeysResponse::decode(&response_body(0, &[])),
        Err(Error::CborShape)
    );
    assert_eq!(
        PqKeysResponse::decode(&response_body(u64::from(PQ_KEY_INDEX_END) - 1, &[key, key])),
        Err(Error::CborShape)
    );
    for length in [0, 39, 41] {
        assert_eq!(
            PqKeysResponse::decode(&response_body(0, &[&vec![5; length]])),
            Err(Error::InvalidFixedLength {
                expected: PQ_PUBLIC_KEY_BYTES
            })
        );
    }
}

#[test]
fn the_largest_response_has_the_documented_size() {
    let request = request_of(PQ_KEY_INDEX_END - 10, 10).unwrap();
    let response = response_to(&request, &[[5; 40]; 10]).unwrap();
    assert_eq!(response.encode().unwrap().len(), 575);
    for (size, frames) in [(400, 2), (200, 3), (100, 6)] {
        let encoder = UrFragmentEncoder::for_pq_keys_response(&response, size).unwrap();
        assert_eq!(encoder.fragment_count(), frames);
    }
}

#[test]
fn a_response_binds_to_every_field_of_its_request() {
    let build = PqKeysRequest::new;
    let testnet = NetworkId::Testnet;
    response().verify_binding(&request()).unwrap();
    for other in [
        build(RequestId::new([9; 32]), testnet, ACCOUNT, 300, 2),
        build(ID, NetworkId::Mainnet, ACCOUNT, 300, 2),
        build(ID, testnet, AccountCommitment::new([9; 32]), 300, 2),
        build(ID, testnet, ACCOUNT, 301, 2),
        build(ID, testnet, ACCOUNT, 300, 3),
    ] {
        let other = other.unwrap();
        assert_ne!(other.request_digest(), request().request_digest());
        assert_eq!(
            response().verify_binding(&other),
            Err(Error::RequestBindingMismatch)
        );
    }
    // A response that only names the right request does not bind to it.
    for body in [
        response_body(301, &[&[5; 40], &[6; 40]]),
        response_body(300, &[&[5; 40]]),
    ] {
        assert_eq!(
            PqKeysResponse::decode(&body)
                .unwrap()
                .verify_binding(&request()),
            Err(Error::RequestBindingMismatch)
        );
    }
    // Nor is it the digest of a payment with the same id and account.
    let payment = PqTransparentRequest::new(ID, testnet, ACCOUNT, &[3], &[&[4]]).unwrap();
    assert_ne!(payment.request_digest(), request().request_digest());
}

#[test]
fn malformed_bodies_are_refused() {
    let request = request().encode().unwrap();
    let response = response().encode().unwrap();
    let decode = |bytes: &[u8]| {
        (
            PqKeysRequest::decode(bytes).err(),
            PqKeysResponse::decode(bytes).err(),
        )
    };
    for body in [&request, &response] {
        // Neither family decodes as the other, with a byte more or any byte fewer.
        assert!(matches!(decode(body), (None, Some(_)) | (Some(_), None)));
        assert!(PqTransparentRequest::decode(body).is_err());
        let long = [body.as_slice(), &[0]].concat();
        assert!(matches!(decode(&long), (Some(_), Some(_))));
        for length in 0..body.len() {
            assert!(matches!(decode(&body[..length]), (Some(_), Some(_))));
        }
        // An information key, which other families skip.
        let mut extra = body.to_vec();
        extra[0] += 1;
        extra.extend([20, 0]);
        assert_eq!(decode(&extra).0, Some(Error::CborShape));
        assert_eq!(decode(&extra).1, Some(Error::CborShape));
    }
    for network in [0, 3] {
        assert!(matches!(
            PqKeysRequest::decode(&request_body(network, 0, 1)),
            Err(Error::UnsupportedNetwork(_))
        ));
    }
}

#[test]
fn both_families_cross_the_ur_transport_and_no_other_reader_takes_them() {
    let frames = |mut encoder: UrFragmentEncoder| -> Vec<String> {
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect()
    };
    // One part, and several.
    for (size, single) in [(400, true), (40, false)] {
        let out = frames(UrFragmentEncoder::for_pq_keys_request(&request(), size).unwrap());
        assert_eq!(out.len() == 1, single);
        let mut receiver = PqTransparentReassembler::key_requests(ReassemblyLifetime::Timed);
        let mut received = None;
        for frame in &out {
            assert!(frame.starts_with("ur:vv-pq-keys-request/"));
            assert_eq!(ur_message_type(frame), UrMessageType::PqKeysRequest);
            if let PqTransparentReceiveStatus::Complete(message) =
                receiver.receive(frame, Duration::ZERO).unwrap()
            {
                received = Some(message);
            }
        }
        assert_eq!(received, Some(request()));
    }
    let back = frames(UrFragmentEncoder::for_pq_keys_response(&response(), 100).unwrap());
    assert!(back.len() > 1);
    let mut receiver = PqTransparentReassembler::key_responses(ReassemblyLifetime::Timed);
    let mut received = None;
    for frame in &back {
        assert!(frame.starts_with("ur:vv-pq-keys-response/"));
        assert_eq!(ur_message_type(frame), UrMessageType::PqKeysResponse);
        if let PqTransparentReceiveStatus::Complete(message) =
            receiver.receive(frame, Duration::ZERO).unwrap()
        {
            received = Some(message);
        }
    }
    assert_eq!(received, Some(response()));

    let out = frames(UrFragmentEncoder::for_pq_keys_request(&request(), 400).unwrap());
    let mut payments = PqTransparentReassembler::requests(ReassemblyLifetime::Untimed);
    assert_eq!(
        payments.receive(&out[0], Duration::ZERO),
        Err(Error::UnsupportedRequest)
    );
    let mut keys = PqTransparentReassembler::key_requests(ReassemblyLifetime::Untimed);
    assert_eq!(
        keys.receive("ur:vv-pq-request/1-2/aa", Duration::ZERO),
        Err(Error::UnsupportedRequest)
    );
    for frame in [&out[0], &back[0]] {
        for mut reader in [UrReassembler::new(), UrReassembler::new_requests()] {
            assert_eq!(
                reader.receive(frame, Duration::ZERO),
                Err(Error::UnsupportedRequest)
            );
        }
    }
    for kind in [UrMessageType::PqKeysRequest, UrMessageType::PqKeysResponse] {
        assert_eq!(
            Message::decode_for_ur_type(kind.as_str(), &[0xa0]),
            Err(Error::UnsupportedRequest)
        );
    }
}

#[test]
fn diagnostics_hold_no_keys_or_bindings() {
    assert_eq!(
        format!("{:?}", request()),
        "PqKeysRequest { network: Testnet, .. }"
    );
    assert_eq!(
        format!("{:?}", response()),
        "PqKeysResponse { network: Testnet, .. }"
    );
}
