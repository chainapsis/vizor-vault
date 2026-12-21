//! Inert structural fixtures. No signatures or transactions are valid spends.
mod playback;

use super::*;
use logical_manifest::LogicalOperationId;
use signing_round::{
    SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse, SigningRoundResponseItem,
};

std::thread_local! {
    static FULL_WRITERS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

pub(super) fn observe_writer(limit: usize) {
    if limit == MAX_SIGNING_ENVELOPE_BYTES || limit == signing_limits::ORDINARY_RESPONSE.bytes {
        FULL_WRITERS.set(FULL_WRITERS.get() + 1);
    }
}

#[test]
fn checking_round_capacity_does_not_materialize_a_discarded_body() {
    FULL_WRITERS.set(0);
    let request = Message::SigningRoundRequest(Box::new(ordinary(&[65535, 65308]).unwrap()));
    let reply = Message::SigningRoundResponse(Box::new(widest_response().unwrap()));
    assert_eq!(FULL_WRITERS.get(), 0);
    for (message, limit) in [
        (request, MAX_SIGNING_ENVELOPE_BYTES),
        (reply, signing_limits::ORDINARY_RESPONSE.bytes),
    ] {
        FULL_WRITERS.set(0);
        let body = message.encode_sensitive().unwrap();
        assert_eq!(body.len(), limit);
        assert_eq!(FULL_WRITERS.get(), 1);
        let decoded = Message::decode_for_ur_type(message.ur_type(), &body).unwrap();
        assert!(message == decoded);
        assert_eq!(FULL_WRITERS.get(), 1);
    }

    // The first length header grows from three to five bytes. The sum
    // remains below the compact guard but the complete map no longer fits.
    assert!(matches!(
        ordinary(&[65536, 65306]),
        Err(Error::EnvelopeTooLarge(131073))
    ));
    let mut altered = ordinary(&[1]).unwrap();
    altered.round_digest = signing_round::SigningRoundDigest::new([0; 32]);
    assert!(altered.encode_sensitive().is_err());
    assert!(
        Message::SigningRoundRequest(Box::new(altered))
            .encode_sensitive()
            .is_err()
    );
}

fn ordinary(sizes: &[usize]) -> Result<SigningRoundRequest, Error> {
    let account = AccountCommitment::new([2; 32]);
    let mut children = Vec::new();
    for (ordinal, &size) in sizes.iter().enumerate() {
        let mut id = [0u8; 32];
        id[..4].copy_from_slice(&(ordinal as u32).to_le_bytes());
        let child = SigningRequest::new(
            RequestId::new(id),
            NetworkId::Testnet,
            account,
            vec![3; size],
        )?;
        children.push(SigningRoundRequestChild::new(ordinal as u32, child));
    }
    SigningRoundRequest::new(
        LogicalOperationId::new([1; 32]),
        NetworkId::Testnet,
        account,
        children,
    )
}

#[test]
fn independent_request_structural_boundaries() {
    for (sizes, bytes, piece, count) in [
        (vec![1; 64], 4980, 882, 6),
        (vec![1; 64], 4980, 420, 12),
        (vec![65535, 65308], 131072, 882, 149),
        (vec![53648, 53648], 107525, 420, 256),
    ] {
        let request = ordinary(&sizes).unwrap();
        let body = request.encode_sensitive().unwrap();
        assert_eq!(body.len(), bytes);
        assert!(SigningRoundRequest::decode(&body).unwrap() == request);
        let encoder =
            UrFragmentEncoder::from_encoded_message(UrMessageType::RoundRequest, &body, piece)
                .unwrap();
        assert_eq!(encoder.fragment_count(), count);
    }
    assert!(matches!(
        ordinary(&[1; 65]),
        Err(Error::InvalidSigningRound(_))
    ));
    assert!(ordinary(&[65535, 65309]).is_err());
    assert!(matches!(
        ordinary(&[65537]),
        Err(Error::PcztTooLarge(65537))
    ));
    let narrow = ordinary(&[53648, 53649]).unwrap();
    assert!(matches!(
        UrFragmentEncoder::for_signing_round_request(&narrow, 420),
        Err(Error::FragmentCountLimit(257))
    ));
}

fn response(signatures: usize, high: usize) -> Result<SigningRoundResponse, Error> {
    let request = ordinary(&vec![1; signatures.div_ceil(64)])?;
    let mut items = Vec::new();
    for start in (0..signatures).step_by(64) {
        let actions = (0..64.min(signatures - start))
            .map(|j| ActionSignature {
                pool: [PoolId::Transparent, PoolId::Orchard, PoolId::Ironwood][j / 24],
                action_index: (j % 24 + if start == 0 && j >= 64 - high { 24 } else { 0 }) as u32,
                signature: [0; 64].into(),
            })
            .collect();
        items.push(SigningRoundResponseItem::new(actions));
    }
    SigningRoundResponse::new(&request, ReviewHash::new([1; 32]), items)
}

/// Every signature takes a two-byte action index below 64 and every member a
/// Sapling signature. `wide` members carry a two-byte signature count.
fn widest_response_items(
    members: usize,
    signatures: usize,
    wide: usize,
) -> Vec<SigningRoundResponseItem> {
    let mut counts = vec![1; members];
    counts[..wide].fill(24);
    let mut rest = signatures - counts.iter().sum::<usize>();
    for (i, count) in counts.iter_mut().enumerate().rev() {
        let room = if i < wide { 64 } else { 23 } - *count;
        let add = rest.min(room);
        *count += add;
        rest -= add;
    }
    assert_eq!(rest, 0);
    counts
        .into_iter()
        .map(|count| {
            let actions = (0..count)
                .map(|j| ActionSignature {
                    pool: [PoolId::Sapling, PoolId::Orchard][j / 40],
                    action_index: (24 + j % 40) as u32,
                    signature: [0; 64].into(),
                })
                .collect();
            SigningRoundResponseItem::new(actions)
        })
        .collect()
}

fn keyed_response(
    request: &SigningRoundRequest,
    items: Vec<SigningRoundResponseItem>,
) -> Result<SigningRoundResponse, Error> {
    let keys = [
        SaplingProofKeyScope::External,
        SaplingProofKeyScope::Internal,
    ]
    .into_iter()
    .map(|scope| ScopedSaplingProofKey::from_bytes(scope, &[7; 64]).unwrap())
    .collect();
    SigningRoundResponse::new_with_sapling_proof_keys(
        request,
        ReviewHash::new([1; 32]),
        items,
        keys,
    )
}

/// The widest response the caps admit: 64 members, 817 signatures and the
/// most two-byte signature counts those totals allow.
fn widest_response() -> Result<SigningRoundResponse, Error> {
    let (members, signatures) = (signing_limits::MEMBERS, signing_limits::SIGNATURES);
    let request = ordinary(&vec![1; members])?;
    keyed_response(
        &request,
        widest_response_items(members, signatures, (signatures - members) / 23),
    )
}

#[test]
fn product_caps_equal_the_measured_device_shapes() {
    // Dec 15 Galaxy A53 Wallet and iPhone 12 mini Vault runs: 64 members with
    // 64 signatures, and 817 signatures over 13 members in a 96-frame response.
    assert_eq!(signing_limits::MEMBERS, 64);
    assert_eq!(signing_limits::SIGNATURES, 817);
    assert_eq!(signing_limits::MAX_PLAN_ORIGINALS, 64);
    // Derived, not measured: the widest response those counts admit also
    // takes 66 primary frames.
    assert_eq!(
        signing_limits::ORDINARY_RESPONSE,
        ResponseLimit {
            bytes: 57_570,
            frames: 66
        }
    );
    // A synthetic low-index response with the bench's member split is narrower.
    let packed = response(817, 0).unwrap();
    assert_eq!(packed.children().len(), 13);
    assert_eq!(
        UrFragmentEncoder::for_signing_round_response(
            &packed,
            signing_limits::RESPONSE_FRAGMENT_BYTES
        )
        .unwrap()
        .fragment_count(),
        65
    );
}

#[test]
fn widest_admitted_response_fills_the_derived_ceiling() {
    let value = widest_response().unwrap();
    let body = value.encode_sensitive().unwrap();
    assert_eq!(body.len(), signing_limits::ORDINARY_RESPONSE.bytes);
    assert!(SigningRoundResponse::decode(&body).unwrap() == value);
    assert_eq!(
        UrFragmentEncoder::for_signing_round_response(
            &value,
            signing_limits::RESPONSE_FRAGMENT_BYTES
        )
        .unwrap()
        .fragment_count(),
        signing_limits::ORDINARY_RESPONSE.frames
    );

    // Fewer two-byte signature counts only narrow the response. A 33rd would
    // need 33 * 24 + 31 = 823 signatures.
    let request = ordinary(&[1; 64]).unwrap();
    for wide in 0..32 {
        let value = keyed_response(&request, widest_response_items(64, 817, wide)).unwrap();
        let len = value.encode_sensitive().unwrap().len();
        assert_eq!(len, signing_limits::ORDINARY_RESPONSE.bytes - (32 - wide));
    }
    const _: () = assert!(33 * 24 + 31 > signing_limits::SIGNATURES);

    // One more member, one more signature or one more byte is refused.
    let mut items = widest_response_items(64, 817, 32);
    items.push(items[63].clone());
    assert!(matches!(
        keyed_response(&request, items),
        Err(Error::InvalidSigningRound(_))
    ));
    assert!(matches!(
        response(818, 0),
        Err(Error::ActionSignatureCount(818))
    ));
    let mut padded = body.to_vec();
    padded[0] += 1;
    padded.extend_from_slice(&[21, 0x40]);
    assert!(matches!(
        SigningRoundResponse::decode(&padded),
        Err(Error::EnvelopeTooLarge(57_572))
    ));
}

#[test]
fn typed_round_receivers_complete_at_directional_limits() {
    use signing_round::{
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    };
    let request = ordinary(&[53648, 53648]).unwrap();
    let mut tx = UrFragmentEncoder::for_signing_round_request(&request, 420).unwrap();
    let mut rx = SigningRoundRequestReassembler::new();
    for part in 1..=256 {
        let frame = Zeroizing::new(tx.next_fragment().unwrap());
        let result = rx
            .receive(&frame, Duration::from_millis(part * 167))
            .unwrap();
        if part < 256 {
            assert!(matches!(
                result,
                SigningRoundRequestReceiveStatus::Pending {
                    expected_fragments: 256,
                    ..
                }
            ));
        } else {
            assert!(
                matches!(result, SigningRoundRequestReceiveStatus::Complete(decoded) if *decoded == request)
            );
        }
    }

    // Independent shape control. The maximum response has a different member set.
    let value = widest_response().unwrap();
    let tx = UrFragmentEncoder::for_signing_round_response(
        &value,
        signing_limits::RESPONSE_FRAGMENT_BYTES,
    )
    .unwrap();
    let mut rx = SigningRoundResponseReassembler::new();
    for seq in (1..=66).rev() {
        let frame = Zeroizing::new(tx.fragment_with_sequence(seq).unwrap());
        let result = rx.receive(&frame, Duration::ZERO).unwrap();
        if seq == 1 {
            assert!(
                matches!(result, SigningRoundResponseReceiveStatus::Complete(decoded) if *decoded == value)
            );
        } else {
            assert!(matches!(
                result,
                SigningRoundResponseReceiveStatus::Pending {
                    expected_fragments: 66,
                    ..
                }
            ));
        }
    }
}

#[test]
fn full_map_bound_includes_skipped_information_and_rejects_malformed_claims() {
    let request = ordinary(&[65535, 65306]).unwrap();
    let mut body = request.encode_sensitive().unwrap();
    assert_eq!(body.len(), 131070);
    assert_eq!(body[0], 0xa4);
    body[0] = 0xa5;
    body.extend_from_slice(&[21, 0x40]);
    assert!(SigningRoundRequest::decode(&body).unwrap() == request);
    body[131071] = 0x41;
    body.push(0);
    assert!(matches!(
        SigningRoundRequest::decode(&body),
        Err(Error::EnvelopeTooLarge(131073))
    ));
    for key in [9, 10] {
        let truncated = [0xa1, key, 0x99, 0x06, 0x93];
        let kind = if key == 9 {
            UrMessageType::RoundRequest
        } else {
            UrMessageType::RoundResponse
        };
        assert!(matches!(
            Message::decode_for_ur_type(kind.as_str(), &truncated),
            Err(Error::ResourceLimit)
        ));
    }
    let mut body = ordinary(&[1]).unwrap().encode_sensitive().unwrap();
    body[0] = 0xa5;
    body.extend_from_slice(&[21, 0x98, 65]);
    body.extend_from_slice(&[0; 65]);
    assert!(matches!(
        SigningRoundRequest::decode(&body),
        Err(Error::ResourceLimit)
    ));
}

#[test]
fn unified_profile_is_scoped_to_signing() {
    assert_eq!(MAX_SIGNING_RESPONSE_SLOTS, 512);
    for kind in [UrMessageType::RoundRequest, UrMessageType::RoundResponse] {
        let limits = kind.admission();
        let envelope = if kind == UrMessageType::RoundResponse {
            57_570
        } else {
            131_072
        };
        assert_eq!(limits.envelope_bytes, envelope);
        assert_eq!(limits.source_parts, 256);
        assert_eq!(limits.unique_fragments, 512);
        assert_eq!(limits.ingest_attempts, 1_024);
        assert_eq!(limits.cumulative_ur_bytes, 1_572_864);
    }
    for kind in [UrMessageType::Account, UrMessageType::Unknown] {
        let limits = kind.admission();
        assert_eq!(limits.envelope_bytes, 71_680);
        assert_eq!(limits.source_parts, 128);
        assert_eq!(limits.unique_fragments, 256);
        assert_eq!(limits.ingest_attempts, 512);
        assert_eq!(limits.cumulative_ur_bytes, 524_288);
    }
}

#[test]
fn bonsai_tuple_lengths_and_counts_are_pool_and_round_bound() {
    let item = |pool, count: usize, len| {
        SigningRoundResponseItem::new(
            (0..count)
                .map(|i| ActionSignature {
                    pool,
                    action_index: i as u32,
                    signature: vec![0; len].into_boxed_slice(),
                })
                .collect(),
        )
    };
    let build = |children: Vec<SigningRoundResponseItem>| {
        SigningRoundResponse::new_for_pending(
            &ordinary(&vec![1; children.len()]).unwrap(),
            ReviewHash::new([0; 32]),
            children,
            Vec::new(),
            true,
        )
    };
    let pq = PoolId::QuantumSafe;
    let size = signing_limits::PQ_SIGNATURE_BYTES;
    for n in [64, size - 1, size + 1] {
        assert!(build(vec![item(pq, 1, n)]).is_err());
    }
    assert!(build(vec![item(PoolId::Transparent, 1, size)]).is_err());
    assert!(matches!(
        build(vec![item(pq, 9, size), item(pq, 8, size)]),
        Err(Error::ActionSignatureCount(17))
    ));
    let r = build(vec![item(pq, 16, size), item(PoolId::Transparent, 1, 64)]).unwrap();
    assert_eq!(r.limit(), signing_limits::PQ_RESPONSE);
    let encoded = r.encode_sensitive().unwrap();
    assert_eq!(encoded.len(), 125304);
    assert!(matches!(
        SigningRoundResponse::decode(&encoded),
        Err(Error::EnvelopeTooLarge(125304))
    ));
    assert_eq!(
        SigningRoundResponse::decode_for_pending(&encoded, true).unwrap(),
        r
    );
    assert_eq!(
        UrFragmentEncoder::for_signing_round_response(&r, signing_limits::RESPONSE_FRAGMENT_BYTES)
            .unwrap()
            .fragment_count(),
        143
    );
}
