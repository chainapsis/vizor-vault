//! Public, synthetic decoder counterexamples for the independent request contract.
#[path = "support/protobuf.rs"]
mod proto;
use vizor_vault_protocol::{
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
    let mut body = header();
    let mut item = Vec::new();
    proto::field(&mut item, 2, child.request_id.as_bytes());
    proto::field(&mut item, 3, child.pczt());
    proto::field(&mut item, 4, child.request_digest.as_bytes());
    proto::field(&mut body, 9, &item);
    body
}
fn header() -> Vec<u8> {
    let mut body = Vec::new();
    proto::field(&mut body, 2, &[1; 32]);
    body.extend([24, 2]);
    proto::field(&mut body, 4, &[2; 32]);
    body
}
fn independent_response() -> Vec<u8> {
    let mut body = header();
    proto::field(&mut body, 7, &[4; 32]);
    proto::field(&mut body, 8, &[5; 32]);
    let mut member = vec![10, 1, 4, 18, 1, 0];
    proto::field(&mut member, 3, &[6; 64]);
    proto::field(&mut body, 10, &member);
    body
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
fn removed_authority_fields_are_rejected_even_in_numeric_order() {
    let mut request = independent_request();
    let mut response = independent_response();
    let offset = header().len();
    request.splice(offset..offset, [42, 1, 0]);
    response.splice(offset..offset, [48, 1]);
    assert!(SigningRoundRequest::decode(&request).is_err());
    assert!(SigningRoundResponse::decode(&response).is_err());
}
