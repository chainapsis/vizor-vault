//! Generated public inputs only; no custody material or platform adapters.
use std::time::Duration;

use proptest::prelude::*;
use vault_protocol::{
    AccountCommitment, AccountExport, ActionSignature, Error, MAX_ENVELOPE_BYTES,
    MAX_INGEST_ATTEMPTS, MAX_UR_FRAGMENT_BYTES, Message, NetworkId, PoolId, ReceiveStatus,
    RequestId, ReviewHash, SeedFingerprint, SigningRequest, SigningResponse, UrFragmentEncoder,
    UrMessageType, UrReassembler,
};

fn request(payload: Vec<u8>) -> Message {
    Message::SigningRequest(
        SigningRequest::new(
            RequestId([11; 32]),
            NetworkId::Testnet,
            AccountCommitment([12; 32]),
            payload,
        )
        .unwrap(),
    )
}

fn response() -> Message {
    let Message::SigningRequest(request) = request(vec![13; 300]) else {
        unreachable!()
    };
    Message::SigningResponse(
        SigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.request_digest,
            ReviewHash([14; 32]),
            vec![ActionSignature {
                pool: PoolId::Ironwood,
                action_index: 0,
                signature: [15; 64],
            }],
        )
        .unwrap(),
    )
}

fn public_corpus() -> &'static [(UrMessageType, Vec<u8>)] {
    static CORPUS: std::sync::LazyLock<Vec<(UrMessageType, Vec<u8>)>> =
        std::sync::LazyLock::new(|| {
            let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../vault-core/tests/fixtures/signing-round-v1");
            let mut cases = Vec::new();
            for network in ["mainnet", "testnet"] {
                for case in [
                    "base-ordinary-ironwood",
                    "base-independent-two-round",
                    "base-owned-transparent-two-round",
                ] {
                    let path = root.join(network).join(case);
                    cases.push((
                        UrMessageType::Account,
                        std::fs::read(path.join("account-export.cbor")).unwrap(),
                    ));
                    for round in 0..if case == "base-ordinary-ironwood" {
                        1
                    } else {
                        2
                    } {
                        for (kind, suffix) in [
                            (UrMessageType::RoundRequest, "request"),
                            (UrMessageType::RoundResponse, "response"),
                        ] {
                            cases.push((
                                kind,
                                std::fs::read(
                                    path.join(format!("rounds/{round:03}-{suffix}.cbor")),
                                )
                                .unwrap(),
                            ));
                        }
                    }
                }
            }
            for message in [request(vec![42; 100]), response()] {
                cases.push((message.message_type(), message.encode().unwrap()));
            }
            let items = (0..2)
                .map(|i| {
                    vault_protocol::IndependentBatchRequestItem::new(
                        i,
                        RequestId([30 + i as u8; 32]),
                        NetworkId::Testnet,
                        AccountCommitment([12; 32]),
                        vec![40 + i as u8; 100],
                        ReviewHash([50 + i as u8; 32]),
                        vault_protocol::EffectHash([60 + i as u8; 32]),
                        10_000,
                        5_000,
                        15_000,
                    )
                    .unwrap()
                })
                .collect();
            let batch = vault_protocol::IndependentBatchRequest::new(
                vault_protocol::BatchId([70; 32]),
                NetworkId::Testnet,
                AccountCommitment([12; 32]),
                items,
            )
            .unwrap();
            let responses = batch
                .items
                .iter()
                .map(|item| vault_protocol::IndependentBatchResponseItem {
                    index: item.index,
                    effect_hash: item.effect_hash,
                    response: SigningResponse::new(
                        item.request_id,
                        batch.account_commitment,
                        item.request_digest,
                        item.review_hash,
                        vec![ActionSignature {
                            pool: PoolId::Ironwood,
                            action_index: 0,
                            signature: [80; 64],
                        }],
                    )
                    .unwrap(),
                })
                .collect();
            let response =
                vault_protocol::IndependentBatchResponse::new(&batch, responses).unwrap();
            for message in [
                Message::IndependentBatchRequest(batch),
                Message::IndependentBatchResponse(response),
            ] {
                cases.push((message.message_type(), message.encode().unwrap()));
            }
            cases
        });
    &CORPUS
}

fn top_keys_are_known(kind: UrMessageType, bytes: &[u8]) -> bool {
    let mut d = minicbor::Decoder::new(bytes);
    let count = d.map().unwrap().unwrap();
    (0..count).all(|_| {
        let key = d.u8().unwrap();
        d.skip().unwrap();
        match kind {
            UrMessageType::Account => (2..=6).contains(&key) || matches!(key, 21 | 22),
            UrMessageType::SignRequest | UrMessageType::SignResponse => (2..=6).contains(&key),
            UrMessageType::RoundRequest | UrMessageType::RoundResponse => (2..=10).contains(&key),
            UrMessageType::BatchRequest => (2..=9).contains(&key),
            UrMessageType::BatchResponse => (2..=5).contains(&key),
            UrMessageType::Unknown => false,
        }
    })
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 4096, ..ProptestConfig::default() })]

    #[test]
    fn arbitrary_typed_bodies_refuse_or_have_a_stable_canonical_projection(
        bytes in proptest::collection::vec(any::<u8>(), 0..4096), kind in 0usize..7,
    ) {
        let kind = UrMessageType::ALL[kind];
        if let Ok(decoded) = Message::decode_for_ur_type(kind.as_str(), &bytes) {
            let canonical = decoded.encode().unwrap();
            prop_assert!(canonical.len() <= MAX_ENVELOPE_BYTES);
            prop_assert_eq!(Message::decode_for_ur_type(kind.as_str(), &canonical).unwrap(), decoded);
            if top_keys_are_known(kind, &bytes) { prop_assert_eq!(canonical, bytes); }
        }
    }

    #[test]
    fn generated_known_fields_reencode_to_identical_bytes(
        payload in proptest::collection::vec(any::<u8>(), 1..8192),
        fingerprint in any::<[u8; 32]>(), mainnet in any::<bool>(),
        name in "[a-zA-Z0-9 ]{0,64}",
    ) {
        let network = if mainnet { NetworkId::Mainnet } else { NetworkId::Testnet };
        let account = AccountExport::new(network, 0, SeedFingerprint(fingerprint),
            "uview1public-robustness-fixture".to_owned()).unwrap().with_display_name(Some(name)).unwrap();
        for message in [request(payload), Message::AccountExport(account), response()] {
            let body = message.encode().unwrap();
            let decoded = Message::decode_for_ur_type(message.ur_type(), &body).unwrap();
            prop_assert_eq!(decoded.encode().unwrap(), body);
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 1024, ..ProptestConfig::default() })]

    #[test]
    fn public_fixture_bit_flips_and_truncations_are_bounded_and_canonical(
        fixture in 0usize..34, offset in any::<usize>(), bit in 0u8..8, truncate in any::<bool>(),
    ) {
        let corpus = public_corpus();
        let (kind, original) = &corpus[fixture % corpus.len()];
        let mut mutated = original.clone();
        let offset = offset % mutated.len();
        if truncate { mutated.truncate(offset); } else { mutated[offset] ^= 1 << bit; }
        if let Ok(decoded) = Message::decode_for_ur_type(kind.as_str(), &mutated) {
            let encoded = decoded.encode().unwrap();
            prop_assert_eq!(Message::decode_for_ur_type(kind.as_str(), &encoded).unwrap(), decoded);
            if top_keys_are_known(*kind, &mutated) { prop_assert_eq!(encoded, mutated); }
        }
    }

    #[test]
    fn information_values_are_checked_before_being_omitted(value in any::<u64>(), key in 23u8..64) {
        let original = response().encode().unwrap();
        let mut with_info = original.clone();
        with_info[0] += 1;
        let mut extra = minicbor::Encoder::new(Vec::new());
        extra.u8(key).unwrap().u64(value).unwrap();
        with_info.extend(extra.into_writer());
        let decoded = Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &with_info).unwrap();
        prop_assert_eq!(decoded.encode().unwrap(), original);
        let mut nonminimal = with_info;
        nonminimal[0] = 0xb8;
        nonminimal.insert(1, 6);
        prop_assert!(Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &nonminimal).is_err());
    }

    #[test]
    fn oversized_claimed_container_and_string_lengths_are_refused(
        length in prop_oneof![Just(u64::MAX), Just(u64::from(u32::MAX)), 65536u64..u64::MAX],
        major in 2u8..6,
    ) {
        let mut body = vec![0xa1, 23, (major << 5) | 27];
        body.extend(length.to_be_bytes());
        for kind in UrMessageType::ALL {
            prop_assert!(Message::decode_for_ur_type(kind.as_str(), &body).is_err());
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 256, ..ProptestConfig::default() })]

    #[test]
    fn multipart_reordering_and_duplicates_return_exact_public_bytes(
        payload in proptest::collection::vec(any::<u8>(), 600..6000),
        width in 80usize..401, order in proptest::collection::vec(any::<u32>(), 128),
        duplicates in 0usize..4,
    ) {
        let original = request(payload);
        let expected = original.encode().unwrap();
        let mut encoder = UrFragmentEncoder::new(&original, width).unwrap();
        let count = encoder.fragment_count();
        let mut frames = (0..count).map(|index| (order[index], encoder.next_fragment().unwrap())).collect::<Vec<_>>();
        frames.sort_by_key(|entry| entry.0);
        let mut receiver = UrReassembler::new_untimed();
        let mut tick = 0;
        let mut complete = false;
        for (_, frame) in frames {
            for _ in 0..=duplicates {
                tick += 1;
                match receiver.receive(&frame, Duration::from_millis(tick)).unwrap() {
                    ReceiveStatus::Complete(message) => {
                        prop_assert_eq!(&message.encode().unwrap(), &expected);
                        complete = true;
                        break;
                    }
                    ReceiveStatus::Incomplete { unique_fragments, expected_fragments }
                    | ReceiveStatus::Duplicate { unique_fragments, expected_fragments } => {
                        prop_assert!(unique_fragments <= count);
                        prop_assert_eq!(expected_fragments as usize, count);
                    }
                }
            }
            if complete { break; }
        }
        prop_assert!(complete);
    }

    #[test]
    fn malformed_ur_text_does_not_poison_the_next_valid_session(text in ".{0,4500}") {
        let mut receiver = UrReassembler::new();
        let result = receiver.receive(&text, Duration::ZERO);
        if result.is_ok() { receiver.cancel(); }
        let message = response();
        let mut encoder = UrFragmentEncoder::new(&message, 400).unwrap();
        let ReceiveStatus::Complete(received) = receiver.receive(&encoder.next_fragment().unwrap(), Duration::ZERO).unwrap() else {
            prop_assert!(false, "public response should fit one frame"); return Ok(());
        };
        prop_assert_eq!(received.encode().unwrap(), message.encode().unwrap());
    }
}

#[test]
fn duplicate_ingest_budget_is_finite_and_resets_after_refusal() {
    let message = request(vec![1; 1000]);
    let mut encoder = UrFragmentEncoder::new(&message, 200).unwrap();
    let frame = encoder.next_fragment().unwrap();
    let mut receiver = UrReassembler::new_untimed();
    for _ in 0..MAX_INGEST_ATTEMPTS {
        assert!(receiver.receive(&frame, Duration::ZERO).is_ok());
    }
    assert_eq!(
        receiver.receive(&frame, Duration::ZERO),
        Err(Error::IngestAttemptLimit)
    );
    assert!(matches!(
        receiver.receive(&frame, Duration::ZERO),
        Ok(ReceiveStatus::Incomplete {
            unique_fragments: 1,
            ..
        })
    ));
    assert!(matches!(
        receiver.receive(&"x".repeat(MAX_UR_FRAGMENT_BYTES + 1), Duration::ZERO),
        Err(Error::UnsupportedRequest)
    ));
}

fn rewrite_fountain(frame: &str, corrupt_checksum: bool, corrupt_data: bool) -> String {
    let (_, bytes) = ur::decode(frame).unwrap();
    let mut d = minicbor::Decoder::new(&bytes);
    assert_eq!(d.array().unwrap(), Some(5));
    let sequence = d.u32().unwrap();
    let count = d.u32().unwrap();
    let length = d.u32().unwrap();
    let checksum = d.u32().unwrap() ^ u32::from(corrupt_checksum);
    let mut data = d.bytes().unwrap().to_vec();
    if corrupt_data {
        data[0] ^= 1;
    }
    let mut e = minicbor::Encoder::new(Vec::new());
    e.array(5)
        .unwrap()
        .u32(sequence)
        .unwrap()
        .u32(count)
        .unwrap()
        .u32(length)
        .unwrap()
        .u32(checksum)
        .unwrap()
        .bytes(&data)
        .unwrap();
    format!(
        "ur:{}/{}-{}/{}",
        UrMessageType::SignRequest.as_str(),
        sequence,
        count,
        ur::bytewords::encode(&e.into_writer(), ur::bytewords::Style::Minimal)
    )
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 256, ..ProptestConfig::default() })]
    #[test]
    fn final_whole_message_crc_refuses_rechecksummed_fountain_corruption(
        payload in proptest::collection::vec(any::<u8>(), 700..4000),
        checksum_only in any::<bool>(), index in any::<usize>(),
    ) {
        let message = request(payload);
        let mut encoder = UrFragmentEncoder::new(&message, 200).unwrap();
        let count = encoder.fragment_count();
        let index = index % count;
        let mut receiver = UrReassembler::new_untimed();
        let mut rejected = false;
        for i in 0..count {
            let frame = rewrite_fountain(&encoder.next_fragment().unwrap(), checksum_only, !checksum_only && i == index);
            match receiver.receive(&frame, Duration::ZERO) {
                Ok(ReceiveStatus::Complete(_)) => prop_assert!(false, "corrupted CRC/data must not complete"),
                Err(Error::MixedSession | Error::InvalidUrFraming) => { rejected = true; break; }
                Err(other) => prop_assert!(false, "unexpected refusal: {other:?}"),
                Ok(_) => {}
            }
        }
        prop_assert!(rejected);
    }

    #[test]
    fn bounded_unknown_information_rejects_excess_depth_and_nonminimal_integers(
        depth in 8usize..40, integer in 0u8..24,
    ) {
        let original = response().encode().unwrap();
        let mut nested = original.clone();
        nested[0] += 1;
        nested.push(23);
        nested.extend(std::iter::repeat_n(0x81, depth));
        nested.push(0);
        prop_assert!(Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &nested).is_err());
        let mut nonminimal = original;
        nonminimal[0] += 1;
        nonminimal.extend([23, 0x18, integer]);
        prop_assert!(Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), &nonminimal).is_err());
    }
}

#[test]
fn near_limit_round_requests_use_the_round_budget_and_return_exact_bytes() {
    use vault_protocol::logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    };
    use vault_protocol::signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundRequestReassembler,
        SigningRoundRequestReceiveStatus,
    };
    for size in [
        vault_protocol::MAX_PCZT_BYTES - 1,
        vault_protocol::MAX_PCZT_BYTES,
    ] {
        let Message::SigningRequest(child) = request(vec![13; size]) else {
            unreachable!()
        };
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([90; 32]),
            child.network,
            child.account_commitment,
            vec![LogicalManifestChild::new(
                0,
                child.request_id,
                child.request_digest,
            )],
            vec![LogicalManifestRound::new(0, 0, 1)],
            vec![],
        )
        .unwrap();
        let round = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let encoded = round.encode().unwrap();
        let mut encoder = UrFragmentEncoder::for_signing_round_request(&round, 400).unwrap();
        assert!(encoder.fragment_count() > vault_protocol::MAX_FRAGMENT_COUNT as usize);
        assert!(
            encoder.fragment_count()
                <= vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize
        );
        let mut generic = UrReassembler::new_requests();
        let mut closed = SigningRoundRequestReassembler::new();
        let mut completed = false;
        let mut closed_completed = false;
        for index in 0..encoder.fragment_count() {
            let frame = encoder.next_fragment().unwrap();
            let now = Duration::from_millis(index as u64);
            if let ReceiveStatus::Complete(decoded) = generic.receive(&frame, now).unwrap() {
                assert_eq!(decoded.encode().unwrap(), encoded);
                completed = true;
            }
            if let SigningRoundRequestReceiveStatus::Complete(decoded) =
                closed.receive(&frame, now).unwrap()
            {
                assert_eq!(decoded.encode().unwrap(), encoded);
                closed_completed = true;
            }
        }
        assert!(completed);
        assert!(closed_completed);
    }
    assert!(
        SigningRequest::new(
            RequestId([11; 32]),
            NetworkId::Testnet,
            AccountCommitment([12; 32]),
            vec![13; vault_protocol::MAX_PCZT_BYTES + 1]
        )
        .is_err()
    );
}

#[test]
fn received_clock_and_fragment_size_boundaries_reset_the_session() {
    let message = request(vec![1; 1000]);
    let mut encoder = UrFragmentEncoder::new(&message, 200).unwrap();
    let frame = encoder.next_fragment().unwrap();
    for untimed in [false, true] {
        let mut receiver = if untimed {
            UrReassembler::new_untimed()
        } else {
            UrReassembler::new()
        };
        receiver.receive(&frame, Duration::from_secs(10)).unwrap();
        assert_eq!(
            receiver.receive(&frame, Duration::from_secs(9)),
            Err(Error::ClockWentBackwards)
        );
        receiver.receive(&frame, Duration::from_secs(9)).unwrap();
        let expiry = receiver.receive(&frame, Duration::from_secs(129));
        if untimed {
            assert!(matches!(expiry, Ok(ReceiveStatus::Duplicate { .. })));
        } else {
            assert_eq!(expiry, Err(Error::SessionTimedOut));
        }
    }
    let oversized = format!(
        "ur:{}/{}",
        UrMessageType::SignRequest.as_str(),
        "a".repeat(MAX_UR_FRAGMENT_BYTES)
    );
    assert!(matches!(
        UrReassembler::new().receive(&oversized, Duration::ZERO),
        Err(Error::UrFragmentTooLarge(_))
    ));
}

fn public_round(payload: Vec<u8>) -> Message {
    use vault_protocol::logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    };
    use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
    let Message::SigningRequest(child) = request(payload) else {
        unreachable!()
    };
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([91; 32]),
        child.network,
        child.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            child.request_id,
            child.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    Message::SigningRoundRequest(Box::new(
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, child)])
            .unwrap(),
    ))
}

#[test]
fn actual_fountain_frames_reach_both_unique_fragment_budgets_without_completing() {
    for round in [false, true] {
        let message = if round {
            public_round(vec![9; 45_000])
        } else {
            request(vec![9; 45_000])
        };
        let mut encoder = UrFragmentEncoder::new(&message, 400).unwrap();
        let limit = if round {
            vault_protocol::MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS
        } else {
            vault_protocol::MAX_UNIQUE_FRAGMENTS
        };
        let mut receiver = UrReassembler::new_untimed();
        let mut admitted = 0;
        let mut refused = false;
        for _ in 0..vault_protocol::MAX_SEQUENCE_NUMBER {
            let frame = encoder.next_fragment().unwrap();
            let (_, cbor) = ur::decode(&frame).unwrap();
            let part: ur::fountain::Part = minicbor::decode(&cbor).unwrap();
            // Withhold every equation involving source part zero. Independent
            // rank can never complete, while actual distinct UR frames fill the budget.
            if part.indexes().contains(&0) {
                continue;
            }
            let result = receiver.receive(&frame, Duration::ZERO);
            if admitted == limit {
                assert_eq!(result, Err(Error::UniqueFragmentLimit));
                refused = true;
                break;
            }
            admitted += 1;
            assert!(
                matches!(result, Ok(ReceiveStatus::Incomplete { unique_fragments, .. }) if unique_fragments == admitted)
            );
        }
        assert_eq!(admitted, limit);
        assert!(refused);
    }
}

#[test]
fn duplicate_frames_charge_both_cumulative_text_budgets() {
    for round in [false, true] {
        let message = if round {
            public_round(vec![9; 20_000])
        } else {
            request(vec![9; 20_000])
        };
        let mut encoder =
            UrFragmentEncoder::new(&message, vault_protocol::MAX_FRAGMENT_DATA_BYTES).unwrap();
        let frame = encoder.next_fragment().unwrap();
        let limit = if round {
            vault_protocol::MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES
        } else {
            vault_protocol::MAX_CUMULATIVE_UR_BYTES
        };
        let mut receiver = UrReassembler::new_untimed();
        for _ in 0..limit / frame.len() {
            assert!(receiver.receive(&frame, Duration::ZERO).is_ok());
        }
        assert_eq!(
            receiver.receive(&frame, Duration::ZERO),
            Err(Error::CumulativeByteLimit)
        );
        assert!(matches!(
            receiver.receive(&frame, Duration::ZERO),
            Ok(ReceiveStatus::Incomplete {
                unique_fragments: 1,
                ..
            })
        ));
    }
}

#[test]
fn every_public_corpus_entry_roundtrips_before_generated_changes() {
    let mut covered = std::collections::HashSet::new();
    for (kind, body) in public_corpus() {
        let decoded = Message::decode_for_ur_type(kind.as_str(), body).unwrap();
        assert!(top_keys_are_known(*kind, body));
        assert_eq!(decoded.encode().unwrap(), *body);
        covered.insert(*kind);
    }
    assert_eq!(covered.len(), UrMessageType::ALL.len());
}
