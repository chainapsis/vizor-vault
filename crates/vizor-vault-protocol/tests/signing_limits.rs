use vizor_vault_protocol::{
    MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_SIGNING_ENVELOPE_BYTES,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, MAX_SIGNING_ROUND_MEMBERS,
    MAX_SIGNING_TOTAL_PCZT_BYTES, signing_limits::MAX_PQ_INPUTS,
};

#[test]
fn ordinary_signing_stays_within_product_limits() {
    assert_eq!((MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT), (71680, 128));
    let actual = (
        MAX_SIGNING_ENVELOPE_BYTES,
        MAX_SIGNING_TOTAL_PCZT_BYTES,
        MAX_SIGNING_ROUND_MEMBERS,
        MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
        MAX_PQ_INPUTS,
    );
    // Members and signatures equal the measured device maxima; the response
    // ceiling is the widest encoding those counts admit.
    assert_eq!(actual, (131_072, 130_843, 64, 817, 16));
    let response = vizor_vault_protocol::signing_limits::ORDINARY_RESPONSE;
    assert_eq!((response.bytes, response.frames), (57_570, 66));
}

#[test]
fn pq_uses_the_same_transport_and_its_own_response_budget() {
    use vizor_vault_protocol::signing_limits as limits;
    assert_eq!((MAX_PQ_INPUTS, limits::MAX_PQ_OUTPUTS), (16, 16));
    assert_eq!(limits::RESPONSE_FRAGMENT_BYTES, 882);
    let response = limits::PQ_RESPONSE;
    assert_eq!((response.bytes, response.frames), (131_072, 149));
}

/// `bytes` with thousands separators, as PROTOCOL.md writes it.
fn grouped(bytes: usize) -> String {
    let digits = bytes.to_string();
    let mut out = String::new();
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            out.push(',');
        }
        out.push(digit);
    }
    out
}

#[test]
fn the_protocol_states_each_direction_of_the_round_limits() {
    use vizor_vault_protocol::signing_limits as limits;
    let text = include_str!("../PROTOCOL.md")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let request = format!(
        "A signing round request body is at most {} KiB.",
        MAX_SIGNING_ENVELOPE_BYTES / 1024
    );
    let ordinary = limits::ORDINARY_RESPONSE;
    let ordinary = format!(
        "is at most {} canonical bytes and {} primary frames.",
        grouped(ordinary.bytes),
        ordinary.frames
    );
    let bonsai = limits::PQ_RESPONSE;
    let bonsai = format!(
        "rises to {} bytes and {} primary frames only when a verified member requires a Bonsai signature.",
        grouped(bonsai.bytes),
        bonsai.frames
    );
    for statement in [request, ordinary, bonsai] {
        assert!(text.contains(&statement), "PROTOCOL.md: {statement}");
    }
    assert_eq!(grouped(57_570), "57,570");
}

#[test]
fn every_byte_budget_follows_the_transport_envelope() {
    use vizor_vault_protocol::{MAX_PCZT_BYTES, signing_limits as limits};
    assert_eq!(MAX_PCZT_BYTES, MAX_SIGNING_ENVELOPE_BYTES / 2);
    assert_eq!(
        (MAX_PCZT_BYTES, MAX_SIGNING_TOTAL_PCZT_BYTES),
        (65_536, 130_843)
    );
    // Review budgets: the PCZT budget times its factor, plus an eighth.
    assert_eq!(
        (
            limits::MAX_REVIEW_PROTOBUF_BYTES,
            limits::MEMBER_JSON_BYTES,
            limits::REVIEW_JSON_BYTES
        ),
        (
            (65_536usize * 11).div_ceil(8) * 9 / 8,
            (65_536usize * 15).div_ceil(4) * 9 / 8,
            (130_843usize * 15).div_ceil(4) * 9 / 8,
        )
    );
    println!(
        "review Protobuf {}, member JSON {}, round review JSON {}",
        limits::MAX_REVIEW_PROTOBUF_BYTES,
        limits::MEMBER_JSON_BYTES,
        limits::REVIEW_JSON_BYTES
    );
}

/// A request of children with PCZTs of these lengths.
fn request_of(
    lengths: &[usize],
) -> Result<vizor_vault_protocol::signing_round::SigningRoundRequest, vizor_vault_protocol::Error> {
    use vizor_vault_protocol::{
        AccountCommitment, NetworkId, RequestId, SigningRequest,
        logical_manifest::LogicalOperationId,
        signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    };
    let account = AccountCommitment::new([0x22; 32]);
    let children = lengths
        .iter()
        .enumerate()
        .map(|(index, &length)| {
            let mut id = [0; 32];
            id[..4].copy_from_slice(&(index as u32 + 1).to_be_bytes());
            let child = SigningRequest::new(
                RequestId::new(id),
                NetworkId::Testnet,
                account,
                vec![(index % 255 + 1) as u8; length],
            )
            .unwrap();
            SigningRoundRequestChild::new(index as u32, child)
        })
        .collect();
    SigningRoundRequest::new(
        LogicalOperationId::new([0x33; 32]),
        NetworkId::Testnet,
        account,
        children,
    )
}

#[test]
fn the_request_framing_is_exact_for_every_head_and_member_count() {
    use vizor_vault_protocol::{MAX_PCZT_BYTES, signing_round_request_framing};
    let mut shapes: Vec<Vec<usize>> = [
        0usize,
        56,
        57,
        127,
        128,
        16_310,
        16_311,
        16_313,
        16_314,
        16_383,
        16_384,
        65_535,
        MAX_PCZT_BYTES,
    ]
    .into_iter()
    .map(|length| vec![length.max(1)])
    .collect();
    shapes.push(vec![
        MAX_PCZT_BYTES - 1,
        MAX_SIGNING_TOTAL_PCZT_BYTES - (MAX_PCZT_BYTES - 1),
    ]);
    shapes.push(vec![MAX_PCZT_BYTES, 1]);
    for members in [23, 24, 25, MAX_SIGNING_ROUND_MEMBERS] {
        shapes.push((0..members).map(|n| [1, 23, 24, 300][n % 4]).collect());
    }
    for lengths in shapes {
        let request = request_of(&lengths).unwrap();
        let pczt: usize = lengths.iter().sum();
        assert_eq!(
            request.encode().unwrap().len(),
            pczt + signing_round_request_framing(&lengths),
            "{} children",
            lengths.len()
        );
    }
}

#[test]
fn the_pczt_budget_is_the_most_any_request_carries() {
    use vizor_vault_protocol::MAX_PCZT_BYTES;
    // Both policies apply independently. Protobuf lengths leave five
    // spare bytes with two large children even at the payload limit.
    for first in [MAX_PCZT_BYTES - 1, MAX_PCZT_BYTES] {
        let second = MAX_SIGNING_TOTAL_PCZT_BYTES - first;
        assert_eq!(
            request_of(&[first, second])
                .unwrap()
                .encode()
                .unwrap()
                .len(),
            MAX_SIGNING_ENVELOPE_BYTES - 5
        );
        assert!(request_of(&[first, second + 1]).is_err());
    }
    // Three children hit the exact encoded envelope first.
    assert_eq!(
        request_of(&[MAX_PCZT_BYTES, 65237, 1])
            .unwrap()
            .encode()
            .unwrap()
            .len(),
        MAX_SIGNING_ENVELOPE_BYTES
    );
    assert!(matches!(
        request_of(&[MAX_PCZT_BYTES, 65238, 1]),
        Err(vizor_vault_protocol::Error::EnvelopeTooLarge(_))
    ));
}
