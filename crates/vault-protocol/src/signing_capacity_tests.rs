//! Inert structural fixtures. No signatures or transactions are valid spends.
use super::*;
use pq_transparent::{
    PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentReassembler, PqTransparentReceiveStatus,
    PqTransparentRequest, PqTransparentResponse,
};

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
