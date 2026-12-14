//! Public, synthetic decoder counterexamples for the independent request contract.
use minicbor::Encoder;
use vault_protocol::{
    AccountCommitment, NetworkId, RequestId, SigningRequest,
    signing_round::{SigningRoundRequest, SigningRoundResponse},
};

fn independent_request() -> Vec<u8> {
    let child = SigningRequest::new(
        RequestId::new([3; 32]),
        NetworkId::Testnet,
        AccountCommitment::new([2; 32]),
        vec![0x70, 0x63, 0x7a, 0x74],
    )
    .unwrap();
    let mut e = Encoder::new(Vec::new());
    e.map(4).unwrap();
    e.u8(2).unwrap().bytes(&[1; 32]).unwrap();
    e.u8(3).unwrap().u8(2).unwrap();
    e.u8(4).unwrap().bytes(&[2; 32]).unwrap();
    e.u8(9).unwrap().array(1).unwrap().map(4).unwrap();
    e.u8(1).unwrap().u32(0).unwrap();
    e.u8(2).unwrap().bytes(child.request_id.as_bytes()).unwrap();
    e.u8(3).unwrap().bytes(child.pczt()).unwrap();
    e.u8(4)
        .unwrap()
        .bytes(child.request_digest.as_bytes())
        .unwrap();
    e.into_writer()
}

fn independent_response() -> Vec<u8> {
    let mut e = Encoder::new(Vec::new());
    e.map(6).unwrap();
    e.u8(2).unwrap().bytes(&[1; 32]).unwrap();
    e.u8(3).unwrap().u8(2).unwrap();
    e.u8(4).unwrap().bytes(&[2; 32]).unwrap();
    e.u8(7).unwrap().bytes(&[4; 32]).unwrap();
    e.u8(8).unwrap().bytes(&[5; 32]).unwrap();
    e.u8(10).unwrap().array(1).unwrap().array(1).unwrap();
    e.array(3)
        .unwrap()
        .u8(4)
        .unwrap()
        .u32(0)
        .unwrap()
        .bytes(&[6; 64])
        .unwrap();
    e.into_writer()
}

#[test]
fn independent_request_decodes_without_manifest_index_or_prefix() {
    let bytes = independent_request();
    let result = SigningRoundRequest::decode(&bytes);
    assert!(
        result.is_ok(),
        "canonical independent request must decode: {result:?}"
    );
    assert_eq!(result.unwrap().encode().unwrap(), bytes);
}

#[test]
fn independent_response_decodes_without_manifest_index_or_prefix() {
    let bytes = independent_response();
    let result = SigningRoundResponse::decode(&bytes);
    assert!(
        result.is_ok(),
        "canonical independent response must decode: {result:?}"
    );
    assert_eq!(result.unwrap().encode().unwrap(), bytes);
}

#[test]
fn former_manifest_request_is_not_a_current_request() {
    let bytes = include_bytes!(
        "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor"
    );
    assert!(
        SigningRoundRequest::decode(bytes).is_err(),
        "removed authoritative keys must refuse"
    );
}

#[test]
fn former_prefix_response_is_not_a_current_response() {
    let bytes = include_bytes!(
        "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-response.cbor"
    );
    assert!(
        SigningRoundResponse::decode(bytes).is_err(),
        "removed authoritative keys must refuse"
    );
}
