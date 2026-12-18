//! Public producer inputs with inert reply bytes. These tests measure actual
//! shapes and rendered geometry without signing or claiming spend validity.
use super::*;
use crate::test_governance::{fixtures, recoverable};
use serde_json::Value;
use sha2::{Digest as _, Sha256};
use vault_protocol::{
    ActionSignature, PoolId, SigningRequest,
    logical_manifest::LogicalOperationId,
    pq_transparent::{PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentRequest},
    signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponseItem},
};

fn contract(name: &str) -> Value {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1/adapter-contracts");
    let data = std::fs::read(root.join(format!("{name}-review.json"))).unwrap();
    let result: Value = serde_json::from_slice(&data).unwrap();
    assert_eq!(result["public_fixture"], true);
    result
}

fn review<'a>(contract: &'a Value, family: Option<&str>) -> &'a Value {
    let entry = match family {
        None => contract,
        Some(name) => contract["families"]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| row["family"] == name)
            .unwrap(),
    };
    &entry["cases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|case| case["id"] == "valid")
        .unwrap()["review"]
}

fn fixed(field: &Value) -> [u8; 32] {
    let mut result = [0; 32];
    hex::decode_to_slice(field.as_str().unwrap(), &mut result).unwrap();
    result
}

fn check_geometry(
    name: &str,
    review: &Value,
    bytes: usize,
    frames: [usize; 2],
    geometry: SigningRoundResponseGeometry,
) {
    let expected = &review["projected_response_geometry"];
    assert_eq!(expected["canonical_bytes"], geometry.canonical_bytes);
    assert_eq!(expected["fragment_count"], geometry.fragment_count);
    assert!(geometry.max_side > 0 && geometry.max_side <= MAX_SIDE);
    assert_eq!(frames, [bytes.div_ceil(300), bytes.div_ceil(600)]);
    let review_bytes = serde_json::to_vec(review).unwrap().len();
    assert!(review_bytes <= crate::MAX_OUTPUT_BYTES);
    println!(
        "{name} request={bytes} narrow={} wide={} reply={} primary={} side={} fixture_json={review_bytes}",
        frames[0], frames[1], geometry.canonical_bytes, geometry.fragment_count, geometry.max_side
    );
}

fn payment(requests: Vec<SigningRequest>) -> SigningRoundRequest {
    let first = &requests[0];
    SigningRoundRequest::new(
        LogicalOperationId::new(*first.request_id.as_bytes()),
        first.network,
        first.account_commitment,
        requests
            .into_iter()
            .enumerate()
            .map(|(i, child)| SigningRoundRequestChild::new(i as u32, child))
            .collect(),
    )
    .unwrap()
}

fn check_round(name: &str, request: SigningRoundRequest, review: &Value) {
    assert!(request.account_commitment().as_bytes() == &fixed(&review["account_commitment"]));
    assert!(request.round_digest().as_bytes() == &fixed(&review["request_digest"]));
    assert!(request.operation_id().as_bytes() == &fixed(&review["operation_id"]));
    let body = request.encode_sensitive().unwrap();
    let decoded = SigningRoundRequest::decode(&body).unwrap();
    assert!(decoded == request);
    for child in decoded.children() {
        assert!(pczt::Pczt::parse(child.request().pczt()).is_ok());
    }
    let frames = [300, 600].map(|piece| {
        UrFragmentEncoder::for_signing_round_request(&decoded, piece)
            .unwrap()
            .fragment_count()
    });
    let members = review["content"]["members"].as_array().unwrap();
    let items = members
        .iter()
        .map(|member| {
            let coords = member["review"]["required_signatures"].as_array().unwrap();
            SigningRoundResponseItem::new(
                coords
                    .iter()
                    .map(|coord| ActionSignature {
                        pool: match coord["pool"].as_str().unwrap() {
                            "orchard" => PoolId::Orchard,
                            "ironwood" => PoolId::Ironwood,
                            _ => panic!("unexpected fixture pool"),
                        },
                        action_index: coord["action_index"].as_u64().unwrap().try_into().unwrap(),
                        signature: [0; 64].into(),
                    })
                    .collect(),
            )
        })
        .collect();
    let binding = ReviewHash::new(fixed(&review["review_binding"]));
    let response = SigningRoundResponse::new(&decoded, binding, items).unwrap();
    response.verify_binding(&request, binding).unwrap();
    let geometry = signing_round_response_geometry(&response).unwrap();
    check_geometry(name, review, body.len(), frames, geometry);
}

#[test]
fn ordinary_producer_geometry() {
    let ordinary = contract("ordinary-send");
    let source = vault_test_host::round_fixture::retained_public_request(include_bytes!(
        "../../../../fixtures/native-producer-roundtrip/mainnet-ordinary/request.cbor"
    ));
    let first = source.children()[0].request();
    check_round(
        "ordinary",
        payment(vec![first.clone()]),
        review(&ordinary, None),
    );

    let batch = contract("batch");
    let children = [
        include_bytes!("../../../../fixtures/adapter-contracts/batch-inputs/001.pczt").as_slice(),
        include_bytes!("../../../../fixtures/adapter-contracts/batch-inputs/002.pczt").as_slice(),
    ]
    .into_iter()
    .enumerate()
    .map(|(i, pczt)| {
        SigningRequest::new(
            RequestId::new([0xa1 + i as u8; 32]),
            first.network,
            first.account_commitment,
            pczt.to_vec(),
        )
        .unwrap()
    })
    .collect();
    check_round("batch", payment(children), review(&batch, None));

    let voting = contract("voting");
    for (index, family) in [(0, "single"), (2, "multi")] {
        let source = &recoverable::FIXTURES[index];
        let pinned = review(&voting, Some(family));
        let children = (0..source.pczts.len())
            .map(|i| {
                let mut id = [0x63; 32];
                id[0] = i as u8;
                let child = SigningRequest::new(
                    RequestId::new(id),
                    first.network,
                    first.account_commitment,
                    fixtures::decorate(source, i),
                )
                .unwrap();
                SigningRoundRequestChild::new(i as u32, child)
            })
            .collect();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new(Sha256::digest(source.manifest.as_bytes()).into()),
            first.network,
            first.account_commitment,
            children,
        )
        .unwrap();
        check_round(family, request, pinned);
    }
}

#[test]
fn pq_producer_geometry() {
    let contracts = contract("pq");
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs");
    let network = NetworkId::Testnet;
    let params = vault_core::consensus_parameters::network_parameters(network);
    let target = vault_test_host::fixture::standard_nu8_activation_height(network).unwrap();
    for family in ["send", "move_in", "move_out", "shielding"] {
        let pinned = review(&contracts, Some(family));
        let body = std::fs::read(root.join(format!("{family}.request.cbor"))).unwrap();
        let request = PqTransparentRequest::decode(&body).unwrap();
        assert!(request.encode().unwrap().as_slice() == body);
        assert_eq!(request.network(), network);
        assert!(request.account_commitment().as_bytes() == &fixed(&pinned["account_commitment"]));
        assert!(request.request_digest().as_bytes() == &fixed(&pinned["request_digest"]));
        assert!(request.request_id().as_bytes() == &fixed(&pinned["operation_id"]));
        let frames = [300, 600].map(|piece| {
            UrFragmentEncoder::for_pq_transparent_request(&request, piece)
                .unwrap()
                .fragment_count()
        });
        let parsed = pczt::v3::Pczt::parse(request.pczt(), &params, target.into())
            .unwrap_or_else(|_| panic!("invalid producer PCZT"));
        assert!(Zeroizing::new(parsed.serialize()).as_slice() == request.pczt());
        let transparent = parsed.transparent().inputs().len();
        let pq = parsed.pq_transparent().inputs().len();
        let reply = if family == "move_in" {
            assert_eq!((transparent, pq), (2, 0));
            let signatures = (0..transparent)
                .map(|i| ActionSignature {
                    pool: PoolId::Transparent,
                    action_index: i as u32,
                    signature: [0; 64].into(),
                })
                .collect();
            PqTransparentResponse::for_transparent_inputs(&request, signatures).unwrap()
        } else {
            assert_eq!((transparent, pq), (0, 1));
            let signatures = (0..pq)
                .map(|i| PqInputSignature::new(i as u32, &[0; PQ_SIGNATURE_BYTES]).unwrap())
                .collect();
            PqTransparentResponse::new(&request, signatures).unwrap()
        };
        reply.verify_binding(&request).unwrap();
        let geometry = pq_transparent_response_geometry(&reply).unwrap();
        check_geometry(family, pinned, body.len(), frames, geometry);
    }
}
