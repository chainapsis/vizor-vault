use std::time::Duration;

use vault_protocol::{
    AccountCommitment, ActionSignature, BatchId, EffectHash, Error, IndependentBatchRequest,
    IndependentBatchRequestItem, IndependentBatchResponse, IndependentBatchResponseItem, Message,
    NetworkId, PoolId, ReceiveStatus, RequestId, ReviewHash, SigningResponse, UrFragmentEncoder,
    UrMessageType, UrReassembler,
};

fn request() -> IndependentBatchRequest {
    let network = NetworkId::Testnet;
    let account = AccountCommitment([0x22; 32]);
    let items = (0..3)
        .map(|index| {
            IndependentBatchRequestItem::new(
                index,
                RequestId([0x30 + index as u8; 32]),
                network,
                account,
                vec![0x80 + index as u8; 80 + index as usize],
                ReviewHash([0x40 + index as u8; 32]),
                EffectHash([0x50 + index as u8; 32]),
                100_000 + index as u64,
                10_000,
                110_000 + index as u64,
            )
            .unwrap()
        })
        .collect();
    IndependentBatchRequest::new(BatchId([0x11; 32]), network, account, items).unwrap()
}

fn response(request: &IndependentBatchRequest) -> IndependentBatchResponse {
    let items = request
        .items
        .iter()
        .map(|item| IndependentBatchResponseItem {
            index: item.index,
            effect_hash: item.effect_hash,
            response: SigningResponse::new(
                item.request_id,
                request.account_commitment,
                item.request_digest,
                item.review_hash,
                vec![ActionSignature {
                    pool: PoolId::Ironwood,
                    action_index: 0,
                    signature: [0x60 + item.index as u8; 64],
                }],
            )
            .unwrap(),
        })
        .collect();
    IndependentBatchResponse::new(request, items).unwrap()
}

fn round_trip(message: &Message) -> Message {
    let fragments = {
        let mut encoder = UrFragmentEncoder::new(message, 96).unwrap();
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect::<Vec<_>>()
    };
    let mut decoder = UrReassembler::new();
    let mut complete = None;
    for (index, fragment) in fragments.iter().enumerate() {
        match decoder
            .receive(fragment, Duration::from_millis(index as u64))
            .unwrap()
        {
            ReceiveStatus::Complete(message) => complete = Some(message),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    complete.expect("batch must complete")
}

#[test]
fn typed_batch_request_and_response_round_trip_without_an_intermediate_wire_kind() {
    let request = request();
    let request_message = Message::IndependentBatchRequest(request.clone());
    assert_eq!(
        request_message.ur_type(),
        UrMessageType::BatchRequest.as_str()
    );
    assert_eq!(round_trip(&request_message), request_message);

    let response_message = Message::IndependentBatchResponse(response(&request));
    assert_eq!(
        response_message.ur_type(),
        UrMessageType::BatchResponse.as_str()
    );
    assert_eq!(round_trip(&response_message), response_message);
}

#[test]
fn batch_maps_are_closed_to_the_wrong_typed_family() {
    let request = Message::IndependentBatchRequest(request());
    let request_body = request.encode().unwrap();
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::BatchRequest.as_str(), &request_body),
        Ok(request),
    );
    assert!(
        Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &request_body).is_err()
    );
    assert!(
        Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), &request_body).is_err()
    );
}

#[test]
fn batch_response_binding_rejects_request_substitution() {
    let request = request();
    let response = response(&request);
    response.verify_binding(&request).unwrap();

    let mut other = request.clone();
    other.batch_id.0[0] ^= 1;
    assert_eq!(
        response.verify_binding(&other),
        Err(Error::BatchBindingMismatch),
    );
}

#[test]
fn old_independent_bundle_array_envelopes_are_explicitly_rejected() {
    for family in [UrMessageType::BatchRequest, UrMessageType::BatchResponse] {
        assert_eq!(
            Message::decode_for_ur_type(family.as_str(), &[0x82, 0x01, 0x0b]),
            Err(Error::CborShape),
        );
    }
}

#[test]
fn batch_response_encoder_is_a_bounded_primary_cycle() {
    let request = request();
    let response = Message::IndependentBatchResponse(response(&request));
    let mut encoder = UrFragmentEncoder::new(&response, 96).unwrap();
    let count = encoder.fragment_count();
    assert!(count > 1);
    for _ in 0..count {
        let fragment = encoder.next_fragment().unwrap();
        assert!(fragment.starts_with(&format!("ur:{}/", UrMessageType::BatchResponse.as_str())));
    }
    assert_eq!(encoder.next_fragment(), Err(Error::EncoderExhausted));
}
