//! Test-only extraction of public retained transaction/signature facts.
//! This does not admit a former wire format to the product decoder and does
//! not certify the old aggregate hash/signatures under the independent review.
#[path = "../../../test-support/domain_capture.rs"]
mod domain_capture;
use minicbor::Decoder;
use vault_protocol::{
    AccountCommitment, NetworkId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

pub fn request(body: &[u8], independent_id: [u8; 32]) -> SigningRoundRequest {
    let mut pins = domain_capture::fields(body).into_iter();
    let mut d = Decoder::new(body);
    let mut network = None;
    let mut account = None;
    let mut members = Vec::new();
    for _ in 0..d.map().unwrap().unwrap() {
        match d.u8().unwrap() {
            3 => network = Some(NetworkId::try_from(d.u8().unwrap()).unwrap()),
            4 => {
                assert_eq!(d.bytes().unwrap().len(), 32);
                account = Some(AccountCommitment::new(
                    pins.next().unwrap().try_into().unwrap(),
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
                    assert_eq!(hash.unwrap().len(), 32);
                    assert_eq!(
                        request.request_digest.as_bytes().as_slice(),
                        pins.next().unwrap()
                    );
                    members.push(SigningRoundRequestChild::new(ordinal as u32, request));
                }
            }
            _ => {
                d.skip().unwrap();
            }
        }
    }
    assert!(pins.next().is_none());
    SigningRoundRequest::new(
        LogicalOperationId::new(independent_id),
        network.unwrap(),
        account.unwrap(),
        members,
    )
    .unwrap()
}
