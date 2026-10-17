use seal_protocol::independent_spend_bundle::*;
use seal_protocol::{
    AccountCommitment, ActionSignature, ContextSigningRequest, ContextSigningResponse, Error,
    MAX_ACTION_SIGNATURES, MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_FRAGMENT_DATA_BYTES,
    MAX_PCZT_BYTES, Message, NetworkId, PoolId, ReceiveStatus, RequestId, ReviewContextCommitment,
    ReviewHash, SigningRequest, SigningResponse, UR_TYPE, UrFragmentEncoder, UrReassembler,
};
use std::time::Duration;

fn signing_request(fill: u8, pczt_len: usize) -> SigningRequest {
    SigningRequest::new(
        RequestId([fill; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x42; 32]),
        vec![fill; pczt_len],
    )
    .unwrap()
}

fn context_request(fill: u8, pczt_len: usize) -> ContextSigningRequest {
    ContextSigningRequest::new(
        RequestId([fill; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x42; 32]),
        ReviewContextCommitment::new([0x77; 32]),
        vec![fill; pczt_len],
    )
    .unwrap()
}

fn request_items() -> Vec<IndependentSpendBundleRequestItem> {
    vec![
        IndependentSpendBundleRequestItem {
            ordinal: 0,
            request: IndependentSpendRequest::Signing(signing_request(0x11, 3)),
        },
        IndependentSpendBundleRequestItem {
            ordinal: 1,
            request: IndependentSpendRequest::Context(context_request(0x22, 5)),
        },
    ]
}

fn request() -> IndependentSpendBundleRequest {
    IndependentSpendBundleRequest::new(
        IndependentSpendBundleId([0x33; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x42; 32]),
        request_items(),
    )
    .unwrap()
}

fn signature(fill: u8, action_index: u32) -> ActionSignature {
    ActionSignature {
        pool: PoolId::Ironwood,
        action_index,
        signature: [fill; 64],
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn response(request: &IndependentSpendBundleRequest) -> IndependentSpendBundleResponse {
    let IndependentSpendRequest::Signing(first) = &request.items[0].request else {
        unreachable!()
    };
    let IndependentSpendRequest::Context(second) = &request.items[1].request else {
        unreachable!()
    };
    IndependentSpendBundleResponse::new(
        request.bundle_id,
        request.network,
        request.account_commitment,
        request.bundle_digest,
        vec![
            IndependentSpendBundleResponseItem {
                ordinal: 0,
                response: IndependentSpendResponse::Signing(
                    SigningResponse::new(
                        first.request_id,
                        first.account_commitment,
                        first.request_digest,
                        ReviewHash([0x51; 32]),
                        vec![signature(0x61, 0)],
                    )
                    .unwrap(),
                ),
            },
            IndependentSpendBundleResponseItem {
                ordinal: 1,
                response: IndependentSpendResponse::Context(
                    ContextSigningResponse::new(
                        second.request_id,
                        second.account_commitment,
                        second.review_context_commitment,
                        second.request_digest,
                        ReviewHash([0x52; 32]),
                        vec![signature(0x62, 1)],
                    )
                    .unwrap(),
                ),
            },
        ],
    )
    .unwrap()
}

fn response_with_signature_count(count: usize) -> IndependentSpendBundleResponse {
    assert!((2..=MAX_ACTION_SIGNATURES).contains(&count));
    let request = request();
    let IndependentSpendRequest::Signing(first) = &request.items[0].request else {
        unreachable!()
    };
    let IndependentSpendRequest::Context(second) = &request.items[1].request else {
        unreachable!()
    };
    IndependentSpendBundleResponse::new(
        request.bundle_id,
        request.network,
        request.account_commitment,
        request.bundle_digest,
        vec![
            IndependentSpendBundleResponseItem {
                ordinal: 0,
                response: IndependentSpendResponse::Signing(
                    SigningResponse::new(
                        first.request_id,
                        first.account_commitment,
                        first.request_digest,
                        ReviewHash([0x51; 32]),
                        (0..count - 1)
                            .map(|index| signature(0x61, index as u32))
                            .collect(),
                    )
                    .unwrap(),
                ),
            },
            IndependentSpendBundleResponseItem {
                ordinal: 1,
                response: IndependentSpendResponse::Context(
                    ContextSigningResponse::new(
                        second.request_id,
                        second.account_commitment,
                        second.review_context_commitment,
                        second.request_digest,
                        ReviewHash([0x52; 32]),
                        vec![signature(0x62, 0)],
                    )
                    .unwrap(),
                ),
            },
        ],
    )
    .unwrap()
}

fn raw_request(children: &[(u32, Vec<u8>)], digest: [u8; 32]) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(7)
        .unwrap()
        .u8(1)
        .unwrap()
        .u8(INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND)
        .unwrap()
        .bytes(&[0x33; 32])
        .unwrap()
        .u8(NetworkId::Testnet as u8)
        .unwrap()
        .bytes(&[0x42; 32])
        .unwrap()
        .array(children.len() as u64)
        .unwrap();
    for (ordinal, child) in children {
        encoder
            .array(2)
            .unwrap()
            .u32(*ordinal)
            .unwrap()
            .bytes(child)
            .unwrap();
    }
    encoder.bytes(&digest).unwrap();
    encoder.into_writer()
}

fn response_children(response: &IndependentSpendBundleResponse) -> Vec<(u32, Vec<u8>)> {
    response
        .items
        .iter()
        .map(|item| {
            let child = match &item.response {
                IndependentSpendResponse::Signing(value) => {
                    Message::SigningResponse(value.clone()).encode().unwrap()
                }
                IndependentSpendResponse::Context(value) => {
                    Message::ContextSigningResponse(value.clone())
                        .encode()
                        .unwrap()
                }
            };
            (item.ordinal, child)
        })
        .collect()
}

fn raw_response(response: &IndependentSpendBundleResponse, children: &[(u32, Vec<u8>)]) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(7)
        .unwrap()
        .u8(1)
        .unwrap()
        .u8(INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND)
        .unwrap()
        .bytes(&response.bundle_id.0)
        .unwrap()
        .u8(response.network as u8)
        .unwrap()
        .bytes(response.account_commitment.as_bytes())
        .unwrap()
        .bytes(&response.bundle_digest.0)
        .unwrap()
        .array(children.len() as u64)
        .unwrap();
    for (ordinal, child) in children {
        encoder
            .array(2)
            .unwrap()
            .u32(*ordinal)
            .unwrap()
            .bytes(child)
            .unwrap();
    }
    encoder.into_writer()
}

fn make_first_pool_noncanonical(child: &mut Vec<u8>) {
    let mut decoder = minicbor::Decoder::new(child);
    decoder.array().unwrap();
    decoder.u8().unwrap();
    let kind = decoder.u8().unwrap();
    let fields_before_signatures = match kind {
        3 => 4,
        11 => 5,
        _ => unreachable!(),
    };
    for _ in 0..fields_before_signatures {
        decoder.skip().unwrap();
    }
    decoder.array().unwrap();
    decoder.array().unwrap();
    let pool_position = decoder.position();
    let pool = decoder.u8().unwrap();
    child[pool_position] = 0x18;
    child.insert(pool_position + 1, pool);
}

fn ur_payload(response: &IndependentSpendBundleResponse) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder.bytes(&response.encode().unwrap()).unwrap();
    encoder.into_writer()
}

fn upstream_primary_frames(
    response: &IndependentSpendBundleResponse,
    fragment_data_bytes: usize,
) -> Vec<String> {
    let payload = ur_payload(response);
    if payload.len() <= fragment_data_bytes {
        return vec![ur::encode(&payload, UR_TYPE)];
    }
    let mut encoder = ur::Encoder::new(&payload, fragment_data_bytes, UR_TYPE).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_part().unwrap())
        .collect()
}

fn typed_primary_frames(
    response: &IndependentSpendBundleResponse,
    fragment_data_bytes: usize,
) -> Vec<String> {
    let mut encoder =
        UrFragmentEncoder::for_independent_spend_bundle_response(response, fragment_data_bytes)
            .unwrap();
    let count = encoder.fragment_count();
    let frames = (0..count)
        .map(|_| encoder.next_fragment().unwrap())
        .collect();
    assert_eq!(encoder.next_fragment(), Err(Error::EncoderExhausted));
    frames
}

#[test]
fn canonical_request_and_response_round_trip_but_global_decoder_stays_closed() {
    let request = request();
    let request_bytes = request.encode().unwrap();
    assert_eq!(
        IndependentSpendBundleRequest::decode(&request_bytes),
        Ok(request.clone())
    );
    assert_eq!(
        Message::decode(&request_bytes),
        Err(Error::UnsupportedMessageKind(
            INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND
        ))
    );

    let response = response(&request);
    response.verify_binding(&request).unwrap();
    let response_bytes = response.encode().unwrap();
    assert_eq!(
        IndependentSpendBundleResponse::decode(&response_bytes),
        Ok(response)
    );
    assert_eq!(
        Message::decode(&response_bytes),
        Err(Error::UnsupportedMessageKind(
            INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND
        ))
    );
}

#[test]
fn response_children_remain_byte_identical_to_global_kind_three_and_eleven() {
    let request = request();
    let response = response(&request);
    let encoded = response.encode().unwrap();
    let mut decoder = minicbor::Decoder::new(&encoded);
    assert_eq!(decoder.array().unwrap(), Some(7));
    decoder.skip().unwrap();
    decoder.skip().unwrap();
    decoder.skip().unwrap();
    decoder.skip().unwrap();
    decoder.skip().unwrap();
    decoder.skip().unwrap();
    assert_eq!(decoder.array().unwrap(), Some(2));
    for item in &response.items {
        assert_eq!(decoder.array().unwrap(), Some(2));
        assert_eq!(decoder.u32().unwrap(), item.ordinal);
        let child = decoder.bytes().unwrap();
        let expected = match &item.response {
            IndependentSpendResponse::Signing(value) => {
                Message::SigningResponse(value.clone()).encode().unwrap()
            }
            IndependentSpendResponse::Context(value) => {
                Message::ContextSigningResponse(value.clone())
                    .encode()
                    .unwrap()
            }
        };
        assert_eq!(child, expected);
    }
    assert_eq!(decoder.position(), encoded.len());
}

#[test]
fn typed_transport_revalidates_publicly_mutable_child_signatures() {
    let mut response = response(&request());
    let IndependentSpendResponse::Signing(first) = &mut response.items[0].response else {
        unreachable!()
    };
    first.signatures.push(first.signatures[0].clone());

    assert!(matches!(
        response.encode(),
        Err(Error::DuplicateActionSignature { .. })
    ));
    assert!(matches!(
        UrFragmentEncoder::for_independent_spend_bundle_response(&response, 400),
        Err(Error::DuplicateActionSignature { .. })
    ));
}

#[test]
fn response_constructor_rejects_an_invalid_later_child_before_releasing_items() {
    let request = request();
    let response = response(&request);
    let mut items = response.items;
    let IndependentSpendResponse::Context(second) = &mut items[1].response else {
        unreachable!()
    };
    second.signatures.push(second.signatures[0].clone());

    assert!(matches!(
        IndependentSpendBundleResponse::new(
            request.bundle_id,
            request.network,
            request.account_commitment,
            request.bundle_digest,
            items,
        ),
        Err(Error::DuplicateActionSignature { .. })
    ));
}

#[test]
fn response_decoder_rejects_late_partial_trailing_and_noncanonical_children() {
    let response = response(&request());
    let canonical = response_children(&response);

    let mut partial = canonical.clone();
    partial[1].1.pop();
    assert_eq!(
        IndependentSpendBundleResponse::decode(&raw_response(&response, &partial)),
        Err(Error::CborDecode)
    );

    let mut trailing = canonical.clone();
    trailing[1].1.push(0);
    assert_eq!(
        IndependentSpendBundleResponse::decode(&raw_response(&response, &trailing)),
        Err(Error::TrailingCbor)
    );

    let mut noncanonical = canonical;
    make_first_pool_noncanonical(&mut noncanonical[1].1);
    assert_eq!(
        IndependentSpendBundleResponse::decode(&raw_response(&response, &noncanonical)),
        Err(Error::NonCanonicalCbor)
    );
}

#[test]
fn typed_response_primary_cycle_matches_pinned_keystone_encoder() {
    let response = response(&request());
    for fragment_data_bytes in [MAX_FRAGMENT_DATA_BYTES, 400] {
        let expected = upstream_primary_frames(&response, fragment_data_bytes);
        let actual = typed_primary_frames(&response, fragment_data_bytes);
        assert_eq!(actual, expected);
        if fragment_data_bytes == MAX_FRAGMENT_DATA_BYTES {
            assert_eq!(actual.len(), 1);
        } else {
            assert!(actual.len() > 1);
        }
    }
}

#[test]
fn typed_response_full_cycles_match_across_sequence_width_boundaries_and_padding() {
    for target_count in [24usize, MAX_FRAGMENT_COUNT as usize] {
        let (response, fragment_data_bytes, payload_len, fragment_len) = (2
            ..=MAX_ACTION_SIGNATURES)
            .find_map(|signature_count| {
                let candidate = response_with_signature_count(signature_count);
                let payload_len = ur_payload(&candidate).len();
                (1..=MAX_FRAGMENT_DATA_BYTES)
                    .find(|fragment_data_bytes| {
                        payload_len.div_ceil(*fragment_data_bytes) == target_count
                            && !payload_len.is_multiple_of(payload_len.div_ceil(target_count))
                    })
                    .map(|fragment_data_bytes| {
                        let fragment_len = payload_len.div_ceil(target_count);
                        (candidate, fragment_data_bytes, payload_len, fragment_len)
                    })
            })
            .expect("an admitted response must exercise the padded sequence boundary");

        assert!(
            !payload_len.is_multiple_of(fragment_len),
            "last fragment must be padded"
        );
        let expected = upstream_primary_frames(&response, fragment_data_bytes);
        let actual = typed_primary_frames(&response, fragment_data_bytes);
        assert_eq!(actual.len(), target_count);
        assert_eq!(actual, expected);
        assert!(
            actual[target_count - 2]
                .starts_with(&format!("ur:bytes/{}-{target_count}/", target_count - 1))
        );
        assert!(
            actual[target_count - 1]
                .starts_with(&format!("ur:bytes/{target_count}-{target_count}/"))
        );

        let (_, penultimate_cbor) = ur::decode(&actual[target_count - 2]).unwrap();
        let (_, final_cbor) = ur::decode(&actual[target_count - 1]).unwrap();
        let expected_prefixes: (&[u8], &[u8]) = match target_count {
            24 => (&[0x85, 0x17, 0x18, 0x18], &[0x85, 0x18, 0x18, 0x18, 0x18]),
            128 => (
                &[0x85, 0x18, 0x7f, 0x18, 0x80],
                &[0x85, 0x18, 0x80, 0x18, 0x80],
            ),
            _ => unreachable!(),
        };
        assert!(penultimate_cbor.starts_with(expected_prefixes.0));
        assert!(final_cbor.starts_with(expected_prefixes.1));

        let mut final_decoder = minicbor::Decoder::new(&final_cbor);
        assert_eq!(final_decoder.array().unwrap(), Some(5));
        assert_eq!(final_decoder.u32().unwrap(), target_count as u32);
        assert_eq!(final_decoder.u32().unwrap(), target_count as u32);
        assert_eq!(final_decoder.u32().unwrap(), payload_len as u32);
        final_decoder.u32().unwrap();
        let final_data = final_decoder.bytes().unwrap();
        assert_eq!(final_data.len(), fragment_len);
        let unpadded_len = payload_len - fragment_len * (target_count - 1);
        assert!(unpadded_len < fragment_len);
        assert!(final_data[unpadded_len..].iter().all(|byte| *byte == 0));
        assert_eq!(final_decoder.position(), final_cbor.len());
    }
}

#[test]
fn typed_response_primary_cycle_reassembles_and_decodes_without_global_admission() {
    let response = response(&request());
    let frames = typed_primary_frames(&response, 400);
    let mut decoder = ur::Decoder::default();
    for frame in &frames {
        decoder.receive(frame).unwrap();
    }
    let payload = decoder.message().unwrap().unwrap();
    let mut payload_decoder = minicbor::Decoder::new(&payload);
    let envelope = payload_decoder.bytes().unwrap();
    assert_eq!(payload_decoder.position(), payload.len());
    assert_eq!(
        IndependentSpendBundleResponse::decode(envelope),
        Ok(response)
    );

    let mut global = UrReassembler::new();
    for (index, frame) in frames.iter().enumerate() {
        let result = global.receive(frame, Duration::from_millis(index as u64));
        if index + 1 == frames.len() {
            assert_eq!(
                result,
                Err(Error::UnsupportedMessageKind(
                    INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND
                ))
            );
        } else {
            assert!(matches!(result, Ok(ReceiveStatus::Incomplete { .. })));
        }
    }
}

#[test]
fn typed_response_transport_preserves_fragment_argument_and_count_limits() {
    let response = response_with_signature_count(2);
    assert!(matches!(
        UrFragmentEncoder::for_independent_spend_bundle_response(&response, 0),
        Err(Error::FragmentDataLimit(0))
    ));
    assert!(matches!(
        UrFragmentEncoder::for_independent_spend_bundle_response(
            &response,
            MAX_FRAGMENT_DATA_BYTES + 1,
        ),
        Err(Error::FragmentDataLimit(value)) if value == MAX_FRAGMENT_DATA_BYTES + 1
    ));

    let (response, exact) = (2..=MAX_ACTION_SIGNATURES)
        .find_map(|count| {
            let candidate = response_with_signature_count(count);
            let payload_len = ur_payload(&candidate).len();
            (1..=MAX_FRAGMENT_DATA_BYTES)
                .find(|size| payload_len.div_ceil(*size) == MAX_FRAGMENT_COUNT as usize)
                .map(|size| (candidate, size))
        })
        .expect("one admitted response shape must exercise the 128-frame boundary");
    let encoder =
        UrFragmentEncoder::for_independent_spend_bundle_response(&response, exact).unwrap();
    assert_eq!(encoder.fragment_count(), MAX_FRAGMENT_COUNT as usize);
    assert!(matches!(
        UrFragmentEncoder::for_independent_spend_bundle_response(&response, exact - 1),
        Err(Error::FragmentCountLimit(value)) if value > MAX_FRAGMENT_COUNT
    ));
}

#[test]
fn request_digest_binds_the_exact_canonical_six_field_prefix() {
    let original = request();
    assert_eq!(
        hex(&original.bundle_digest.0),
        "075fad80836b1d5c8899a56ac386a16e6524dd8e7f3827ecc5988a9afef17f3f"
    );
    let mut changed = request_items();
    changed.swap(0, 1);
    changed[0].ordinal = 0;
    changed[1].ordinal = 1;
    let reordered = IndependentSpendBundleRequest::new(
        original.bundle_id,
        original.network,
        original.account_commitment,
        changed,
    )
    .unwrap();
    assert_ne!(original.bundle_digest, reordered.bundle_digest);

    let mut tampered = original.encode().unwrap();
    *tampered.last_mut().unwrap() ^= 1;
    assert_eq!(
        IndependentSpendBundleRequest::decode(&tampered),
        Err(Error::InvalidIndependentSpendBundle("request digest"))
    );
}

#[test]
fn request_rejects_count_order_identity_and_aggregate_pczt_violations() {
    let one = vec![request_items().remove(0)];
    assert_eq!(
        IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x42; 32]),
            one,
        ),
        Err(Error::InvalidIndependentSpendBundle("item count"))
    );

    let mut five = Vec::new();
    for ordinal in 0..5 {
        five.push(IndependentSpendBundleRequestItem {
            ordinal,
            request: IndependentSpendRequest::Signing(signing_request(ordinal as u8 + 1, 1)),
        });
    }
    assert!(matches!(
        IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x42; 32]),
            five,
        ),
        Err(Error::InvalidIndependentSpendBundle("item count"))
    ));

    let mut wrong_order = request_items();
    wrong_order[1].ordinal = 2;
    assert!(matches!(
        IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x42; 32]),
            wrong_order,
        ),
        Err(Error::InvalidIndependentSpendBundle("item order"))
    ));

    let mut duplicate_id = request_items();
    duplicate_id[1].request = IndependentSpendRequest::Signing(signing_request(0x11, 7));
    assert!(matches!(
        IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x42; 32]),
            duplicate_id,
        ),
        Err(Error::InvalidIndependentSpendBundle(
            "duplicate child request"
        ))
    ));

    let mut wrong_network = request_items();
    wrong_network[0].request = IndependentSpendRequest::Signing(
        SigningRequest::new(
            RequestId([9; 32]),
            NetworkId::Mainnet,
            AccountCommitment([0x42; 32]),
            vec![1],
        )
        .unwrap(),
    );
    assert!(matches!(
        IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x42; 32]),
            wrong_network,
        ),
        Err(Error::InvalidIndependentSpendBundle(
            "child request binding"
        ))
    ));

    let oversized = vec![
        IndependentSpendBundleRequestItem {
            ordinal: 0,
            request: IndependentSpendRequest::Signing(signing_request(1, MAX_PCZT_BYTES / 2 + 1)),
        },
        IndependentSpendBundleRequestItem {
            ordinal: 1,
            request: IndependentSpendRequest::Signing(signing_request(2, MAX_PCZT_BYTES / 2 + 1)),
        },
    ];
    assert!(matches!(
        IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x42; 32]),
            oversized,
        ),
        Err(Error::InvalidIndependentSpendBundle("combined PCZT bytes"))
    ));
}

#[test]
fn nested_and_noncanonical_children_are_rejected_before_admission() {
    let ordinary = Message::SigningRequest(signing_request(1, 1))
        .encode()
        .unwrap();
    let account = seal_protocol::AccountExport::new(
        NetworkId::Testnet,
        0,
        seal_protocol::SeedFingerprint([1; 32]),
        "synthetic-ufvk".to_owned(),
        seal_protocol::AccountCapabilities(seal_protocol::AccountCapabilities::KNOWN_MASK),
    )
    .unwrap();
    let unrelated = Message::AccountExport(account).encode().unwrap();
    let raw = raw_request(&[(0, ordinary.clone()), (1, unrelated)], [0; 32]);
    assert_eq!(
        IndependentSpendBundleRequest::decode(&raw),
        Err(Error::InvalidIndependentSpendBundle("child request kind"))
    );

    let nested = request().encode().unwrap();
    let raw = raw_request(&[(0, ordinary), (1, nested)], [0; 32]);
    assert_eq!(
        IndependentSpendBundleRequest::decode(&raw),
        Err(Error::UnsupportedMessageKind(
            INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND
        ))
    );

    let mut noncanonical = Message::SigningRequest(signing_request(3, 1))
        .encode()
        .unwrap();
    assert_eq!(noncanonical[37], NetworkId::Testnet as u8);
    noncanonical[37] = 0x18;
    noncanonical.insert(38, NetworkId::Testnet as u8);
    let context = Message::ContextSigningRequest(context_request(4, 1))
        .encode()
        .unwrap();
    let raw = raw_request(&[(0, noncanonical), (1, context)], [0; 32]);
    assert_eq!(
        IndependentSpendBundleRequest::decode(&raw),
        Err(Error::NonCanonicalCbor)
    );

    let canonical = request().encode().unwrap();
    assert_eq!(canonical[72], 0x82);
    let mut indefinite_children = canonical;
    indefinite_children[72] = 0x9f;
    assert_eq!(
        IndependentSpendBundleRequest::decode(&indefinite_children),
        Err(Error::IndefiniteCbor)
    );

    let mut over_envelope = vec![0; MAX_ENVELOPE_BYTES + 1];
    over_envelope[0] = 0x87;
    assert_eq!(
        IndependentSpendBundleRequest::decode(&over_envelope),
        Err(Error::EnvelopeTooLarge(MAX_ENVELOPE_BYTES + 1))
    );
}

#[test]
fn response_binding_checks_wrapper_kind_order_and_every_child_identity() {
    let request = request();
    let response = response(&request);

    let mut wrong_wrapper = response.clone();
    wrong_wrapper.network = NetworkId::Mainnet;
    assert_eq!(
        wrong_wrapper.verify_binding(&request),
        Err(Error::InvalidIndependentSpendBundle("response binding"))
    );

    let mut wrong_kind = response.clone();
    let IndependentSpendResponse::Signing(first) = wrong_kind.items[0].response.clone() else {
        unreachable!()
    };
    wrong_kind.items[0].response = IndependentSpendResponse::Context(
        ContextSigningResponse::new(
            first.request_id,
            first.account_commitment,
            ReviewContextCommitment::new([0x77; 32]),
            first.request_digest,
            first.review_hash,
            first.signatures,
        )
        .unwrap(),
    );
    assert_eq!(
        wrong_kind.verify_binding(&request),
        Err(Error::InvalidIndependentSpendBundle(
            "child response binding"
        ))
    );

    let mut wrong_id = response.clone();
    let IndependentSpendResponse::Signing(first) = &mut wrong_id.items[0].response else {
        unreachable!()
    };
    first.request_id = RequestId([0xff; 32]);
    assert_eq!(
        wrong_id.verify_binding(&request),
        Err(Error::InvalidIndependentSpendBundle(
            "child response binding"
        ))
    );

    let mut wrong_order = response;
    wrong_order.items.swap(0, 1);
    assert_eq!(
        wrong_order.verify_binding(&request),
        Err(Error::InvalidIndependentSpendBundle("response order"))
    );
}

#[test]
fn response_rejects_aggregate_signature_overflow() {
    let request = request();
    let IndependentSpendRequest::Signing(first) = &request.items[0].request else {
        unreachable!()
    };
    let IndependentSpendRequest::Context(second) = &request.items[1].request else {
        unreachable!()
    };
    let signatures = |count: usize, fill: u8| {
        (0..count)
            .map(|index| signature(fill, index as u32))
            .collect::<Vec<_>>()
    };
    let items = vec![
        IndependentSpendBundleResponseItem {
            ordinal: 0,
            response: IndependentSpendResponse::Signing(
                SigningResponse::new(
                    first.request_id,
                    first.account_commitment,
                    first.request_digest,
                    ReviewHash([1; 32]),
                    signatures(MAX_ACTION_SIGNATURES, 1),
                )
                .unwrap(),
            ),
        },
        IndependentSpendBundleResponseItem {
            ordinal: 1,
            response: IndependentSpendResponse::Context(
                ContextSigningResponse::new(
                    second.request_id,
                    second.account_commitment,
                    second.review_context_commitment,
                    second.request_digest,
                    ReviewHash([2; 32]),
                    vec![signature(2, 0)],
                )
                .unwrap(),
            ),
        },
    ];
    assert_eq!(
        IndependentSpendBundleResponse::new(
            request.bundle_id,
            request.network,
            request.account_commitment,
            request.bundle_digest,
            items,
        ),
        Err(Error::ActionSignatureCount(MAX_ACTION_SIGNATURES + 1))
    );
}
