use super::*;
use crate::{BONSAI_LITE_SIGNATURE_BYTES, QrFrameEncoder, RequestId, compute_body_digest};

fn request(format: RequestFormat) -> SigningRoundRequest {
    let bytes = match format {
        RequestFormat::Pczt => b"PCZT".as_slice(),
        RequestFormat::HwksKeySwitch => b"HWKS\x10\x01",
        RequestFormat::HwksPqShielded => b"HWKS\x10\x03",
    };
    let account = AccountCommitment::new([1; 32]);
    let network = NetworkId::Testnet;
    let request = SigningRequest::with_format(
        RequestId::new([2; 32]),
        network,
        account,
        format,
        bytes.to_vec(),
    )
    .unwrap();
    SigningRoundRequest::new(
        LogicalOperationId::new([3; 32]),
        network,
        account,
        vec![SigningRoundRequestChild::new(0, request)],
    )
    .unwrap()
}

fn response(
    request: &SigningRoundRequest,
    item: SigningRoundResponseItem,
) -> Result<SigningRoundResponse, Error> {
    SigningRoundResponse::new(request, ReviewHash::new([4; 32]), vec![item])
}

#[test]
fn typed_preimages_separate_identical_bytes_and_canonical_requests() {
    use RequestFormat::*;
    let digest = |format| {
        compute_body_digest(
            RequestId::new([2; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([1; 32]),
            format,
            b"same",
        )
        .unwrap()
    };
    assert_ne!(digest(Pczt), digest(HwksKeySwitch));
    assert_ne!(digest(Pczt), digest(HwksPqShielded));
    assert_ne!(digest(HwksKeySwitch), digest(HwksPqShielded));
    for format in [HwksKeySwitch, HwksPqShielded] {
        let original = request(format);
        let bytes = original.encode().unwrap();
        assert_eq!(SigningRoundRequest::decode(&bytes).unwrap(), original);
        assert_eq!(
            crate::protobuf::decode_frame(MessageKind::RoundRequest, Zeroizing::new(bytes.clone()))
                .unwrap(),
            crate::Message::SigningRoundRequest(Box::new(original))
        );
        // Small transaction, one-byte length after the 70-byte header and tag.
        assert_eq!(&bytes[bytes.len() - 2..], &[40, format as u8]);
        for suffix in [
            &[][..],
            &[40, 0],
            &[40, 3],
            &[40, 1, 40, 1],
            &[40, 129, 0],
            &[48, 1],
            &[40, 3 - format as u8],
        ] {
            let mut bad = bytes[..bytes.len() - 2].to_vec();
            bad.extend(suffix);
            bad[71] = (bad.len() - 72) as u8;
            assert!(SigningRoundRequest::decode(&bad).is_err());
        }
    }
}

#[test]
fn only_one_bound_authorization_per_member() {
    let payment = request(RequestFormat::HwksPqShielded);
    let switch = request(RequestFormat::HwksKeySwitch);
    let signature = |n| SigningRoundResponseItem::pq_shielded(vec![5; n]);
    for n in [
        0,
        BONSAI_LITE_SIGNATURE_BYTES - 1,
        BONSAI_LITE_SIGNATURE_BYTES + 1,
    ] {
        assert!(signature(n).is_err());
    }
    assert!(SigningRoundResponseItem::key_switch(vec![]).is_err());
    assert!(response(&switch, signature(8954).unwrap()).is_err());
    assert!(
        response(
            &payment,
            SigningRoundResponseItem::key_switch(vec![6; 8954]).unwrap()
        )
        .is_err()
    );
    let value = response(&payment, signature(8954).unwrap()).unwrap();
    let wire = value.encode().unwrap();
    assert_eq!(
        SigningRoundResponse::decode_for_request(&wire, &payment, false).unwrap(),
        value
    );
    assert!(SigningRoundResponse::decode_for_pending(&wire, true).is_err());
    assert!(SigningRoundResponse::decode_for_request(&wire, &switch, false).is_err());
    let wire = response(
        &switch,
        SigningRoundResponseItem::key_switch(vec![7]).unwrap(),
    )
    .unwrap()
    .encode()
    .unwrap();
    for member in [
        &[42, 0][..],
        &[42, 1, 7, 42, 1, 7],
        &[42, 1, 7, 34, 1, 1],
        &[34, 1, 1],
        &[42, 129, 0, 7],
        &[50, 1, 7],
        &[42, 1, 7, 10, 1, 1],
    ] {
        let mut bad = wire[..wire.len() - 4].to_vec();
        bad.push(member.len() as u8);
        bad.extend(member);
        assert!(SigningRoundResponse::decode_for_request(&bad, &switch, false).is_err());
    }
}

#[test]
fn key_switch_budget_includes_framing_and_requires_dense_large_responses() {
    let req = request(RequestFormat::HwksKeySwitch);
    let proof = |n| {
        response(
            &req,
            SigningRoundResponseItem::key_switch(vec![8; n]).unwrap(),
        )
    };
    // Fixed 138-byte response header and two four-byte length delimiters.
    let max = 131_072 - 146;
    assert!(matches!(
        proof(max + 1),
        Err(Error::EnvelopeTooLarge(131_073))
    ));
    for n in [55_414, 56_448 - 146, 56_449 - 146, 56_278, 60_000, max] {
        let value = proof(n).unwrap();
        let wire = value.encode().unwrap();
        assert_eq!(wire.len(), n + 146);
        assert_eq!(value.limit(), signing_limits::PQ_RESPONSE);
        assert!(SigningRoundResponse::decode(&wire).is_err());
        assert_eq!(
            SigningRoundResponse::decode_for_request(&wire, &req, false).unwrap(),
            value
        );
        let coarse = QrFrameEncoder::for_signing_round_response(&value, 441);
        assert_eq!(coarse.is_ok(), wire.len() <= 56_448);
        if let Ok(encoder) = coarse {
            assert!(encoder.fragment_count() <= crate::MAX_FRAGMENT_COUNT as usize);
        }
        if n == 60_000 {
            assert!(
                QrFrameEncoder::for_signing_round_response(&value, 882)
                    .unwrap()
                    .with_packing(1)
                    .is_err()
            );
            assert!(
                QrFrameEncoder::new(
                    &crate::Message::SigningRoundResponse(Box::new(proof(n).unwrap())),
                    441
                )
                .is_err()
            );
        }
        let mut encoder = QrFrameEncoder::for_signing_round_response(&value, 882).unwrap();
        let mut rx = SigningRoundResponseReassembler::for_request_untimed(&req, false);
        let mut received = None;
        for _ in 0..encoder.fragment_count() {
            if let SigningRoundResponseReceiveStatus::Complete(r) = rx
                .receive(&encoder.next_frame().unwrap(), Duration::ZERO)
                .unwrap()
            {
                received = Some(*r);
            }
        }
        assert_eq!(received, Some(value));
    }
}

#[test]
fn key_switch_repairs_recover_dropped_primary_frames() {
    let req = request(RequestFormat::HwksKeySwitch);
    let value = response(
        &req,
        SigningRoundResponseItem::key_switch(vec![2; 55_414]).unwrap(),
    )
    .unwrap();
    for piece in [441, crate::DEFAULT_FRAGMENT_DATA_BYTES, 882] {
        let encoder = QrFrameEncoder::for_signing_round_response(&value, piece).unwrap();
        let count = encoder.fragment_count() as u32;
        let mut rx = SigningRoundResponseReassembler::for_request_untimed(&req, false);
        let mut recovered = false;
        for seq in 1..=2 * count {
            if seq % 5 == 0 {
                continue;
            }
            let frame = encoder.frame_with_sequence(seq).unwrap();
            if let SigningRoundResponseReceiveStatus::Complete(actual) =
                rx.receive(&frame, Duration::ZERO).unwrap()
            {
                assert!(seq > count);
                assert_eq!(*actual, value);
                recovered = true;
                break;
            }
        }
        assert!(recovered);
    }
}

#[test]
fn hwks_version_and_kind_must_both_match() {
    for (format, kind) in [
        (RequestFormat::HwksKeySwitch, 1),
        (RequestFormat::HwksPqShielded, 3),
    ] {
        for (version, tag) in [
            (14, 3),
            (14, 5),
            (15, kind),
            (15, 5),
            (16, 4 - kind),
            (16, 5),
        ] {
            let body = [b"HWKS".as_slice(), &[version, tag]].concat();
            assert_eq!(format.validate(&body), Err(Error::UnsupportedRequest));
        }
    }
}

#[test]
fn hybrid_payments_use_the_bound_v16_payment_envelope() {
    let mut rounds = vec![];
    for (net, bytes) in [
        (
            NetworkId::Mainnet,
            include_bytes!("../../../vizor-vault-store/tests/hwks/mainnet-hybrid-payment.hwks")
                .as_slice(),
        ),
        (
            NetworkId::Testnet,
            include_bytes!("../../../vizor-vault-store/tests/hwks/hybrid-payment.hwks").as_slice(),
        ),
    ] {
        let account = AccountCommitment::new([1; 32]);
        let child = SigningRequest::with_format(
            RequestId::new([2; 32]),
            net,
            account,
            RequestFormat::HwksPqShielded,
            bytes.to_vec(),
        )
        .unwrap();
        let round = SigningRoundRequest::new(
            LogicalOperationId::new([3; 32]),
            net,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let mut wire = round.encode().unwrap();
        assert_eq!(SigningRoundRequest::decode(&wire).unwrap(), round);
        let offset = wire.windows(bytes.len()).position(|w| w == bytes).unwrap();
        wire[offset + bytes.len() - 3] ^= 1;
        assert!(SigningRoundRequest::decode(&wire).is_err());
        rounds.push(round);
    }
    let signed = response(
        &rounds[0],
        SigningRoundResponseItem::pq_shielded(vec![5; BONSAI_LITE_SIGNATURE_BYTES]).unwrap(),
    )
    .unwrap();
    let encoded = signed.encode().unwrap();
    assert_eq!(
        SigningRoundResponse::decode_for_request(&encoded, &rounds[0], false).unwrap(),
        signed
    );
    assert!(SigningRoundResponse::decode_for_request(&encoded, &rounds[1], false).is_err());
}
