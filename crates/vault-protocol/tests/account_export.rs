use minicbor::Encoder;
use std::{fs, path::Path, time::Duration};
use vault_protocol::{
    AccountExport, Error, Message, NetworkId, ReceiveStatus, SeedFingerprint, UrFragmentEncoder,
    UrMessageType, UrReassembler,
    pq_keys::{ACCOUNT_QR_PQ_KEYS, AccountPqKeys, MAX_PQ_KEYS, PQ_PUBLIC_KEY_BYTES},
};

fn account_body(network: NetworkId, named: bool) -> Vec<u8> {
    let account = AccountExport::new(
        network,
        0,
        SeedFingerprint([0x51; 32]),
        (match network {
            NetworkId::Mainnet => include_str!("../tests/support/scoped/mainnet.txt").trim(),
            NetworkId::Testnet => include_str!("../tests/support/scoped/testnet.txt").trim(),
        })
        .to_owned(),
    )
    .unwrap()
    .with_display_name(named.then(|| "Public fixture".to_owned()))
    .unwrap();
    Message::AccountExport(account).encode().unwrap()
}

fn decode(bytes: &[u8]) -> Result<Message, Error> {
    Message::decode_for_ur_type(UrMessageType::Account.as_str(), bytes)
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
    let offset = bytes.windows(3).position(|w| w == [3, 0, 4]).unwrap();
    bytes[offset + 1] = 1;
    assert!(matches!(decode(&bytes), Err(Error::InvalidAccountIndex(1))));
}

#[test]
fn single_account_producers_match_the_receiver_data_limit() {
    {
        let message = Message::AccountExport(
            account(decode(&paired_fixture()).unwrap())
                .with_display_name(Some("n".repeat(64)))
                .unwrap(),
        );
        let body = message.encode().unwrap();
        assert_eq!(body.len(), 675);
        assert_eq!(decode(&body).unwrap().encode().unwrap(), body);
        for producer in [
            UrFragmentEncoder::for_account(&message),
            UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &body, 600),
            UrFragmentEncoder::new(&message, 600),
        ] {
            {
                let mut encoder = producer.unwrap();
                assert_eq!(encoder.fragment_count(), 1);
                let frame = encoder.next_fragment().unwrap();
                let (kind, data) = ur::decode(&frame).unwrap();
                assert_eq!(kind, ur::ur::Kind::SinglePart);
                assert_eq!(data.len(), 675);
                assert!(matches!(
                    UrReassembler::new_untimed().receive(&frame, Duration::ZERO),
                    Ok(ReceiveStatus::Complete(_))
                ));
            }
        }
        for count in [2usize, 4, 8] {
            let mut encoder =
                UrFragmentEncoder::for_account_multipart(&message, body.len().div_ceil(count))
                    .unwrap();
            assert_eq!(encoder.fragment_count(), count);
            let mut receiver = UrReassembler::new_untimed();
            let mut complete = None;
            for _ in 0..count {
                let frame = encoder.next_fragment().unwrap();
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

/// Earlier versions sent a wallet-start height as key 22.
#[test]
fn account_profile_is_closed_to_unknown_fields() {
    assert!(decode(&fixture("mainnet-named-former-start-height")).is_err());
    let mut extra = fixture("mainnet-named");
    extra[0] += 1;
    extra.extend([22, 0x61, b'x']);
    assert_eq!(decode(&extra), Err(Error::CborShape));
    let mut trailing = fixture("mainnet-named");
    trailing.push(0);
    assert_eq!(decode(&trailing), Err(Error::TrailingCbor));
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

fn paired_fixture() -> Vec<u8> {
    let hex = include_str!("support/scoped/testnet-signed.hex").trim();
    (0..hex.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
        .collect()
}

#[test]
fn reject_forged_binding() {
    let mut bytes = paired_fixture();
    let end = bytes.len();
    bytes[end - 64..].fill(0x42);
    assert!(decode(&bytes).is_err());
    assert!(decode(&fixture("testnet-quantum-storage")).is_err());
}

#[test]
fn binding_is_required_in_both_directions_and_has_exact_width() {
    let base = account(decode(&fixture("testnet")).unwrap());
    let unsigned = AccountPqKeys::new(vec![[1; 40]]).unwrap();
    assert!(unsigned.binding_signature().is_none());
    assert_eq!(
        Message::AccountExport(base.with_pq_keys(Some(unsigned))).encode(),
        Err(Error::CborShape)
    );
    let mut orphan = fixture("testnet");
    orphan[0] += 1;
    orphan.extend([0x18, 24, 0x58, 64]);
    orphan.extend([0x42; 64]);
    assert_eq!(decode(&orphan), Err(Error::CborShape));
    for len in [63, 65] {
        let mut body = fixture("testnet-quantum-storage");
        body[0] += 1;
        body.extend([0x18, 24, 0x58, len]);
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
    hash.update(b"VizorVault/PQKeys/v1");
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
    let frame = ur::encode(&with_keys, UrMessageType::Account.as_str());
    let mut receiver = UrReassembler::new_for(UrMessageType::Account);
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
    assert!(keys.binding_signature().is_some());
    assert_eq!(keys.public_keys().len(), 2);
    assert_ne!(keys.public_keys()[0], keys.public_keys()[1]);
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
    let base = account(decode(&fixture("testnet")).unwrap());
    let paired = account(decode(&paired_fixture()).unwrap());
    for named in [false, true] {
        let named = base
            .clone()
            .with_display_name(named.then(|| "Public fixture".to_owned()))
            .unwrap();
        let without = Message::AccountExport(named.clone()).encode().unwrap();
        for count in [1, usize::from(ACCOUNT_QR_PQ_KEYS), MAX_PQ_KEYS] {
            assert!(
                Message::AccountExport(named.clone().with_pq_keys(Some(keys(count))))
                    .encode()
                    .is_err()
            );
            if count != 2 {
                continue;
            }
            let with = named.clone().with_pq_keys(paired.pq_keys.clone());
            let bytes = Message::AccountExport(with.clone()).encode().unwrap();
            // Key 23 and its map header, then a 2-byte header for each key.
            assert_eq!(bytes.len(), without.len() + 10 + 42 * count + 68);
            assert_eq!(bytes[0], without[0] + 2);
            assert_eq!(&bytes[1..without.len()], &without[1..]);
            assert_eq!(bytes[without.len()], 23);
            let decoded = account(decode(&bytes).unwrap());
            // Equality ignores the keys, so the bytes and the keys are compared too.
            assert_eq!(decoded, with);
            assert_eq!(
                decoded.pq_keys.as_ref().unwrap().public_keys(),
                paired.pq_keys.as_ref().unwrap().public_keys()
            );
            assert_eq!(Message::AccountExport(decoded).encode().unwrap(), bytes);
            let mut encoder =
                UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &bytes, 100)
                    .unwrap();
            assert_eq!(
                ur::decode(&encoder.next_fragment().unwrap()).unwrap().1,
                bytes
            );
        }
    }
    assert_eq!(ACCOUNT_QR_PQ_KEYS, 2);
    for count in [0, MAX_PQ_KEYS + 1] {
        assert_eq!(
            AccountPqKeys::new(vec![[1; PQ_PUBLIC_KEY_BYTES]; count]),
            Err(Error::CborShape)
        );
    }
    assert_eq!(format!("{:?}", keys(2)), "AccountPqKeys { count: 2, .. }");
}

/// The testnet account with `value` written as its key 23.
fn with_key_23(value: &[u8]) -> Vec<u8> {
    let mut body = fixture("testnet");
    body[0] += 2;
    body.push(23);
    body.extend_from_slice(value);
    body.extend([0x18, 24, 0x58, 64]);
    body.extend([0x42; 64]);
    body
}

/// A key 23 value written without this crate's encoder.
fn value(fields: &[(u8, u64)], keys: &[&[u8]]) -> Vec<u8> {
    let mut e = Encoder::new(Vec::new());
    e.map(fields.len() as u64 + 1).unwrap();
    for (key, value) in fields {
        e.u8(*key).unwrap().u64(*value).unwrap();
    }
    e.u8(4).unwrap().array(keys.len() as u64).unwrap();
    for key in keys {
        e.bytes(key).unwrap();
    }
    e.into_writer()
}

#[test]
fn quantum_storage_keys_are_validated_strictly() {
    let key: &[u8] = &[7; PQ_PUBLIC_KEY_BYTES];
    let good = [(1, 1), (2, 0), (3, 0)];
    assert!(decode(&with_key_23(&value(&good, &[key, key]))).is_err());
    let decoded = account(decode(&paired_fixture()).unwrap());
    assert_eq!(decoded.pq_keys.as_ref().unwrap().public_keys().len(), 2);
    for (fields, error) in [
        // Another scheme, profile or first index.
        ([(1, 2), (2, 0), (3, 0)], Error::CborShape),
        ([(1, 0), (2, 0), (3, 0)], Error::CborShape),
        ([(1, 1), (2, 1), (3, 0)], Error::CborShape),
        ([(1, 1), (2, 0), (3, 1)], Error::CborShape),
        ([(1, 1), (2, 0), (3, 1 << 32)], Error::CborDecode),
        // Another key in a field's place.
        ([(0, 1), (2, 0), (3, 0)], Error::CborShape),
    ] {
        assert_eq!(decode(&with_key_23(&value(&fields, &[key]))), Err(error));
    }
    // A missing or an extra field.
    assert_eq!(
        decode(&with_key_23(&value(&good[..2], &[key]))),
        Err(Error::CborShape)
    );
    let mut extra = value(&good, &[key]);
    extra[0] += 1;
    extra.extend([5, 0]);
    assert_eq!(decode(&with_key_23(&extra)), Err(Error::CborShape));
    // From none to more keys than a request may ask for.
    assert_eq!(
        decode(&with_key_23(&value(&good, &[]))),
        Err(Error::CborShape)
    );
    assert!(decode(&with_key_23(&value(&good, &[key; MAX_PQ_KEYS]))).is_err());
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
    // A key as text, and values that are not the map.
    let mut text = Encoder::new(Vec::new());
    text.map(4).unwrap();
    for (key, value) in good {
        text.u8(key).unwrap().u8(value as u8).unwrap();
    }
    text.u8(4)
        .unwrap()
        .array(1)
        .unwrap()
        .str(&"k".repeat(40))
        .unwrap();
    assert_eq!(
        decode(&with_key_23(&text.into_writer())),
        Err(Error::CborDecode)
    );
    for other in [&[0x01][..], &[0x61, b'x'], &[0x80], &[0xa0], &[0xf6]] {
        assert!(decode(&with_key_23(other)).is_err(), "{other:?}");
    }
    // Canonical order still comes first.
    let mut reordered = Encoder::new(Vec::new());
    reordered.map(4).unwrap();
    reordered.u8(2).unwrap().u8(0).unwrap();
    reordered.u8(1).unwrap().u8(1).unwrap();
    reordered.u8(3).unwrap().u8(0).unwrap();
    reordered
        .u8(4)
        .unwrap()
        .array(1)
        .unwrap()
        .bytes(key)
        .unwrap();
    assert_eq!(
        decode(&with_key_23(&reordered.into_writer())),
        Err(Error::NonCanonicalCbor)
    );
}

#[test]
fn all_account_densities_carry_the_same_canonical_body() {
    for bytes in [fixture("mainnet-named"), paired_fixture()] {
        densities_carry_the_same_canonical_body(bytes);
    }
}

fn densities_carry_the_same_canonical_body(bytes: Vec<u8>) {
    let message = decode(&bytes).unwrap();
    let mut default = UrFragmentEncoder::for_account(&message).unwrap();
    let single = default.next_fragment().unwrap();
    assert_eq!(single, ur::encode(&bytes, UrMessageType::Account.as_str()));

    let collect = |mut encoder: UrFragmentEncoder| {
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect::<Vec<_>>()
    };
    let half = bytes.len().div_ceil(2);
    let levels = [half, half.div_ceil(2)].map(|piece_size| {
        collect(UrFragmentEncoder::for_account_multipart(&message, piece_size).unwrap())
    });
    assert_eq!(levels[0].len(), 2);
    assert_eq!(levels[1].len(), 4);
    for (level, target) in levels.iter().enumerate() {
        let other = &levels[1 - level];
        for partial in 1..other.len() {
            let mut receiver = UrReassembler::new_for(UrMessageType::Account);
            for frame in &other[..partial] {
                assert!(matches!(
                    receiver.receive(frame, Duration::ZERO).unwrap(),
                    ReceiveStatus::Incomplete { .. }
                ));
            }
            for (index, frame) in target.iter().enumerate() {
                let result = receiver.receive(frame, Duration::ZERO).unwrap();
                if index + 1 == target.len() {
                    let ReceiveStatus::Complete(actual) = result else {
                        panic!("account did not complete")
                    };
                    assert_eq!(actual.encode().unwrap(), bytes);
                } else {
                    assert_eq!(
                        result,
                        ReceiveStatus::Incomplete {
                            unique_fragments: index + 1,
                            expected_fragments: target.len() as u32,
                        }
                    );
                }
            }
        }
        let mut receiver = UrReassembler::new_for(UrMessageType::Account);
        receiver.receive(&target[0], Duration::ZERO).unwrap();
        let ReceiveStatus::Complete(completed) = receiver.receive(&single, Duration::ZERO).unwrap()
        else {
            panic!("single-frame account must complete");
        };
        assert_eq!(completed, message);
    }
}

#[test]
fn scoped_restore_rejects_malformed_keys_and_separates_untrusted_origin() {
    let a = account(decode(&paired_fixture()).unwrap());
    let p = a.profile();
    let rebuild = |external, internal| {
        AccountExport::from_scoped(
            a.network,
            0,
            a.seed_fingerprint,
            *p.orchard(),
            *p.transparent(),
            external,
            internal,
        )
    };
    for offset in [0, 32] {
        let mut bad = *p.external();
        bad[offset..offset + 32].fill(0xff);
        assert!(rebuild(bad, *p.internal()).is_err());
        assert!(rebuild(*p.external(), bad).is_err());
    }
    assert!(rebuild(*p.external(), *p.external()).is_err());
    let swapped = rebuild(*p.internal(), *p.external()).unwrap();
    assert!(
        swapped
            .verify_pairing(a.network, a.account_commitment, a.seed_fingerprint, false)
            .is_err()
    );
    assert!(
        swapped
            .with_pq_keys(a.pq_keys.clone())
            .check_profile()
            .is_err()
    );
    a.verify_pairing(a.network, a.account_commitment, a.seed_fingerprint, true)
        .unwrap();
    assert!(
        a.verify_pairing(
            a.network,
            a.account_commitment,
            SeedFingerprint([0x52; 32]),
            true
        )
        .is_err()
    );
    assert!(
        a.verify_pairing(a.network, a.account_commitment, a.seed_fingerprint, false)
            .is_err()
    );
}
