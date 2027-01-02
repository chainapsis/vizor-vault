#[path = "support/protobuf.rs"]
mod proto;
use std::{fs, path::Path, time::Duration};
use vizor_vault_protocol::{
    AccountExport, Error, Message, MessageKind, NetworkId, QrFrameEncoder, QrReassembler,
    ReceiveStatus, SeedFingerprint,
    pq_keys::{ACCOUNT_QR_PQ_KEYS, AccountPqKeys, MAX_PQ_KEYS, PQ_PUBLIC_KEY_BYTES},
};

fn account_body(network: NetworkId, named: bool) -> Vec<u8> {
    let account = AccountExport::new(
        network,
        0,
        SeedFingerprint([0x51; 32]),
        "uview1public-wallet-start-fixture".to_owned(),
    )
    .unwrap()
    .with_display_name(named.then(|| "Public fixture".to_owned()))
    .unwrap();
    Message::AccountExport(account).encode().unwrap()
}

fn decode(bytes: &[u8]) -> Result<Message, Error> {
    Message::decode_for_kind(MessageKind::Account, bytes)
}

#[test]
fn fingerprint_round_trips_outside_account_identity() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let body = account_body(network, false);
        let original = account(decode(&body).unwrap());
        let mut changed = original.clone();
        changed.seed_fingerprint = SeedFingerprint([0x52; 32]);
        let encoded = Message::AccountExport(changed).encode().unwrap();
        assert_ne!(body, encoded);
        let decoded = account(decode(&encoded).unwrap());
        assert_eq!(original, decoded);
        assert_eq!(decoded.seed_fingerprint, SeedFingerprint([0x52; 32]));
        assert!(!original.same_account_and_fingerprint(&decoded));
        assert!(original.same_account_and_fingerprint(&original));
        let mut different = original.clone();
        different.account_commitment.0[0] ^= 1;
        assert_ne!(original, different);
        assert!(!original.same_account_and_fingerprint(&different));
    }
}

#[test]
fn account_index_is_checked_on_import_and_reencoding() {
    let mut bytes = account_body(NetworkId::Testnet, false);
    let Message::AccountExport(mut export) = decode(&bytes).unwrap() else {
        panic!()
    };
    assert_eq!(export.checked_index().unwrap().value(), 0);
    assert_eq!(
        Message::AccountExport(export.clone()).encode().unwrap(),
        bytes
    );
    export.account_index = 1;
    assert!(matches!(
        Message::AccountExport(export).encode(),
        Err(Error::InvalidAccountIndex(1))
    ));
    bytes.splice(2..2, [24, 1]);
    assert!(matches!(decode(&bytes), Err(Error::InvalidAccountIndex(1))));
}

#[test]
fn single_account_producers_match_the_receiver_data_limit() {
    // The Protobuf body reserves 633 bytes for all fields except the UFVK.
    for ufvk_bytes in [903usize, 904] {
        let message = Message::AccountExport(
            AccountExport::new(
                NetworkId::Testnet,
                0,
                SeedFingerprint([0x51; 32]),
                format!("uview1{}", "a".repeat(ufvk_bytes - 6)),
            )
            .unwrap()
            .with_display_name(Some("n".repeat(64)))
            .unwrap()
            .with_pq_keys(Some(keys(10))),
        );
        let body = message.encode().unwrap();
        assert_eq!(body.len(), ufvk_bytes + 633);
        assert_eq!(decode(&body).unwrap().encode().unwrap(), body);
        for producer in [
            QrFrameEncoder::for_account(&message),
            QrFrameEncoder::from_encoded_message(MessageKind::Account, &body, 600),
            QrFrameEncoder::new(&message, 600),
        ] {
            if ufvk_bytes == 904 {
                assert_eq!(producer.map(|_| ()), Err(Error::FragmentDataLimit(1538)));
            } else {
                let mut encoder = producer.unwrap();
                assert_eq!(encoder.fragment_count(), 1);
                let frame = encoder.next_frame().unwrap();
                assert_eq!(
                    vizor_vault_protocol::frame_kind(&frame),
                    MessageKind::Account
                );
                assert!(matches!(
                    QrReassembler::new_untimed().receive(&frame, Duration::ZERO),
                    Ok(ReceiveStatus::Complete(_))
                ));
            }
        }
        for count in [2usize, 4, 8] {
            let mut encoder =
                QrFrameEncoder::for_account_multipart(&message, body.len().div_ceil(count))
                    .unwrap();
            assert_eq!(encoder.fragment_count(), count);
            let mut receiver = QrReassembler::new_untimed();
            let mut complete = None;
            for _ in 0..count {
                let frame = encoder.next_frame().unwrap();
                if let ReceiveStatus::Complete(decoded) =
                    receiver.receive(&frame, Duration::ZERO).unwrap()
                {
                    complete = Some(decoded);
                }
            }
            assert_eq!(complete.unwrap().encode().unwrap(), body);
        }
    }
}

fn fixture(name: &str) -> Vec<u8> {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1/account-export")
        .join(format!("{name}.hex"));
    let text = fs::read_to_string(path).unwrap();
    let text = text.trim();
    assert_eq!(text.len() % 2, 0);
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap())
        .collect()
}

#[test]
fn accounts_encode_exactly_as_recorded() {
    for (network, named, vector) in [
        (NetworkId::Mainnet, false, "mainnet"),
        (NetworkId::Mainnet, true, "mainnet-named"),
        (NetworkId::Testnet, false, "testnet"),
    ] {
        let original = fixture(vector);
        assert_eq!(account_body(network, named), original);
        assert_eq!(decode(&original).unwrap().encode().unwrap(), original);
    }
}

#[test]
fn undeclared_account_information_is_rejected_at_the_qr_boundary() {
    assert!(decode(&fixture("mainnet-named-former-start-height")).is_err());
    let mut body = fixture("mainnet-named");
    proto::field(&mut body, 22, b"x");
    assert!(QrFrameEncoder::from_encoded_message(MessageKind::Account, &body, 600).is_err());
}

fn receive(frame: &[u8]) -> Message {
    let ReceiveStatus::Complete(msg) = QrReassembler::new_for(MessageKind::Account)
        .receive(frame, Duration::ZERO)
        .unwrap()
    else {
        panic!("single frame did not complete")
    };
    msg
}

fn account(message: Message) -> AccountExport {
    let Message::AccountExport(account) = message else {
        panic!("the body is an account")
    };
    account
}

fn keys(count: usize) -> AccountPqKeys {
    AccountPqKeys::new(
        (0..count)
            .map(|index| [index as u8 + 1; PQ_PUBLIC_KEY_BYTES])
            .collect(),
    )
    .unwrap()
    .with_binding_signature([0x42; 64])
}

// Structural parser vector only. The hand-written key-23 fixture remains
// an independent negative control for a missing signature.
fn paired_fixture() -> Vec<u8> {
    let mut body = fixture("testnet-quantum-storage");
    assert_eq!(decode(&body), Err(Error::InvalidProtobuf));
    body.extend([0xc2, 1, 64]);
    body.extend([0x42; 64]);
    body
}

#[test]
fn binding_is_required_in_both_directions_and_has_exact_width() {
    let base = account(decode(&fixture("testnet")).unwrap());
    let unsigned = AccountPqKeys::new(vec![[1; 40]]).unwrap();
    assert!(unsigned.binding_signature().is_none());
    assert_eq!(
        Message::AccountExport(base.with_pq_keys(Some(unsigned))).encode(),
        Err(Error::InvalidProtobuf)
    );
    let mut orphan = fixture("testnet");
    orphan.extend([0xc2, 1, 64]);
    orphan.extend([0x42; 64]);
    assert_eq!(decode(&orphan), Err(Error::InvalidProtobuf));
    for len in [63, 65] {
        let mut body = fixture("testnet-quantum-storage");
        body.extend([0xc2, 1, len]);
        body.extend(vec![0x42; usize::from(len)]);
        assert_eq!(
            decode(&body),
            Err(Error::InvalidFixedLength { expected: 64 })
        );
    }
}

#[test]
fn binding_digest_covers_the_canonical_value_without_either_field_tag() {
    use sha2::{Digest, Sha256};
    let base = account(decode(&fixture("testnet")).unwrap());
    let mut hash = Sha256::new();
    hash.update(concat!("vizor-vault/", "account-pq-keys/v1\0"));
    hash.update(base.account_commitment.as_bytes());
    hash.update(value(&[(1, 1), (2, 0), (3, 0)], &[&[1; 40], &[2; 40]]));
    let expected: [u8; 32] = hash.finalize().into();
    assert!(keys(2).binding_digest(&base.account_commitment).unwrap() == expected);
}

/// An account QR with public keys for Quantum storage.
#[test]
fn an_account_qr_with_quantum_storage_keys_is_the_same_account() {
    let with_keys = paired_fixture();
    let current = fixture("testnet");
    let frame = QrFrameEncoder::for_account(&decode(&with_keys).unwrap())
        .unwrap()
        .next_frame()
        .unwrap();
    let mut receiver = QrReassembler::new_for(MessageKind::Account);
    let ReceiveStatus::Complete(Message::AccountExport(received)) =
        receiver.receive(&frame, Duration::ZERO).unwrap()
    else {
        panic!("the fixture is one account QR")
    };
    let expected = account(decode(&current).unwrap());
    assert!(expected.pq_keys.is_none());
    assert_eq!(received, expected);
    assert_eq!(received.account_commitment, expected.account_commitment);
    assert_eq!(received.display_name, expected.display_name);
    let keys = received.pq_keys.as_ref().unwrap();
    assert!(keys.binding_signature() == Some(&[0x42; 64]));
    assert_eq!(keys.public_keys(), [[0x5a; 40], [0xa5; 40]]);
    assert_eq!(
        (keys.scheme(), keys.profile(), keys.start_index()),
        (1, 0, 0)
    );
    // Its exact bytes come back, and without the keys it is today's account QR.
    assert_eq!(
        Message::AccountExport(received.clone()).encode().unwrap(),
        with_keys
    );
    assert_eq!(
        Message::AccountExport(received.with_pq_keys(None))
            .encode()
            .unwrap(),
        current
    );
}

#[test]
fn quantum_storage_keys_round_trip_after_the_display_name() {
    let base = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint([0x51; 32]),
        "uview1public-wallet-start-fixture".to_owned(),
    )
    .unwrap();
    for named in [false, true] {
        let named = base
            .clone()
            .with_display_name(named.then(|| "Public fixture".to_owned()))
            .unwrap();
        let without = Message::AccountExport(named.clone()).encode().unwrap();
        for count in [1, usize::from(ACCOUNT_QR_PQ_KEYS), MAX_PQ_KEYS] {
            let with = named.clone().with_pq_keys(Some(keys(count)));
            let bytes = Message::AccountExport(with.clone()).encode().unwrap();
            let nested = 2 + 42 * count;
            assert_eq!(
                bytes.len(),
                without.len() + 2 + proto::varint(nested as u64).len() + nested + 67
            );
            assert!(bytes.starts_with(&without));
            assert_eq!(&bytes[without.len()..][..2], &[0xba, 1]);
            let decoded = account(decode(&bytes).unwrap());
            // Equality ignores the keys, so the bytes and the keys are compared too.
            assert_eq!(decoded, with);
            assert_eq!(
                decoded.pq_keys.as_ref().unwrap().public_keys(),
                keys(count).public_keys()
            );
            assert_eq!(Message::AccountExport(decoded).encode().unwrap(), bytes);
            let mut encoder =
                QrFrameEncoder::from_encoded_message(MessageKind::Account, &bytes, 100).unwrap();
            assert_eq!(
                receive(&encoder.next_frame().unwrap()).encode().unwrap(),
                bytes
            );
        }
    }
    assert_eq!(ACCOUNT_QR_PQ_KEYS, 1);
    for count in [0, MAX_PQ_KEYS + 1] {
        assert_eq!(
            AccountPqKeys::new(vec![[1; PQ_PUBLIC_KEY_BYTES]; count]),
            Err(Error::InvalidProtobuf)
        );
    }
    assert_eq!(format!("{:?}", keys(2)), "AccountPqKeys { count: 2, .. }");
}

/// The testnet account with `value` written as its key 23.
fn with_key_23(value: &[u8]) -> Vec<u8> {
    let mut body = fixture("testnet");
    proto::field(&mut body, 23, value);
    proto::field(&mut body, 24, &[0x42; 64]);
    body
}
fn value(fields: &[(u8, u64)], keys: &[&[u8]]) -> Vec<u8> {
    let mut out = vec![];
    for &(id, n) in fields {
        if n != 0 {
            out.push(id << 3);
            out.extend(proto::varint(n));
        }
    }
    for key in keys {
        proto::field(&mut out, 4, key);
    }
    out
}

#[test]
fn quantum_storage_keys_are_validated_strictly() {
    let key: &[u8] = &[7; PQ_PUBLIC_KEY_BYTES];
    let good = [(1, 1), (2, 0), (3, 0)];
    let decoded = account(decode(&with_key_23(&value(&good, &[key, key]))).unwrap());
    assert_eq!(decoded.pq_keys.as_ref().unwrap().public_keys().len(), 2);
    for (fields, error) in [
        // Another scheme, profile or first index.
        ([(1, 2), (2, 0), (3, 0)], Error::InvalidProtobuf),
        ([(1, 0), (2, 0), (3, 0)], Error::InvalidProtobuf),
        ([(1, 1), (2, 1), (3, 0)], Error::InvalidProtobuf),
        ([(1, 1), (2, 0), (3, 1)], Error::InvalidProtobuf),
        ([(1, 1), (2, 0), (3, 1 << 32)], Error::InvalidProtobuf),
        // Another key in a field's place.
        ([(0, 1), (2, 0), (3, 0)], Error::InvalidProtobuf),
    ] {
        assert_eq!(decode(&with_key_23(&value(&fields, &[key]))), Err(error));
    }
    // A missing or an extra field.
    assert_eq!(
        decode(&with_key_23(&value(&good[1..], &[key]))),
        Err(Error::InvalidProtobuf)
    );
    let mut extra = value(&good, &[key]);
    extra.extend([40, 1]);
    assert_eq!(decode(&with_key_23(&extra)), Err(Error::InvalidProtobuf));
    // From none to more keys than a request may ask for.
    assert_eq!(
        decode(&with_key_23(&value(&good, &[]))),
        Err(Error::InvalidProtobuf)
    );
    decode(&with_key_23(&value(&good, &[key; MAX_PQ_KEYS]))).unwrap();
    assert_eq!(
        decode(&with_key_23(&value(&good, &[key; MAX_PQ_KEYS + 1]))),
        Err(Error::ResourceLimit)
    );
    for length in [0, 39, 41] {
        assert_eq!(
            decode(&with_key_23(&value(&good, &[&vec![7; length]]))),
            Err(Error::InvalidFixedLength {
                expected: PQ_PUBLIC_KEY_BYTES
            })
        );
    }
    // Wrong wire type, duplicate scheme, reversed fields and explicit default.
    for prefix in [
        vec![8, 1, 32, 0],
        vec![8, 1, 8, 1],
        vec![16, 1, 8, 1],
        vec![8, 1, 16, 0],
    ] {
        let mut malformed = prefix;
        proto::field(&mut malformed, 4, key);
        assert!(decode(&with_key_23(&malformed)).is_err());
    }
}

#[test]
fn all_account_densities_carry_the_same_canonical_body() {
    for bytes in [fixture("mainnet-named"), paired_fixture()] {
        densities_carry_the_same_canonical_body(bytes);
    }
}

fn densities_carry_the_same_canonical_body(bytes: Vec<u8>) {
    let message = decode(&bytes).unwrap();
    let mut default = QrFrameEncoder::for_account(&message).unwrap();
    let single = default.next_frame().unwrap();
    assert!(receive(&single).encode().unwrap() == bytes);

    let collect = |mut encoder: QrFrameEncoder| {
        (0..encoder.fragment_count())
            .map(|_| encoder.next_frame().unwrap())
            .collect::<Vec<_>>()
    };
    let half = bytes.len().div_ceil(2);
    let levels = [half, half.div_ceil(2)].map(|piece_size| {
        collect(QrFrameEncoder::for_account_multipart(&message, piece_size).unwrap())
    });
    assert_eq!(levels[0].len(), 2);
    assert_eq!(levels[1].len(), 4);
    for (level, target) in levels.iter().enumerate() {
        let other = &levels[1 - level];
        for partial in 1..other.len() {
            let mut receiver = QrReassembler::new_for(MessageKind::Account);
            for frame in &other[..partial] {
                assert!(matches!(
                    receiver.receive(frame, Duration::ZERO).unwrap(),
                    ReceiveStatus::Incomplete { .. }
                ));
            }
            let retained = partial * 8 / other.len();
            for (index, frame) in target.iter().enumerate() {
                let end = (index + 1) * 8 / target.len();
                let result = receiver.receive(frame, Duration::ZERO).unwrap();
                if end == 8 {
                    let ReceiveStatus::Complete(actual) = result else {
                        panic!("account did not complete")
                    };
                    assert!(actual.encode().unwrap() == bytes);
                } else if end <= retained {
                    assert_eq!(
                        result,
                        ReceiveStatus::Duplicate {
                            unique_fragments: retained,
                            expected_fragments: 8
                        }
                    );
                } else {
                    assert_eq!(
                        result,
                        ReceiveStatus::Incomplete {
                            unique_fragments: end,
                            expected_fragments: 8
                        }
                    );
                }
            }
        }
        let mut receiver = QrReassembler::new_for(MessageKind::Account);
        receiver.receive(&target[0], Duration::ZERO).unwrap();
        assert_eq!(
            receiver.receive(&single, Duration::ZERO),
            Err(Error::MixedSession)
        );
    }
}

#[test]
fn shielded_keys_are_canonical_independent_and_outside_account_identity() {
    let mut nested = vec![8, 1];
    proto::field(&mut nested, 2, &[2; 36]);
    proto::field(&mut nested, 3, &[3; 32]);
    proto::field(&mut nested, 4, &[4; 64]);
    assert_eq!(nested.len(), 140);
    for base in [fixture("mainnet"), fixture("testnet"), paired_fixture()] {
        let original = account(decode(&base).unwrap());
        let body = |value: &[u8]| {
            let mut b = base.clone();
            proto::field(&mut b, 25, value);
            b
        };
        let valid = body(&nested);
        assert_eq!(valid.len(), base.len() + 144);
        let parsed = account(decode(&valid).unwrap());
        assert!(original.same_account_and_fingerprint(&parsed));
        assert_eq!(parsed.pq_keys, original.pq_keys);
        let shielded = parsed.shielded_pq_keys.as_ref().unwrap();
        assert_eq!(shielded.public_key, [2; 36]);
        assert!(shielded.trapdoor_secret[..] == [3; 32]);
        assert_eq!(shielded.binding_signature, [4; 64]);
        let message = Message::AccountExport(parsed);
        assert_eq!(message.encode(), Err(Error::SensitiveAccountExport));
        assert_eq!(message.encode_zeroizing().unwrap().as_slice(), valid);
        let mut duplicate = valid.clone();
        proto::field(&mut duplicate, 25, &nested);
        assert!(decode(&duplicate).is_err());
        for scheme in [&[][..], &[8, 0], &[8, 2], &[8, 129, 0], &[8, 1, 8, 1]] {
            assert!(decode(&body(&[scheme, &nested[2..]].concat())).is_err());
        }
        for (field, width) in [(2, 36), (3, 32), (4, 64)] {
            for size in [width - 1, width + 1] {
                let mut malformed = vec![8, 1];
                for (tag, length) in [(2, 36), (3, 32), (4, 64)] {
                    proto::field(
                        &mut malformed,
                        tag,
                        &vec![tag; if tag == field { size } else { length }],
                    );
                }
                assert_eq!(
                    decode(&body(&malformed)),
                    Err(Error::InvalidFixedLength { expected: width })
                );
            }
        }
        let mut extra = nested.clone();
        proto::field(&mut extra, 5, &[1]);
        assert!(decode(&body(&extra)).is_err());
    }
}
