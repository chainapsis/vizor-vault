//! Test-only extraction of public retained transaction/signature facts.
//! This does not admit a former wire format to the product decoder and does
//! not certify the old aggregate hash/signatures under the independent review.
use minicbor::Decoder;
use vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestId, ReviewHash,
    SaplingProofKeyScope, ScopedSaplingProofKey, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

pub fn request(body: &[u8], independent_id: [u8; 32]) -> SigningRoundRequest {
    let mut d = Decoder::new(body);
    let mut network = None;
    let mut account = None;
    let mut members = Vec::new();
    for _ in 0..d.map().unwrap().unwrap() {
        match d.u8().unwrap() {
            3 => network = Some(NetworkId::try_from(d.u8().unwrap()).unwrap()),
            4 => {
                account = Some(AccountCommitment::new(
                    d.bytes().unwrap().try_into().unwrap(),
                ))
            }
            9 => {
                for ordinal in 0..d.array().unwrap().unwrap() {
                    let mut id = None;
                    let mut pczt = None;
                    let mut hash = None;
                    for _ in 0..d.map().unwrap().unwrap() {
                        match d.u8().unwrap() {
                            2 => id = Some(RequestId::new(d.bytes().unwrap().try_into().unwrap())),
                            3 => pczt = Some(d.bytes().unwrap().to_vec()),
                            4 => hash = Some(d.bytes().unwrap().to_vec()),
                            _ => {
                                d.skip().unwrap();
                            }
                        }
                    }
                    let request = SigningRequest::new(
                        id.unwrap(),
                        network.unwrap(),
                        account.unwrap(),
                        pczt.unwrap(),
                    )
                    .unwrap();
                    assert_eq!(request.request_digest.as_bytes().as_slice(), hash.unwrap());
                    members.push(SigningRoundRequestChild::new(ordinal as u32, request));
                }
            }
            _ => {
                d.skip().unwrap();
            }
        }
    }
    SigningRoundRequest::new(
        LogicalOperationId::new(independent_id),
        network.unwrap(),
        account.unwrap(),
        members,
    )
    .unwrap()
}

pub fn structural_response(body: &[u8], request: &SigningRoundRequest) -> SigningRoundResponse {
    let mut d = Decoder::new(body);
    let mut review = None;
    let mut members = Vec::new();
    let mut keys = Vec::new();
    for _ in 0..d.map().unwrap().unwrap() {
        match d.u8().unwrap() {
            8 => review = Some(ReviewHash::new(d.bytes().unwrap().try_into().unwrap())),
            10 => {
                for _ in 0..d.array().unwrap().unwrap() {
                    let mut signatures = Vec::new();
                    for _ in 0..d.array().unwrap().unwrap() {
                        assert_eq!(d.array().unwrap(), Some(3));
                        signatures.push(ActionSignature {
                            pool: PoolId::try_from(d.u8().unwrap()).unwrap(),
                            action_index: d.u32().unwrap(),
                            signature: d.bytes().unwrap().try_into().unwrap(),
                        });
                    }
                    members.push(SigningRoundResponseItem::new(signatures));
                }
            }
            11 => {
                for _ in 0..d.array().unwrap().unwrap() {
                    assert_eq!(d.array().unwrap(), Some(2));
                    let scope = SaplingProofKeyScope::try_from(d.u8().unwrap()).unwrap();
                    keys.push(
                        ScopedSaplingProofKey::from_bytes(scope, d.bytes().unwrap()).unwrap(),
                    );
                }
            }
            _ => {
                d.skip().unwrap();
            }
        }
    }
    SigningRoundResponse::new_with_sapling_proof_keys(request, review.unwrap(), members, keys)
        .unwrap()
}
