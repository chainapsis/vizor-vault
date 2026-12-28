use vizor_vault_protocol::logical_manifest::LogicalOperationId;
use vizor_vault_protocol::signing_round::{
    SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse, SigningRoundResponseItem,
};
use vizor_vault_protocol::{ActionSignature, Message, ReviewHash, SigningRequest};

pub fn round(request: SigningRequest) -> Message {
    let operation_id = LogicalOperationId::new([91; 32]);
    Message::SigningRoundRequest(Box::new(
        SigningRoundRequest::new(
            operation_id,
            request.network,
            request.account_commitment,
            vec![SigningRoundRequestChild::new(0, request)],
        )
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
            vec![SigningRoundResponseItem::new(signatures)],
        )
        .unwrap(),
    ))
}
