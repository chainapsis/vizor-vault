//! The post-quantum transparent request and response on the wire.

use std::time::Duration;

use minicbor::Encoder;
use vault_protocol::{
    AccountCommitment, Error, Message, NetworkId, ReassemblyLifetime, RequestId, UrFragmentEncoder,
    UrMessageType, UrReassembler,
    pq_transparent::{
        MAX_PQ_FUNDING_BYTES, MAX_PQ_PCZT_BYTES, PQ_SIGNATURE_BYTES, PqInputSignature,
        PqTransparentReassembler, PqTransparentReceiveStatus, PqTransparentRequest,
        PqTransparentResponse,
    },
    signing_round::SigningRoundRequestReassembler,
    ur_message_type,
};

fn request_of(pczt: &[u8], funding: &[&[u8]]) -> Result<PqTransparentRequest, Error> {
    PqTransparentRequest::new(
        RequestId::new([1; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([2; 32]),
        pczt,
        funding,
    )
}

fn request() -> PqTransparentRequest {
    request_of(&[3; 300], &[&[4; 290]]).unwrap()
}

fn response() -> PqTransparentResponse {
    let signature = PqInputSignature::new(0, &[5; PQ_SIGNATURE_BYTES]).unwrap();
    PqTransparentResponse::new(&request(), vec![signature]).unwrap()
}

type Entry<'a> = (u8, &'a dyn Fn(&mut Encoder<&mut Vec<u8>>));

/// Writes a canonical map from its entries, in the order given.
fn map(entries: &[Entry<'_>]) -> Vec<u8> {
    let mut bytes = Vec::new();
    let mut e = Encoder::new(&mut bytes);
    e.map(entries.len() as u64).unwrap();
    for (key, value) in entries {
        e.u8(*key).unwrap();
        value(&mut e);
    }
    bytes
}

fn byte_string(value: &[u8]) -> impl Fn(&mut Encoder<&mut Vec<u8>>) + '_ {
    move |e| {
        e.bytes(value).unwrap();
    }
}

fn byte_strings<'a>(values: &'a [&'a [u8]]) -> impl Fn(&mut Encoder<&mut Vec<u8>>) + 'a {
    move |e| {
        e.array(values.len() as u64).unwrap();
        for value in values {
            e.bytes(value).unwrap();
        }
    }
}

fn number(value: u64) -> impl Fn(&mut Encoder<&mut Vec<u8>>) {
    move |e| {
        e.u64(value).unwrap();
    }
}

#[test]
fn the_documented_maps_are_the_exact_encodings() {
    let request = request();
    let expected = map(&[
        (2, &byte_string(&[1; 32])),
        (3, &number(2)),
        (4, &byte_string(&[2; 32])),
        (5, &byte_string(&[3; 300])),
        (6, &byte_strings(&[&[4; 290]])),
    ]);
    assert_eq!(*request.encode().unwrap(), expected);
    assert_eq!(PqTransparentRequest::decode(&expected).unwrap(), request);

    let response = response();
    let expected = map(&[
        (2, &byte_string(&[1; 32])),
        (3, &byte_string(request.request_digest().as_bytes())),
        (4, &|e| {
            e.array(1).unwrap().array(2).unwrap().u32(0).unwrap();
            e.bytes(&[5; PQ_SIGNATURE_BYTES]).unwrap();
        }),
    ]);
    assert_eq!(*response.encode().unwrap(), expected);
    assert_eq!(PqTransparentResponse::decode(&expected).unwrap(), response);
}

#[test]
fn a_response_binds_to_every_field_of_its_request() {
    let base = request();
    let id = RequestId::new([1; 32]);
    let account = AccountCommitment::new([2; 32]);
    let build = PqTransparentRequest::new;
    let (pczt, funding) = (&[3; 300][..], &[4; 290][..]);
    let network = NetworkId::Testnet;
    let others = [
        build(RequestId::new([9; 32]), network, account, pczt, &[funding]),
        build(id, NetworkId::Mainnet, account, pczt, &[funding]),
        build(
            id,
            network,
            AccountCommitment::new([9; 32]),
            pczt,
            &[funding],
        ),
        build(id, network, account, &[3; 301], &[funding]),
        build(id, network, account, pczt, &[&[4; 291]]),
        // The same bytes split differently between the two fields.
        build(id, network, account, &[pczt, &[4]].concat(), &[&[4; 289]]),
    ];
    response().verify_binding(&base).unwrap();
    for other in others {
        let other = other.unwrap();
        assert_ne!(other.request_digest(), base.request_digest());
        assert_eq!(
            response().verify_binding(&other),
            Err(Error::RequestBindingMismatch)
        );
    }
}

#[test]
fn only_the_defined_request_keys_are_admitted() {
    let id = byte_string(&[1; 32]);
    let testnet = number(2);
    let account = byte_string(&[2; 32]);
    let pczt = byte_string(&[3; 4]);
    let funding = byte_strings(&[&[4; 4]]);
    let valid: [Entry<'_>; 5] = [
        (2, &id),
        (3, &testnet),
        (4, &account),
        (5, &pczt),
        (6, &funding),
    ];
    PqTransparentRequest::decode(&map(&valid)).unwrap();

    for missing in 0..valid.len() {
        let mut entries = valid.to_vec();
        entries.remove(missing);
        assert_eq!(
            PqTransparentRequest::decode(&map(&entries)),
            Err(Error::CborShape)
        );
    }
    // Information keys, which other families skip, are refused as well.
    for extra in [0, 1, 7, 19, 20, 21, 63, 64, 255] {
        let mut entries = valid.to_vec();
        entries.push((extra, &testnet));
        entries.sort_by_key(|(key, _)| *key);
        assert_eq!(
            PqTransparentRequest::decode(&map(&entries)),
            Err(Error::CborShape),
            "{extra}"
        );
    }
    for network in [0, 3, 255] {
        let network = number(network);
        let mut entries = valid.to_vec();
        entries[1] = (3, &network);
        assert!(matches!(
            PqTransparentRequest::decode(&map(&entries)),
            Err(Error::UnsupportedNetwork(_))
        ));
    }
    let short = byte_string(&[1; 31]);
    let mut entries = valid.to_vec();
    entries[0] = (2, &short);
    assert_eq!(
        PqTransparentRequest::decode(&map(&entries)),
        Err(Error::InvalidFixedLength { expected: 32 })
    );
    // A funding entry that is not a byte string.
    let wrong: &dyn Fn(&mut Encoder<&mut Vec<u8>>) = &|e| {
        e.array(1).unwrap().u8(1).unwrap();
    };
    let mut entries = valid.to_vec();
    entries[4] = (6, wrong);
    assert_eq!(
        PqTransparentRequest::decode(&map(&entries)),
        Err(Error::CborDecode)
    );
}

#[test]
fn malformed_bodies_are_refused() {
    let request = request().encode().unwrap();
    let response = response().encode().unwrap();
    for body in [&request, &response] {
        let decode = |bytes: &[u8]| {
            (
                PqTransparentRequest::decode(bytes).err(),
                PqTransparentResponse::decode(bytes).err(),
            )
        };
        // Neither family decodes as the other, with a byte more or any byte fewer.
        assert!(matches!(decode(body), (None, Some(_)) | (Some(_), None)));
        let long = [body.as_slice(), &[0]].concat();
        assert!(matches!(decode(&long), (Some(_), Some(_))));
        for length in 0..body.len() {
            assert!(matches!(decode(&body[..length]), (Some(_), Some(_))));
        }
    }
    // Indefinite map, repeated key, keys out of order, a padded integer.
    let mut indefinite = request.to_vec();
    indefinite[0] = 0xbf;
    assert_eq!(
        PqTransparentRequest::decode(&indefinite),
        Err(Error::IndefiniteCbor)
    );
    let id = byte_string(&[1; 32]);
    for keys in [[2, 2], [3, 2]] {
        let body = map(&[(keys[0], &id), (keys[1], &id)]);
        assert_eq!(
            PqTransparentRequest::decode(&body),
            Err(Error::NonCanonicalCbor)
        );
    }
    let padded = [&[0xa1, 0x18, 0x02][..], &[0x41, 0]].concat();
    assert_eq!(
        PqTransparentRequest::decode(&padded),
        Err(Error::NonCanonicalCbor)
    );
}

#[test]
fn sizes_and_counts_are_bounded() {
    let largest = vec![4; MAX_PQ_FUNDING_BYTES];
    let pczt = vec![3; MAX_PQ_PCZT_BYTES];
    let full = request_of(&pczt, &[&largest]).unwrap();
    let body = full.encode().unwrap();
    assert_eq!(PqTransparentRequest::decode(&body).unwrap(), full);

    assert_eq!(request_of(&[], &[&[4]]), Err(Error::EmptyPczt));
    assert_eq!(request_of(&[3], &[]), Err(Error::CborShape));
    assert_eq!(request_of(&[3], &[&[]]), Err(Error::CborShape));
    assert_eq!(
        request_of(&vec![3; MAX_PQ_PCZT_BYTES + 1], &[&[4]]),
        Err(Error::PcztTooLarge(MAX_PQ_PCZT_BYTES + 1))
    );
    assert_eq!(
        request_of(&[3], &[&vec![4; MAX_PQ_FUNDING_BYTES + 1]]),
        Err(Error::ResourceLimit)
    );
    assert_eq!(request_of(&[3], &[&[4], &[4]]), Err(Error::ResourceLimit));

    // The same bounds hold for bytes that this crate did not write.
    let decode = |pczt: &[u8], funding: &[&[u8]]| {
        PqTransparentRequest::decode(&map(&[
            (2, &byte_string(&[1; 32])),
            (3, &number(2)),
            (4, &byte_string(&[2; 32])),
            (5, &byte_string(pczt)),
            (6, &byte_strings(funding)),
        ]))
    };
    assert!(matches!(
        decode(&vec![3; MAX_PQ_PCZT_BYTES + 1], &[&[4]]),
        Err(Error::PcztTooLarge(_))
    ));
    assert_eq!(decode(&[3], &[]), Err(Error::CborShape));
    assert_eq!(decode(&[3], &[&[4], &[4]]), Err(Error::ResourceLimit));
    assert_eq!(
        decode(&[3], &[&vec![4; MAX_PQ_FUNDING_BYTES + 1]]),
        Err(Error::ResourceLimit)
    );
    assert!(matches!(
        PqTransparentRequest::decode(&vec![0; vault_protocol::MAX_ENVELOPE_BYTES + 1]),
        Err(Error::EnvelopeTooLarge(_))
    ));
}

#[test]
fn a_response_holds_exactly_one_exact_signature_for_input_zero() {
    for length in [0, 64, PQ_SIGNATURE_BYTES - 1, PQ_SIGNATURE_BYTES + 1] {
        assert_eq!(
            PqInputSignature::new(0, &vec![5; length]),
            Err(Error::InvalidFixedLength {
                expected: PQ_SIGNATURE_BYTES
            })
        );
    }
    assert_eq!(
        PqInputSignature::new(1, &[5; PQ_SIGNATURE_BYTES]),
        Err(Error::ResourceLimit)
    );
    assert_eq!(
        PqTransparentResponse::new(&request(), vec![]),
        Err(Error::ActionSignatureCount(0))
    );
    let signatures = |entries: &[(u32, usize)]| {
        PqTransparentResponse::decode(&map(&[
            (2, &byte_string(&[1; 32])),
            (3, &byte_string(&[6; 32])),
            (4, &|e| {
                e.array(entries.len() as u64).unwrap();
                for (index, length) in entries {
                    e.array(2).unwrap().u32(*index).unwrap();
                    e.bytes(&vec![5; *length]).unwrap();
                }
            }),
        ]))
    };
    signatures(&[(0, PQ_SIGNATURE_BYTES)]).unwrap();
    assert_eq!(signatures(&[]), Err(Error::ActionSignatureCount(0)));
    assert_eq!(
        signatures(&[(1, PQ_SIGNATURE_BYTES)]),
        Err(Error::ResourceLimit)
    );
    assert_eq!(
        signatures(&[(0, PQ_SIGNATURE_BYTES), (0, PQ_SIGNATURE_BYTES)]),
        Err(Error::ResourceLimit)
    );
    assert!(signatures(&[(0, 64)]).is_err());
}

#[test]
fn both_families_cross_the_ur_transport_and_no_other_reader_takes_them() {
    let (request, response) = (request(), response());
    let frames = |encoder: UrFragmentEncoder| -> Vec<String> {
        let mut encoder = encoder;
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect()
    };
    let out = frames(UrFragmentEncoder::for_pq_transparent_request(&request, 200).unwrap());
    let back = frames(UrFragmentEncoder::for_pq_transparent_response(&response, 400).unwrap());
    assert!(out.len() > 1 && back.len() > 1);

    let mut receiver = PqTransparentReassembler::requests(ReassemblyLifetime::Timed);
    let mut received = None;
    for frame in &out {
        assert_eq!(ur_message_type(frame), UrMessageType::PqRequest);
        if let PqTransparentReceiveStatus::Complete(message) =
            receiver.receive(frame, Duration::ZERO).unwrap()
        {
            received = Some(message);
        }
    }
    assert_eq!(received, Some(request));

    let mut receiver = PqTransparentReassembler::responses(ReassemblyLifetime::Timed);
    let mut received = None;
    for frame in &back {
        assert_eq!(ur_message_type(frame), UrMessageType::PqResponse);
        if let PqTransparentReceiveStatus::Complete(message) =
            receiver.receive(frame, Duration::ZERO).unwrap()
        {
            received = Some(message);
        }
    }
    assert_eq!(received, Some(response));

    let mut requests = PqTransparentReassembler::requests(ReassemblyLifetime::Untimed);
    assert_eq!(
        requests.receive(&back[0], Duration::ZERO),
        Err(Error::UnsupportedRequest)
    );
    assert_eq!(
        requests.receive("ur:vv-round-request/1-2/aa", Duration::ZERO),
        Err(Error::UnsupportedRequest)
    );
    for frame in [&out[0], &back[0]] {
        for mut reader in [UrReassembler::new(), UrReassembler::new_requests()] {
            assert_eq!(
                reader.receive(frame, Duration::ZERO),
                Err(Error::UnsupportedRequest)
            );
        }
        assert_eq!(
            SigningRoundRequestReassembler::new().receive(frame, Duration::ZERO),
            Err(Error::UnsupportedRequest)
        );
    }
    for kind in UrMessageType::PQ_TRANSPARENT {
        assert_eq!(
            Message::decode_for_ur_type(kind.as_str(), &[0xa0]),
            Err(Error::UnsupportedRequest)
        );
    }
}

#[test]
fn diagnostics_hold_no_transaction_bytes() {
    assert_eq!(
        format!("{:?}", request()),
        "PqTransparentRequest { network: Testnet, .. }"
    );
    assert!(!format!("{:?}", response()).contains("5, 5"));
}
