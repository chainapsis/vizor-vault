//! Inert structural fixtures. No signatures or transactions are valid spends.
use super::*;
use pq_transparent::{
    PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentReassembler, PqTransparentReceiveStatus,
    PqTransparentRequest, PqTransparentResponse,
};

std::thread_local! {
    pub(super) static MEASUREMENT: std::cell::Cell<Option<SigningLimits>> = const { std::cell::Cell::new(None) };
}

struct Measurement;

impl Drop for Measurement {
    fn drop(&mut self) {
        MEASUREMENT.set(None);
    }
}

fn measure() -> Measurement {
    const SIGNING: UrAdmissionLimits = UrAdmissionLimits {
        envelope_bytes: 131072,
        source_parts: 256,
        unique_fragments: 512,
        ingest_attempts: 1024,
        cumulative_ur_bytes: 1572864,
    };
    assert!(MEASUREMENT.get().is_none());
    MEASUREMENT.set(Some(SigningLimits {
        request: SIGNING,
        response_and_pq: SIGNING,
        members: 1683,
        signatures: 1896,
        total_pczt: 130843,
        pq_inputs: 16,
    }));
    Measurement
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
    let _policy = measure();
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
fn exact_parent_envelopes_and_one_byte_overflow() {
    let _policy = measure();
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
    let _policy = measure();
    for kind in [UrMessageType::RoundResponse, UrMessageType::PqResponse] {
        let encoder = UrFragmentEncoder::from_sensitive_envelope(
            Zeroizing::new(vec![42; 131072]),
            512,
            kind.as_str(),
        )
        .unwrap();
        assert_eq!(encoder.fragment_count(), 256);
        let mut rx = BoundedUrReassembler::new(ReassemblyLifetime::Untimed, STANDARD_UR_ADMISSION)
            .with_family(kind);
        for seq in (1..=256).rev() {
            let frame = encoder.fragment_with_sequence(seq).unwrap();
            let result = rx
                .receive(&frame, Duration::ZERO, |body| Ok(body.len()))
                .unwrap();
            if seq == 1 {
                assert!(matches!(result, BoundedReceiveStatus::Complete(131072)));
            }
        }
        assert!(matches!(
            UrFragmentEncoder::from_sensitive_envelope(
                Zeroizing::new(vec![42; 131073]),
                600,
                kind.as_str()
            ),
            Err(Error::EnvelopeTooLarge(131073))
        ));
    }
}

#[test]
fn signing_sessions_share_receive_budgets_and_reset() {
    let _policy = measure();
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
    let _policy = measure();
    for (sizes, bytes, piece, count) in [
        (vec![1; 1683], 131071, 600, 219),
        (vec![1; 987], 76783, 300, 256),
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
    assert!(ordinary(&[1; 1684]).is_err());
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
                signature: [0; 64],
            })
            .collect();
        items.push(SigningRoundResponseItem::new(actions));
    }
    SigningRoundResponse::new(&request, ReviewHash::new([1; 32]), items)
}

#[test]
fn independent_response_signature_and_byte_limits_are_separate() {
    let _policy = measure();
    for (n, extra, size) in [(1111, 0, 76839), (1896, 0, 131030), (1896, 42, 131072)] {
        let value = response(n, extra).unwrap();
        let body = value.encode_sensitive().unwrap();
        assert_eq!(body.len(), size);
        assert!(SigningRoundResponse::decode(&body).unwrap() == value);
        assert_eq!(
            UrFragmentEncoder::for_signing_round_response(&value, 600)
                .unwrap()
                .fragment_count(),
            size.div_ceil(600)
        );
    }
    assert!(matches!(
        response(1896, 43),
        Err(Error::EnvelopeTooLarge(131073))
    ));
    assert!(matches!(
        response(1897, 0),
        Err(Error::ActionSignatureCount(1897))
    ));
}

#[test]
fn measurement_does_not_change_product_or_account_admission() {
    assert!(ordinary(&[1; 41]).is_err());
    assert!(response(97, 0).is_err());
    assert!(payment(&[&[1][..]; 4]).is_err());
    {
        let _policy = measure();
        assert!(ordinary(&[1; 41]).is_ok());
        assert!(response(97, 0).is_ok());
        assert!(payment(&[&[1][..]; 4]).is_ok());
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
        assert!(
            std::thread::spawn(|| ordinary(&[1; 41]).is_err())
                .join()
                .unwrap()
        );
    }
    assert!(ordinary(&[1; 41]).is_err());
    assert!(response(97, 0).is_err());
    assert!(payment(&[&[1][..]; 4]).is_err());
}

#[test]
fn family_specific_metadata_and_duplicate_budgets() {
    let _policy = measure();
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
        for (size, piece, error) in [
            (131073, 600, Error::ClaimedMessageLength(131073)),
            (76801, 300, Error::FragmentCountLimit(257)),
        ] {
            assert!(
                matches!(rx.receive(&frame(size,piece),Duration::ZERO, |_| Ok(())), Err(e) if e == error)
            );
        }
        let first = frame(76800, 300);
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
        let mut sender = ur::Encoder::new(&[42; 76800], 300, family.as_str()).unwrap();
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
    let _policy = measure();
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
