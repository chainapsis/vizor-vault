//! The post-quantum transparent request and response on the wire.

use std::time::Duration;

use minicbor::Encoder;
use vault_protocol::{
    AccountCommitment, ActionSignature, Error, Message, NetworkId, PoolId, ReassemblyLifetime,
    RequestId, UrFragmentEncoder, UrMessageType, UrReassembler,
    pq_transparent::{
        MAX_PQ_FUNDING_BYTES, MAX_PQ_INPUTS, MAX_PQ_PCZT_BYTES, MAX_PQ_TRANSPARENT_INPUTS,
        PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentReassembler, PqTransparentReceiveStatus,
        PqTransparentRequest, PqTransparentResponse,
    },
    signing_limits::{PQ_ENVELOPE_BYTES, PQ_RESPONSE, RESPONSE_FRAGMENT_BYTES},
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

/// A request that spends ordinary coins, which needs no funding transaction.
fn move_in_request() -> PqTransparentRequest {
    request_of(&[3; 300], &[]).unwrap()
}

fn transparent_signatures(count: u32) -> Vec<ActionSignature> {
    (0..count)
        .map(|action_index| ActionSignature {
            pool: PoolId::Transparent,
            action_index,
            signature: [5; 64].into(),
        })
        .collect()
}

fn move_in_response(count: u32) -> Result<PqTransparentResponse, Error> {
    let signatures = transparent_signatures(count);
    PqTransparentResponse::for_transparent_inputs(&move_in_request(), signatures)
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

/// Writes `[[pool, input_index, signature], ...]`.
fn pool_signatures<'a>(
    entries: &'a [(u8, u32, usize)],
) -> impl Fn(&mut Encoder<&mut Vec<u8>>) + 'a {
    move |e| {
        e.array(entries.len() as u64).unwrap();
        for (pool, index, length) in entries {
            e.array(3).unwrap().u8(*pool).unwrap().u32(*index).unwrap();
            e.bytes(&vec![5; *length]).unwrap();
        }
    }
}

#[test]
fn the_documented_move_in_maps_are_the_exact_encodings() {
    let request = move_in_request();
    let expected = map(&[
        (2, &byte_string(&[1; 32])),
        (3, &number(2)),
        (4, &byte_string(&[2; 32])),
        (5, &byte_string(&[3; 300])),
        (6, &byte_strings(&[])),
    ]);
    assert_eq!(*request.encode().unwrap(), expected);
    assert_eq!(PqTransparentRequest::decode(&expected).unwrap(), request);

    let response = move_in_response(2).unwrap();
    let expected = map(&[
        (2, &byte_string(&[1; 32])),
        (3, &byte_string(request.request_digest().as_bytes())),
        (5, &pool_signatures(&[(1, 0, 64), (1, 1, 64)])),
    ]);
    assert_eq!(*response.encode().unwrap(), expected);
    assert_eq!(PqTransparentResponse::decode(&expected).unwrap(), response);
    assert_eq!(response.transparent_signatures(), transparent_signatures(2));
    assert!(response.signatures().is_empty());
    response.verify_binding(&request).unwrap();
    // The same request with a funding transaction is another request.
    assert_eq!(
        response.verify_binding(&self::request()),
        Err(Error::RequestBindingMismatch)
    );

    for (count, bytes) in [(1, 142), (5, 418), (20, 1_453)] {
        let response = move_in_response(count).unwrap();
        assert_eq!(response.encode().unwrap().len(), bytes);
    }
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

    // Key 7 carries the linked TEX payment, and the request digest commits to it.
    let child = byte_string(&[7; 4]);
    let mut linked = valid.to_vec();
    linked.push((7, &child));
    let tex = PqTransparentRequest::decode(&map(&linked)).unwrap();
    assert_eq!(tex.tex_child(), Some(&[7; 4][..]));
    assert_ne!(
        tex.request_digest(),
        PqTransparentRequest::decode(&map(&valid))
            .unwrap()
            .request_digest()
    );
    let empty = byte_string(&[]);
    linked[5] = (7, &empty);
    assert_eq!(
        PqTransparentRequest::decode(&map(&linked)),
        Err(Error::EmptyPczt)
    );
    for missing in 0..valid.len() {
        let mut entries = valid.to_vec();
        entries.remove(missing);
        assert_eq!(
            PqTransparentRequest::decode(&map(&entries)),
            Err(Error::CborShape)
        );
    }
    // Information keys, which other families skip, are refused as well.
    for extra in [0, 1, 8, 19, 20, 21, 63, 64, 255] {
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
    assert_eq!(request_of(&[3], &[&[]]), Err(Error::CborShape));
    assert_eq!(
        request_of(&vec![3; MAX_PQ_PCZT_BYTES + 1], &[&[4]]),
        Err(Error::PcztTooLarge(MAX_PQ_PCZT_BYTES + 1))
    );
    assert_eq!(
        request_of(&[3], &[&vec![4; MAX_PQ_FUNDING_BYTES + 1]]),
        Err(Error::ResourceLimit)
    );
    request_of(&[3], &[&[4][..]; 16]).unwrap();
    assert_eq!(request_of(&[3], &[&[4][..]; 17]), Err(Error::ResourceLimit));
    // Each within its own limit, but not all in one message.
    let halves = vec![4; MAX_PQ_FUNDING_BYTES / 2];
    assert!(matches!(
        request_of(&pczt, &[&halves[..]; 5]),
        Err(Error::EnvelopeTooLarge(_))
    ));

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
    assert_eq!(decode(&[3], &[&[]]), Err(Error::CborShape));
    decode(&[3], &[&[4][..]; 16]).unwrap();
    assert_eq!(decode(&[3], &[&[4][..]; 17]), Err(Error::ResourceLimit));
    assert_eq!(
        decode(&[3], &[&vec![4; MAX_PQ_FUNDING_BYTES + 1]]),
        Err(Error::ResourceLimit)
    );
    assert!(matches!(
        PqTransparentRequest::decode(&vec![0; PQ_ENVELOPE_BYTES + 1]),
        Err(Error::EnvelopeTooLarge(_))
    ));
}

#[test]
fn a_response_holds_one_exact_signature_for_each_input() {
    for length in [0, 64, PQ_SIGNATURE_BYTES - 1, PQ_SIGNATURE_BYTES + 1] {
        assert_eq!(
            PqInputSignature::new(0, &vec![5; length]),
            Err(Error::InvalidFixedLength {
                expected: PQ_SIGNATURE_BYTES
            })
        );
    }
    assert_eq!(
        PqInputSignature::new(16, &[5; PQ_SIGNATURE_BYTES]),
        Err(Error::ResourceLimit)
    );
    assert_eq!(
        PqTransparentResponse::new(&request(), vec![]),
        Err(Error::ActionSignatureCount(0))
    );
    let of = |indices: &[u32]| {
        let signature = |index: &u32| PqInputSignature::new(*index, &[5; PQ_SIGNATURE_BYTES]);
        let signatures = indices.iter().map(signature).collect::<Result<_, _>>();
        PqTransparentResponse::new(&request(), signatures?)
    };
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
    let exact = |indices: &[u32]| {
        let entries: Vec<_> = indices.iter().map(|i| (*i, PQ_SIGNATURE_BYTES)).collect();
        signatures(&entries)
    };
    for (indices, bytes) in [(&[0][..], 7_890), (&[0, 1], 15_707), (&[0, 1, 2], 23_524)] {
        let body = of(indices).unwrap().encode().unwrap();
        assert_eq!(body.len(), bytes);
        let decoded = PqTransparentResponse::decode(&body).unwrap();
        assert_eq!(decoded, of(indices).unwrap());
        let signed = decoded.signatures().iter().map(|value| value.input_index());
        assert_eq!(signed.collect::<Vec<_>>(), indices);
        exact(indices).unwrap();
    }
    for indices in [&[1][..], &[0, 0], &[1, 0], &[0, 2], &[0, 1, 1], &[1, 2]] {
        assert_eq!(of(indices), Err(Error::NonCanonicalActionOrder));
        assert_eq!(exact(indices), Err(Error::NonCanonicalActionOrder));
    }
    assert_eq!(exact(&[]), Err(Error::ActionSignatureCount(0)));
    assert_eq!(exact(&[16]), Err(Error::ResourceLimit));
    assert_eq!(
        exact(&(0..17).collect::<Vec<_>>()),
        Err(Error::EnvelopeTooLarge(132_962))
    );
    assert!(signatures(&[(0, 64)]).is_err());
}

#[test]
fn a_response_signs_post_quantum_or_ordinary_inputs_or_a_linked_pair() {
    let id = byte_string(&[1; 32]);
    let digest = byte_string(&[6; 32]);
    let pq: &dyn Fn(&mut Encoder<&mut Vec<u8>>) = &|e| {
        e.array(1).unwrap().array(2).unwrap().u32(0).unwrap();
        e.bytes(&[5; PQ_SIGNATURE_BYTES]).unwrap();
    };
    let ordinary = pool_signatures(&[(1, 0, 64)]);
    let decode = |entries: &[Entry<'_>]| PqTransparentResponse::decode(&map(entries));
    decode(&[(2, &id), (3, &digest), (4, pq)]).unwrap();
    decode(&[(2, &id), (3, &digest), (5, &ordinary)]).unwrap();
    // A linked TEX response: A's post-quantum inputs and B's single ordinary input.
    let linked = decode(&[(2, &id), (3, &digest), (4, pq), (5, &ordinary)]).unwrap();
    assert_eq!(
        (
            linked.signatures().len(),
            linked.transparent_signatures().len()
        ),
        (1, 1)
    );
    let two = pool_signatures(&[(1, 0, 64), (1, 1, 64)]);
    assert_eq!(
        decode(&[(2, &id), (3, &digest), (4, pq), (5, &two)]),
        Err(Error::ActionSignatureCount(2))
    );
    let refused: [&[Entry<'_>]; 7] = [
        &[(2, &id), (3, &digest)],
        // One kind under the key of the other.
        &[(2, &id), (3, &digest), (4, &ordinary)],
        &[(2, &id), (3, &digest), (5, pq)],
        // Undefined keys.
        &[(1, &id), (2, &id), (3, &digest), (5, &ordinary)],
        &[(2, &id), (3, &digest), (5, &ordinary), (6, &id)],
        &[(2, &id), (3, &digest), (4, pq), (5, &ordinary), (6, &id)],
        &[(2, &id), (3, &digest), (5, &ordinary), (20, &id)],
    ];
    for entries in refused {
        assert_eq!(decode(entries), Err(Error::CborShape));
    }
}

#[test]
fn ordinary_signatures_are_one_per_input_in_order() {
    assert_eq!(move_in_response(0), Err(Error::ActionSignatureCount(0)));
    move_in_response(MAX_PQ_TRANSPARENT_INPUTS as u32).unwrap();
    assert_eq!(move_in_response(21), Err(Error::ActionSignatureCount(21)));

    let decode = |entries: &[(u8, u32, usize)]| {
        PqTransparentResponse::decode(&map(&[
            (2, &byte_string(&[1; 32])),
            (3, &byte_string(&[6; 32])),
            (5, &pool_signatures(entries)),
        ]))
    };
    let count = |count: u32| (0..count).map(|index| (1, index, 64)).collect::<Vec<_>>();
    decode(&count(20)).unwrap();
    // A malformed first signature must not be parsed before the family cap.
    for n in [21, 64] {
        let mut entries = count(n);
        entries[0].2 = 63;
        assert_eq!(
            decode(&entries),
            Err(Error::ActionSignatureCount(n as usize))
        );
    }
    for (entries, expected) in [
        (count(0), Error::ActionSignatureCount(0)),
        (count(21), Error::ActionSignatureCount(21)),
        (count(65), Error::ResourceLimit),
        (vec![(0, 0, 64)], Error::UnsupportedPool(0)),
        (vec![(3, 0, 64)], Error::UnsupportedPool(3)),
        (vec![(1, 0, 64), (4, 1, 64)], Error::UnsupportedPool(4)),
        (vec![(1, 1, 64)], Error::NonCanonicalActionOrder),
        (vec![(1, 0, 64), (1, 2, 64)], Error::NonCanonicalActionOrder),
        (vec![(1, 1, 64), (1, 0, 64)], Error::NonCanonicalActionOrder),
        (
            vec![(1, 0, 64), (1, 0, 64)],
            Error::DuplicateActionSignature {
                pool: PoolId::Transparent,
                action_index: 0,
            },
        ),
        (vec![(1, 0, 63)], Error::InvalidFixedLength { expected: 64 }),
        (vec![(1, 0, 65)], Error::InvalidFixedLength { expected: 64 }),
    ] {
        assert_eq!(decode(&entries), Err(expected), "{entries:?}");
    }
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
    assert!(!format!("{:?}", move_in_response(2).unwrap()).contains("5, 5"));
}

/// The primary frames that one repair frame mixes, as the receiver's upstream decoder
/// derives them from its sequence number and checksum.
fn mixed_pieces(fragment: &str) -> Vec<usize> {
    let (_, cbor) = ur::decode(fragment).unwrap();
    minicbor::decode::<ur::fountain::Part>(&cbor)
        .unwrap()
        .indexes()
}

#[test]
fn every_response_sequence_is_the_upstream_part() {
    let response = response();
    let body = response.encode().unwrap();
    let kind = UrMessageType::PqResponse.as_str();
    let mut encoder = UrFragmentEncoder::for_pq_transparent_response(&response, 600).unwrap();
    assert_eq!(encoder.fragment_count(), 14);
    let mut upstream = ur::Encoder::new(&body, 600, kind).unwrap();
    for sequence in 1..=vault_protocol::MAX_SEQUENCE_NUMBER {
        assert_eq!(
            encoder.fragment_with_sequence(sequence).unwrap(),
            upstream.next_part().unwrap(),
            "sequence {sequence}"
        );
    }
    for sequence in [0, vault_protocol::MAX_SEQUENCE_NUMBER + 1] {
        assert_eq!(
            encoder.fragment_with_sequence(sequence),
            Err(Error::SequenceNumberLimit(sequence))
        );
    }
    // Once its cycle is emitted, the encoder has erased the payload.
    for _ in 0..2 * 14 {
        encoder.next_fragment().unwrap();
    }
    assert_eq!(
        encoder.fragment_with_sequence(1),
        Err(Error::EncoderExhausted)
    );

    // Requests have no repair schedule.
    let request = UrFragmentEncoder::for_pq_transparent_request(&request(), 600).unwrap();
    assert_eq!(
        request.fragment_with_sequence(1),
        Err(Error::UnsupportedRequest)
    );
    assert_eq!(request.repair_tail(1), Err(Error::UnsupportedRequest));
}

#[test]
fn the_repair_interval_is_a_seventh_of_the_cycle_and_at_least_two() {
    for count in 1..=vault_protocol::MAX_FRAGMENT_COUNT as usize {
        let rounded = (count as f64 / 7.0).round() as usize;
        assert_eq!(vault_protocol::repair_interval(count), rounded.max(2));
    }
    assert_eq!(vault_protocol::repair_interval(14), 2);
    assert_eq!(vault_protocol::repair_interval(27), 4);
    assert_eq!(vault_protocol::repair_interval(40), 6);
    // Whole groups of one primary frame and the repair frames after it, within the budget.
    assert_eq!(vault_protocol::repair_tail_len(14, 123), 246);
    assert_eq!(vault_protocol::repair_tail_len(22, 42), 63);
    assert_eq!(vault_protocol::repair_tail_len(22, 1), 0);
    assert_eq!(vault_protocol::repair_tail_len(1, 256), 0);
    // No more repair frames than the sequence numbers after the cycle.
    assert_eq!(vault_protocol::repair_tail_len(14, usize::MAX), 1010 * 2);
    assert_eq!(vault_protocol::repair_tail_len(1024, 256), 0);
}

/// Checks a repair tail against the rule, from the pieces that the receiver derives: every
/// interval-th frame the next primary frame, and between them the remaining 3-to-5-piece frame
/// with the smallest coverage per piece (the first on a tie), then the others in order.
/// Returns the pool size.
fn assert_balanced_tail(encoder: &UrFragmentEncoder, budget: usize) -> usize {
    let count = encoder.fragment_count();
    let interval = vault_protocol::repair_interval(count);
    let tail = encoder.repair_tail(budget).unwrap();
    assert_eq!(tail.len(), vault_protocol::repair_tail_len(count, budget));
    assert_eq!(tail, encoder.repair_tail(budget).unwrap());

    let pieces = |sequence: u32| mixed_pieces(&encoder.fragment_with_sequence(sequence).unwrap());
    let (mut pool, rest): (Vec<_>, Vec<_>) = (count as u32 + 1
        ..=vault_protocol::MAX_SEQUENCE_NUMBER)
        .map(|sequence| (sequence, pieces(sequence)))
        .partition(|(_, pieces)| (3..=5).contains(&pieces.len()));
    let pool_size = pool.len();
    let mut rest = rest.into_iter().map(|(sequence, _)| sequence);
    let mut mixed = vec![0_usize; count];
    let mut repairs = Vec::new();
    for (position, sequence) in tail.iter().enumerate() {
        if position % interval == 0 {
            // The next primary frame in cycle order.
            assert_eq!(*sequence as usize, position / interval % count + 1);
            continue;
        }
        let expected = if pool.is_empty() {
            rest.next().unwrap()
        } else {
            let score = |pieces: &[usize]| {
                pieces.iter().map(|piece| mixed[*piece]).sum::<usize>() as f64 / pieces.len() as f64
            };
            let best = pool
                .iter()
                .map(|(_, pieces)| score(pieces))
                .fold(f64::INFINITY, f64::min);
            let chosen = pool
                .iter()
                .position(|(_, pieces)| score(pieces) == best)
                .unwrap();
            let (expected, chosen_pieces) = pool.remove(chosen);
            for piece in chosen_pieces {
                mixed[piece] += 1;
            }
            expected
        };
        assert_eq!(*sequence, expected, "position {position}");
        repairs.push(*sequence);
    }
    let shown = repairs.len();
    assert!(shown <= budget);
    repairs.sort_unstable();
    repairs.dedup();
    assert_eq!(repairs.len(), shown);
    // The schedule spreads coverage: every primary frame is mixed into a repair frame.
    assert!(mixed.iter().all(|times| *times > 0));
    pool_size
}

#[test]
fn the_repair_tail_balances_low_degree_repair_frames_between_primary_frames() {
    let response = response();
    // One signature as displayed: 14 frames, one primary frame in every two, and the budget
    // left after reserving two passes through the cycles of 14, 40 and 79 frames.
    let encoder = UrFragmentEncoder::for_pq_transparent_response(&response, 600).unwrap();
    assert_eq!(encoder.fragment_count(), 14);
    let budget = vault_protocol::signing_response_repair_budget(14, &[40, 79]).unwrap();
    assert!(assert_balanced_tail(&encoder, budget) > budget);

    // Twenty frames, one primary frame in every three; then with every sequence number
    // after the cycle, so that the low-degree pool runs out and the rest follow in order.
    let encoder = UrFragmentEncoder::for_pq_transparent_response(&response, 400).unwrap();
    assert_eq!(encoder.fragment_count(), 20);
    assert_eq!(vault_protocol::repair_interval(20), 3);
    assert_balanced_tail(&encoder, 256 - 20);
    let pool = assert_balanced_tail(&encoder, usize::MAX);
    assert!(pool < 1024 - 20);
    let all = encoder.repair_tail(usize::MAX).unwrap();
    assert_eq!(all.len(), (1024 - 20) / 2 * 3);
    let mut repairs: Vec<u32> = all.iter().copied().filter(|s| *s > 20).collect();
    repairs.sort_unstable();
    assert_eq!(repairs, (21..=1024).collect::<Vec<_>>());
}

fn linked_request(
    parent: &[u8],
    funding: &[&[u8]],
    child: &[u8],
) -> Result<PqTransparentRequest, Error> {
    PqTransparentRequest::linked_tex(
        RequestId::new([1; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([2; 32]),
        parent,
        funding,
        child,
    )
}

fn child_signature() -> Vec<ActionSignature> {
    vec![ActionSignature {
        pool: PoolId::Transparent,
        action_index: 0,
        signature: [6; 64].into(),
    }]
}

#[test]
fn linked_pair_shares_the_pczt_budget_and_the_envelope() {
    let parent = vec![0; MAX_PQ_PCZT_BYTES - 1];
    let alone = linked_request(&parent, &[], &[1]).unwrap();
    assert!(matches!(
        linked_request(&parent, &[], &[1, 2]),
        Err(Error::PcztTooLarge(_))
    ));
    let full = vec![0; MAX_PQ_FUNDING_BYTES];
    let rest = vec![0; PQ_ENVELOPE_BYTES - 2 * full.len() - alone.encode().unwrap().len() - 9];
    let fits = linked_request(&parent, &[&full, &full, &rest], &[1]).unwrap();
    assert_eq!(fits.encode().unwrap().len(), PQ_ENVELOPE_BYTES);
    let mut extra = rest;
    extra.push(0);
    assert!(matches!(
        linked_request(&parent, &[&full, &full, &extra], &[1]),
        Err(Error::EnvelopeTooLarge(_))
    ));
}

#[test]
fn one_linked_response_signs_both_and_binds_only_a_linked_request() {
    let linked = linked_request(&[3; 300], &[&[4; 290]], &[7; 200]).unwrap();
    let pq = |count: u32| -> Vec<_> {
        (0..count)
            .map(|index| PqInputSignature::new(index, &[5; PQ_SIGNATURE_BYTES]).unwrap())
            .collect()
    };
    // B's signature adds 71 bytes to A's response: 7,961 for one Bonsai input and
    // 125,216 for the most, within the post-quantum envelope.
    for (inputs, bytes, frames) in [(1, 7_890, 14), (MAX_PQ_INPUTS as u32, 125_145, 209)] {
        let standalone = PqTransparentResponse::new(&request(), pq(inputs)).unwrap();
        assert_eq!(standalone.encode().unwrap().len(), bytes);
        let response =
            PqTransparentResponse::for_linked_tex(&linked, pq(inputs), child_signature()).unwrap();
        let encoded = response.encode().unwrap();
        assert_eq!(encoded.len(), bytes + 71);
        assert!(encoded.len() <= PQ_RESPONSE.bytes);
        let encoder =
            UrFragmentEncoder::for_pq_transparent_response(&response, RESPONSE_FRAGMENT_BYTES)
                .unwrap();
        assert_eq!(encoder.fragment_count(), frames);
        assert!(frames <= PQ_RESPONSE.frames);
        assert_eq!(PqTransparentResponse::decode(&encoded).unwrap(), response);
        response.verify_binding(&linked).unwrap();
        assert_eq!(
            response.verify_binding(&request()),
            Err(Error::RequestBindingMismatch)
        );
    }
    // A response that signs only A, or only B, does not answer the linked request.
    for partial in [
        PqTransparentResponse::new(&linked, pq(1)).unwrap(),
        PqTransparentResponse::for_transparent_inputs(&linked, child_signature()).unwrap(),
    ] {
        assert_eq!(
            partial.verify_binding(&linked),
            Err(Error::RequestBindingMismatch)
        );
    }
    assert_eq!(
        PqTransparentResponse::for_linked_tex(&request(), pq(1), child_signature()),
        Err(Error::CborShape)
    );
    let mut two = child_signature();
    two.extend(child_signature().into_iter().map(|mut value| {
        value.action_index = 1;
        value
    }));
    assert_eq!(
        PqTransparentResponse::for_linked_tex(&linked, pq(1), two),
        Err(Error::ActionSignatureCount(2))
    );
}
