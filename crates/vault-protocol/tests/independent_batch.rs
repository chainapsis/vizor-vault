#[path = "../../test-support/wire_binding_vectors.rs"]
mod wire_binding_vectors;

use std::time::Duration;
use vault_protocol::*;

fn batch_request(item_count: usize) -> IndependentBatchRequest {
    let network = NetworkId::Testnet;
    let account = AccountCommitment([0x22; 32]);
    let items = (0..item_count)
        .map(|index| {
            IndependentBatchRequestItem::new(
                index as u32,
                RequestId([0x30 + index as u8; 32]),
                network,
                account,
                vec![0x80 + index as u8; 37 + index],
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

fn response_items(request: &IndependentBatchRequest) -> Vec<IndependentBatchResponseItem> {
    request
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
        .collect()
}

#[test]
fn canonical_batch_messages_round_trip_with_frozen_bindings() {
    let request = batch_request(3);
    assert_eq!(request.total_recipient_zat, 300_003);
    assert_eq!(request.total_fee_zat, 30_000);
    assert_eq!(request.total_debit_zat, 330_003);
    let request_message = Message::IndependentBatchRequest(request.clone());
    let request_wire = request_message.encode().unwrap();
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::BatchRequest.as_str(), &request_wire).unwrap(),
        request_message,
    );
    let fragments = encode_ur_fragments(&request_message).unwrap();
    let mut reassembler = UrReassembler::new();
    let mut complete = None;
    for (index, fragment) in fragments.iter().enumerate() {
        if let ReceiveStatus::Complete(message) = reassembler
            .receive(fragment, Duration::from_secs(index as u64))
            .unwrap()
        {
            complete = Some(message);
        }
    }
    assert_eq!(complete.as_ref(), Some(&request_message));

    let response = IndependentBatchResponse::new(&request, response_items(&request)).unwrap();
    let response_message = Message::IndependentBatchResponse(response.clone());
    let response_wire = response_message.encode().unwrap();
    assert_eq!(
        Message::decode_for_ur_type(UrMessageType::BatchResponse.as_str(), &response_wire).unwrap(),
        response_message,
    );
    response.verify_binding(&request).unwrap();

    wire_binding_vectors::assert_vector(
        "independent-batch-digest",
        request.batch_digest.as_bytes(),
    );
    wire_binding_vectors::assert_vector("independent-batch-request", &request_wire);
    wire_binding_vectors::assert_vector("independent-batch-response", &response_wire);
}

#[test]
fn batch_request_rejects_count_order_duplicates_and_aggregate_bytes() {
    for count in [0, 1, 5] {
        let network = NetworkId::Testnet;
        let account = AccountCommitment([0x22; 32]);
        let items = (0..count)
            .map(|index| {
                IndependentBatchRequestItem::new(
                    index as u32,
                    RequestId([index as u8 + 1; 32]),
                    network,
                    account,
                    vec![index as u8 + 1],
                    ReviewHash([index as u8 + 2; 32]),
                    EffectHash([index as u8 + 3; 32]),
                    1,
                    1,
                    2,
                )
                .unwrap()
            })
            .collect();
        assert!(matches!(
            IndependentBatchRequest::new(BatchId([1; 32]), network, account, items),
            Err(Error::IndependentBatchItemCount(actual)) if actual == count
        ));
    }

    let mut reordered = batch_request(3).items;
    reordered.swap(0, 1);
    assert!(matches!(
        IndependentBatchRequest::new(
            BatchId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x22; 32]),
            reordered,
        ),
        Err(Error::NonCanonicalBatchItemOrder)
    ));

    let mut duplicate = batch_request(2).items;
    duplicate[1] = duplicate[0].clone();
    duplicate[1].index = 1;
    assert!(matches!(
        IndependentBatchRequest::new(
            BatchId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([0x22; 32]),
            duplicate,
        ),
        Err(Error::DuplicateBatchItem)
    ));

    let network = NetworkId::Testnet;
    let account = AccountCommitment([0x22; 32]);
    let items = (0..2)
        .map(|index| {
            IndependentBatchRequestItem::new(
                index,
                RequestId([index as u8 + 1; 32]),
                network,
                account,
                vec![index as u8 + 1; MAX_INDEPENDENT_BATCH_PCZT_BYTES / 2 + 1],
                ReviewHash([index as u8 + 2; 32]),
                EffectHash([index as u8 + 3; 32]),
                1,
                1,
                2,
            )
            .unwrap()
        })
        .collect();
    assert!(matches!(
        IndependentBatchRequest::new(BatchId([1; 32]), network, account, items),
        Err(Error::IndependentBatchPcztBytes(actual))
            if actual == MAX_INDEPENDENT_BATCH_PCZT_BYTES + 2
    ));
}

#[test]
fn batch_request_rejects_amount_and_binding_tampering() {
    assert!(matches!(
        IndependentBatchRequestItem::new(
            0,
            RequestId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([2; 32]),
            vec![3],
            ReviewHash([4; 32]),
            EffectHash([5; 32]),
            MAX_MONEY_ZAT,
            1,
            MAX_MONEY_ZAT,
        ),
        Err(Error::BatchAmountMismatch)
    ));

    let mut wrong_total = batch_request(2);
    wrong_total.total_fee_zat += 1;
    assert_eq!(
        Message::IndependentBatchRequest(wrong_total).encode(),
        Err(Error::BatchAmountMismatch)
    );

    let mut wrong_digest = batch_request(2);
    wrong_digest.batch_digest.0[0] ^= 1;
    assert_eq!(
        Message::IndependentBatchRequest(wrong_digest).encode(),
        Err(Error::BatchDigestMismatch)
    );

    let mut wrong_account_items = batch_request(2).items;
    let wrong_account = AccountCommitment([0x23; 32]);
    assert_eq!(
        IndependentBatchRequest::new(
            BatchId([1; 32]),
            NetworkId::Testnet,
            wrong_account,
            std::mem::take(&mut wrong_account_items),
        ),
        Err(Error::RequestDigestMismatch)
    );
}

#[test]
fn response_requires_the_complete_ordered_exact_item_set() {
    let request = batch_request(3);

    let mut partial = response_items(&request);
    partial.pop();
    assert!(matches!(
        IndependentBatchResponse::new(&request, partial),
        Err(Error::BatchResponseItemCount {
            expected: 3,
            actual: 2
        })
    ));

    let mut reordered = response_items(&request);
    reordered.swap(0, 1);
    assert_eq!(
        IndependentBatchResponse::new(&request, reordered),
        Err(Error::NonCanonicalBatchItemOrder)
    );

    let mut foreign = response_items(&request);
    foreign[1].effect_hash.0[0] ^= 1;
    assert_eq!(
        IndependentBatchResponse::new(&request, foreign),
        Err(Error::BatchItemBindingMismatch(1))
    );

    let mut foreign_request = response_items(&request);
    foreign_request[2].response.request_digest.0[0] ^= 1;
    assert_eq!(
        IndependentBatchResponse::new(&request, foreign_request),
        Err(Error::BatchItemBindingMismatch(2))
    );

    let mut duplicate = response_items(&request);
    duplicate[1].response = duplicate[0].response.clone();
    duplicate[1].effect_hash = duplicate[0].effect_hash;
    assert_eq!(
        IndependentBatchResponse::new(&request, duplicate),
        Err(Error::DuplicateBatchItem)
    );

    let valid = IndependentBatchResponse::new(&request, response_items(&request)).unwrap();
    let other = batch_request(2);
    assert_eq!(
        valid.verify_binding(&other),
        Err(Error::BatchBindingMismatch)
    );
}
