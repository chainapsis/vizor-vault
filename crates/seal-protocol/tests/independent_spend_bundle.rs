use seal_protocol::independent_spend_bundle::*;
use seal_protocol::{
    AccountCommitment, ActionSignature, ContextSigningRequest, ContextSigningResponse, Error,
    MAX_ACTION_SIGNATURES, MAX_ENVELOPE_BYTES, MAX_PCZT_BYTES, Message, NetworkId, PoolId,
    RequestId, ReviewContextCommitment, ReviewHash, SigningRequest, SigningResponse,
};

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
