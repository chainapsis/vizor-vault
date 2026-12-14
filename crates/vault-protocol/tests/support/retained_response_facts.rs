//! Structural transport fixture extraction only; no review or crypto acceptance.
use minicbor::Decoder;
use vault_protocol::{
    ActionSignature, PoolId, ReviewHash, SaplingProofKeyScope, ScopedSaplingProofKey,
    signing_round::{SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem},
};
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
