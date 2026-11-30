use vault_protocol::logical_manifest::{
    LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
};
use vault_protocol::signing_round::{
    AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
    SigningRoundResponseItem,
};
use vault_protocol::{ActionSignature, Message, ReviewHash, SigningRequest};

pub fn round(request: SigningRequest) -> Message {
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([91; 32]),
        request.network,
        request.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            request.request_id,
            request.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    Message::SigningRoundRequest(Box::new(
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, request)])
            .unwrap(),
    ))
}

pub fn response(request: &Message, signatures: Vec<ActionSignature>) -> Message {
    let Message::SigningRoundRequest(request) = request else {
        panic!("round request")
    };
    Message::SigningRoundResponse(Box::new(
        SigningRoundResponse::new(
            request,
            ReviewHash([14; 32]),
            AcceptedPrefixDigest::new([15; 32]),
            vec![SigningRoundResponseItem::new(signatures)],
        )
        .unwrap(),
    ))
}
