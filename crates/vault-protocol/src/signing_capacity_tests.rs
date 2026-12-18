//! Inert structural fixtures. No signatures or transactions are valid spends.
mod playback;

use super::*;
use pq_transparent::{
    PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentReassembler, PqTransparentReceiveStatus,
    PqTransparentRequest, PqTransparentResponse,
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

fn payment(parents: &[&[u8]]) -> Result<PqTransparentRequest, Error> {
    PqTransparentRequest::new(
        RequestId::new([1; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([2; 32]),
        &[3; 8192],
        parents,
    )
}

#[test]
fn pq_payment_sixteen_from_narrow_request_through_wide_response() {
    let parents = (0..16).map(|i| vec![i; 1024]).collect::<Vec<_>>();
    let request = payment(&parents.iter().map(Vec::as_slice).collect::<Vec<_>>()).unwrap();
    assert_eq!(request.encode().unwrap().len(), 24703);
    let mut encoder = UrFragmentEncoder::for_pq_transparent_request(&request, 300).unwrap();
    assert_eq!(encoder.fragment_count(), 83);
    let mut rx = PqTransparentReassembler::requests(ReassemblyLifetime::Untimed);
    for _ in 1..83 {
        rx.receive(&encoder.next_fragment().unwrap(), Duration::ZERO)
            .unwrap();
    }
    let PqTransparentReceiveStatus::Complete(decoded) = rx
        .receive(&encoder.next_fragment().unwrap(), Duration::ZERO)
        .unwrap()
    else {
        panic!("incomplete request")
    };
    assert!(decoded == request);

    let signatures = (0..16)
        .map(|i| PqInputSignature::new(i, &[0; PQ_SIGNATURE_BYTES]).unwrap())
        .collect();
    let response = PqTransparentResponse::new(&decoded, signatures).unwrap();
    assert_eq!(response.encode().unwrap().len(), 125145);
    let encoder = UrFragmentEncoder::for_pq_transparent_response(&response, 600).unwrap();
    assert_eq!(encoder.fragment_count(), 209);
    let mut rx = PqTransparentReassembler::responses(ReassemblyLifetime::Untimed);
    for seq in (2..=209).rev() {
        rx.receive(
            &encoder.fragment_with_sequence(seq).unwrap(),
            Duration::ZERO,
        )
        .unwrap();
    }
    let PqTransparentReceiveStatus::Complete(decoded) = rx
        .receive(&encoder.fragment_with_sequence(1).unwrap(), Duration::ZERO)
        .unwrap()
    else {
        panic!("incomplete response")
    };
    assert!(decoded == response);
    assert!(PqInputSignature::new(16, &[0; PQ_SIGNATURE_BYTES]).is_err());
}

#[test]
fn shared_and_distinct_parent_counts_do_not_determine_pq_reply_size() {
    let parents: Vec<_> = (0..16).map(|i| vec![i; 1024]).collect();
    let slices: Vec<_> = parents.iter().map(Vec::as_slice).collect();
    for n in 1..=16 {
        for count in 1..=n {
            let request = payment(&slices[..count]).unwrap();
            let body = request.encode().unwrap();
            // Five map fields, one-byte array header and three-byte string lengths.
            assert_eq!(body.len(), 8271 + count * 1027);
            let decoded = PqTransparentRequest::decode(&body).unwrap();
            assert!(decoded == request);
            for width in [300, 600] {
                let tx = UrFragmentEncoder::for_pq_transparent_request(&decoded, width).unwrap();
                assert_eq!(tx.fragment_count(), body.len().div_ceil(width));
            }
            let signatures = (0..n)
                .map(|i| PqInputSignature::new(i as u32, &[0; PQ_SIGNATURE_BYTES]).unwrap())
                .collect();
            let reply = PqTransparentResponse::new(&decoded, signatures).unwrap();
            let bytes = reply.encode().unwrap();
            assert_eq!(bytes.len(), 73 + n * 7817);
            let returned = PqTransparentResponse::decode(&bytes).unwrap();
            assert!(returned == reply);
            returned.verify_binding(&request).unwrap();
            let other = payment(&slices[..if count == 1 { 2 } else { 1 }]).unwrap();
            assert_eq!(
                returned.verify_binding(&other),
                Err(Error::RequestBindingMismatch)
            );
            let tx = UrFragmentEncoder::for_pq_transparent_response(&returned, 600).unwrap();
            assert_eq!(tx.fragment_count(), bytes.len().div_ceil(600));
        }
    }
}

#[test]
fn exact_parent_envelopes_and_one_byte_overflow() {
    for (size, limit, piece, count) in [(68481, 76800, 300, 256), (122753, 131072, 600, 219)] {
        let mut parents = (0..16).map(|i| vec![i; size / 16]).collect::<Vec<_>>();
        parents[0].extend(vec![0; size % 16]);
        let request = payment(&parents.iter().map(Vec::as_slice).collect::<Vec<_>>()).unwrap();
        assert_eq!(request.encode().unwrap().len(), limit);
        let encoder = UrFragmentEncoder::for_pq_transparent_request(&request, piece).unwrap();
        assert_eq!(encoder.fragment_count(), count);
        parents[0].push(0);
        let over = payment(&parents.iter().map(Vec::as_slice).collect::<Vec<_>>());
        if piece == 300 {
            assert!(matches!(
                UrFragmentEncoder::for_pq_transparent_request(&over.unwrap(), piece),
                Err(Error::FragmentCountLimit(257))
            ));
        } else {
            assert!(matches!(over, Err(Error::EnvelopeTooLarge(131073))));
        }
    }
}

#[test]
fn sensitive_response_limit_and_reordered_reassembly() {
    for (kind, limit, piece) in [
        (UrMessageType::RoundResponse, 131_072, 512),
        (UrMessageType::PqResponse, 131_072, 512),
    ] {
        let encoder = UrFragmentEncoder::from_sensitive_envelope(
            Zeroizing::new(vec![42; limit]),
            piece,
            kind.as_str(),
        )
        .unwrap();
        assert_eq!(encoder.fragment_count(), 256);
        let mut rx = BoundedUrReassembler::new(ReassemblyLifetime::Untimed, kind.codec_limits())
            .with_family(kind);
        if kind == UrMessageType::RoundResponse {
            rx.pending_response = Some(UNIFIED_TRANSPORT);
        }
        for seq in (1..=256).rev() {
            let frame = encoder.fragment_with_sequence(seq).unwrap();
            let result = rx
                .receive(&frame, Duration::ZERO, |body| Ok(body.len()))
                .unwrap();
            if seq == 1 {
                assert!(matches!(result, BoundedReceiveStatus::Complete(n) if n == limit));
            }
        }
        assert_eq!(
            UrFragmentEncoder::from_sensitive_envelope(
                Zeroizing::new(vec![42; limit + 1]),
                600,
                kind.as_str()
            )
            .map(|_| ()),
            Err(Error::EnvelopeTooLarge(limit + 1))
        );
    }
}

#[test]
fn signing_sessions_share_receive_budgets_and_reset() {
    for family in [
        UrMessageType::RoundRequest,
        UrMessageType::RoundResponse,
        UrMessageType::PqRequest,
        UrMessageType::PqResponse,
    ] {
        let mut encoder = ur::Encoder::new(&[42; 601], 600, family.as_str()).unwrap();
        let frame = encoder.next_part().unwrap();
        let mut rx = BoundedUrReassembler::new(ReassemblyLifetime::Untimed, STANDARD_UR_ADMISSION);
        rx.receive(&frame, Duration::ZERO, |_| Ok(())).unwrap();
        assert_eq!(rx.limits.source_parts, 256);
        assert_eq!(rx.limits.unique_fragments, 512);
        assert_eq!(rx.limits.ingest_attempts, 1024);
        assert_eq!(rx.limits.cumulative_ur_bytes, 1572864);
        rx.attempts = 1023;
        rx.receive(&frame, Duration::ZERO, |_| Ok(())).unwrap();
        assert!(matches!(
            rx.receive(&frame, Duration::ZERO, |_| Ok(())),
            Err(Error::IngestAttemptLimit)
        ));
        assert_eq!(rx.limits.source_parts, 128);
    }
}
use logical_manifest::LogicalOperationId;
use signing_round::{
    SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse, SigningRoundResponseItem,
};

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
        (vec![1; 64], 4980, 600, 9),
        (vec![1; 64], 4980, 300, 17),
        (vec![65535, 65308], 131072, 600, 219),
        (vec![38285, 38286], 76800, 300, 256),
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
    let narrow = ordinary(&[38285, 38287]).unwrap();
    assert!(matches!(
        UrFragmentEncoder::for_signing_round_request(&narrow, 300),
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
    // takes 96 primary frames.
    assert_eq!(
        signing_limits::ORDINARY_RESPONSE,
        ResponseLimit {
            bytes: 57_570,
            frames: 96
        }
    );
    // A synthetic low-index response with the bench's member split is narrower.
    let packed = response(817, 0).unwrap();
    assert_eq!(packed.children().len(), 13);
    assert_eq!(
        UrFragmentEncoder::for_signing_round_response(&packed, 600)
            .unwrap()
            .fragment_count(),
        95
    );
}

#[test]
fn widest_admitted_response_fills_the_derived_ceiling() {
    let value = widest_response().unwrap();
    let body = value.encode_sensitive().unwrap();
    assert_eq!(body.len(), signing_limits::ORDINARY_RESPONSE.bytes);
    assert!(SigningRoundResponse::decode(&body).unwrap() == value);
    assert_eq!(
        UrFragmentEncoder::for_signing_round_response(&value, 600)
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
fn account_keeps_its_own_transport_and_body_limits() {
    let kind = UrMessageType::Account;
    let mut encoder = ur::Encoder::new(&[42; 1290], 10, kind.as_str()).unwrap();
    let mut receiver = UrReassembler::new();
    assert_eq!(
        receiver.receive(&encoder.next_part().unwrap(), Duration::ZERO),
        Err(Error::FragmentCountLimit(129))
    );
    assert_eq!(kind.admission().envelope_bytes, 70 * 1024);
    // A canonical map containing two independently permitted information
    // values still exceeds the account-specific 2 KiB bound.
    let mut account = minicbor::Encoder::new(Vec::new());
    account
        .map(2)
        .unwrap()
        .u8(24)
        .unwrap()
        .bytes(&[0; 1024])
        .unwrap()
        .u8(25)
        .unwrap()
        .bytes(&[0; 1024])
        .unwrap();
    assert!(matches!(
        Message::decode_for_ur_type(kind.as_str(), &account.into_writer()),
        Err(Error::ResourceLimit)
    ));
    assert!(matches!(
        Message::decode_for_ur_type(kind.as_str(), &[0; 71681]),
        Err(Error::EnvelopeTooLarge(71681))
    ));
}

#[test]
fn family_specific_metadata_and_duplicate_budgets() {
    for family in [
        UrMessageType::RoundRequest,
        UrMessageType::RoundResponse,
        UrMessageType::PqRequest,
        UrMessageType::PqResponse,
    ] {
        let mut rx = BoundedUrReassembler::new(ReassemblyLifetime::Untimed, STANDARD_UR_ADMISSION)
            .with_family(family);
        let frame = |size, piece| {
            ur::Encoder::new(&vec![42; size], piece, family.as_str())
                .unwrap()
                .next_part()
                .unwrap()
        };
        // An ordinary response has its own derived envelope ceiling.
        let limit = family.admission().envelope_bytes;
        let piece = limit.min(76800) / 256;
        for (size, piece, error) in [
            (
                limit + 1,
                600,
                Error::ClaimedMessageLength(limit as u32 + 1),
            ),
            (256 * piece + 1, piece, Error::FragmentCountLimit(257)),
        ] {
            assert!(
                matches!(rx.receive(&frame(size,piece),Duration::ZERO, |_| Ok(())), Err(e) if e == error)
            );
        }
        let first = frame(256 * piece, piece);
        rx.receive(&first, Duration::ZERO, |_| Ok(())).unwrap();
        rx.cumulative_bytes = 1572864 - first.len();
        assert!(matches!(
            rx.receive(&first, Duration::ZERO, |_| Ok(())),
            Ok(BoundedReceiveStatus::Duplicate { .. })
        ));
        assert_eq!(rx.cumulative_bytes, 1572864);
        rx.reset();
        rx.cumulative_bytes = 1572864 - first.len() + 1;
        assert!(matches!(
            rx.receive(&first, Duration::ZERO, |_| Ok(())),
            Err(Error::CumulativeByteLimit)
        ));
        assert!(rx.seen.is_empty());
        for i in 0..511u32 {
            rx.seen.insert(Sha256::digest(i.to_be_bytes()).into(), 0);
        }
        rx.receive(&first, Duration::ZERO, |_| Ok(())).unwrap();
        assert_eq!(rx.seen.len(), 512);
        let mut sender = ur::Encoder::new(&vec![42; 256 * piece], piece, family.as_str()).unwrap();
        sender.next_part().unwrap();
        let second = sender.next_part().unwrap();
        assert!(matches!(
            rx.receive(&second, Duration::ZERO, |_| Ok(())),
            Err(Error::UniqueFragmentLimit)
        ));
        let second = first.replacen("/1-", "/1025-", 1);
        assert!(matches!(
            rx.receive(&second, Duration::ZERO, |_| Ok(())),
            Err(Error::SequenceNumberLimit(1025))
        ));
    }
}

#[test]
fn oversized_pq_arrays_and_indices_fail_before_transport() {
    assert!(matches!(
        payment(&[&[1][..]; 17]),
        Err(Error::ResourceLimit)
    ));
    assert!(matches!(
        payment(&[&[1; 57344][..]; 16]),
        Err(Error::EnvelopeTooLarge(925823))
    ));
    assert!(matches!(payment(&[&[1; 57345]]), Err(Error::ResourceLimit)));
    assert!(matches!(
        PqInputSignature::new(16, &[0; PQ_SIGNATURE_BYTES]),
        Err(Error::ResourceLimit)
    ));
    let mut e = minicbor::Encoder::new(Vec::new());
    e.map(3)
        .unwrap()
        .u8(2)
        .unwrap()
        .bytes(&[0; 32])
        .unwrap()
        .u8(3)
        .unwrap()
        .bytes(&[1; 32])
        .unwrap()
        .u8(4)
        .unwrap()
        .array(17)
        .unwrap();
    for i in 0..17 {
        e.array(2).unwrap().u32(i).unwrap().bytes(&[]).unwrap();
    }
    assert!(matches!(
        PqTransparentResponse::decode(&e.into_writer()),
        Err(Error::ResourceLimit)
    ));
}

#[test]
fn indexed_repair_frames_fit_two_complete_passes() {
    use std::collections::HashSet;
    for (bytes, coarse, slots, distinct) in [
        (601, vec![200, 100], 511, 262),
        (12800, vec![200, 100], 511, 412),
        (57570, vec![], 502, 473),
        (125145, vec![], 509, 499),
        (131072, vec![], 498, 489),
    ] {
        let kind = if bytes > signing_limits::ORDINARY_RESPONSE.bytes {
            UrMessageType::PqResponse
        } else {
            UrMessageType::RoundResponse
        };
        let make = |piece| {
            UrFragmentEncoder::from_sensitive_envelope(
                Zeroizing::new(vec![0x42; bytes]),
                piece,
                kind.as_str(),
            )
            .unwrap()
        };
        let primary = make(600);
        let k = primary.fragment_count();
        let mut seen = HashSet::new();
        let mut text = 0;
        let mut total = 0;
        let mut charge = |sender: &UrFragmentEncoder, seq: u32| {
            let frame = Zeroizing::new(sender.fragment_with_sequence(seq).unwrap());
            let part = preflight(&frame, kind.admission()).unwrap();
            assert_eq!(part.sequence, seq);
            assert_eq!(
                part.metadata.unwrap().sequence_count as usize,
                sender.fragment_count()
            );
            assert!((1..=1024).contains(&seq));
            seen.insert((sender.fragment_count(), seq));
            text += frame.len();
            total += 1;
        };
        for seq in 1..=k as u32 {
            charge(&primary, seq);
        }
        let mut counts = Vec::new();
        for piece in coarse {
            let sender = make(piece);
            assert!(sender.fragment_count() <= 128);
            counts.push(sender.fragment_count());
            for seq in 1..=sender.fragment_count() as u32 {
                charge(&sender, seq);
            }
        }
        let budget = signing_response_repair_budget(k, &counts).unwrap();
        let tail = primary.repair_tail(budget).unwrap();
        assert_eq!(tail.len(), repair_tail_len(k, budget));
        for (i, seq) in tail.into_iter().enumerate() {
            if i % repair_interval(k) == 0 {
                assert_eq!(seq as usize, i / repair_interval(k) % k + 1);
            } else {
                assert!(seq as usize > k);
            }
            charge(&primary, seq);
        }
        assert_eq!((total, seen.len()), (slots, distinct));
        assert!(total * 2 <= 1024);
        assert!(text * 2 <= 1572864);
        if bytes == 125145 {
            assert!(text * 2 <= 1293878);
        }
    }
}

#[test]
fn response_groups_are_maximal_at_every_length() {
    assert!(signing_response_repair_budget(257, &[]).is_err());
    assert!(signing_response_repair_budget(22, &[64, 129]).is_err());
    assert!(signing_response_repair_budget(22, &[22]).is_err());
    assert!(signing_response_repair_budget(22, &[64, 128, 200]).is_err());
    let mut violations = 0;
    for size in 1usize..=131072 {
        let k = size.div_ceil(600);
        let mut coarse = Vec::new();
        for width in [200, 100] {
            let count = size.div_ceil(width);
            if count > 128 {
                break;
            }
            if count > coarse.last().copied().unwrap_or(k) {
                coarse.push(count);
            }
        }
        let originals = k + coarse.iter().sum::<usize>();
        let budget = signing_response_repair_budget(k, &coarse).unwrap();
        let m = repair_interval(k);
        let length = repair_tail_len(k, budget);
        let slots = originals + length;
        assert_eq!(length % m, 0);
        assert!(slots * 2 <= 1024 && slots - length / m <= 512);
        assert!(k == 1 || (slots + m) * 2 > 1024);
        if (originals + repair_tail_len(k, 512 - originals)) * 2 > 1024 {
            violations += 1;
        }
    }
    assert_eq!(violations, 109200);
}

#[test]
fn typed_round_receivers_complete_at_directional_limits() {
    use signing_round::{
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    };
    let request = ordinary(&[38285, 38286]).unwrap();
    let mut tx = UrFragmentEncoder::for_signing_round_request(&request, 300).unwrap();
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
    let tx = UrFragmentEncoder::for_signing_round_response(&value, 600).unwrap();
    let mut rx = SigningRoundResponseReassembler::new();
    for seq in (1..=96).rev() {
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
                    expected_fragments: 96,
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
    assert_eq!(pq_transparent::MAX_PQ_FUNDING_TRANSACTIONS, 16);
    for kind in [
        UrMessageType::RoundRequest,
        UrMessageType::RoundResponse,
        UrMessageType::PqRequest,
        UrMessageType::PqResponse,
    ] {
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
        SigningRoundResponse::new(
            &ordinary(&vec![1; children.len()]).unwrap(),
            ReviewHash::new([0; 32]),
            children,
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
    assert_eq!(SigningRoundResponse::decode(&encoded).unwrap(), r);
    assert_eq!(
        UrFragmentEncoder::for_signing_round_response(&r, 600)
            .unwrap()
            .fragment_count(),
        209
    );
}
