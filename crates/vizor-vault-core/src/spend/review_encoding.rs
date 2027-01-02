//! Canonical review bytes, encoded length and hash share one protobuf writer.

use super::{
    AddressKind, AddressSource, InputAuthorization, OutputRole,
    PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES, ReceiverKind, ReviewNetwork, ReviewPool,
    SPEND_REVIEW_SCHEMA_VERSION, SpendError, SpendMemoKind, SpendReview, SpendScope,
};
use vizor_vault_protocol::protobuf;
use zeroize::Zeroizing;

pub(super) fn stabilize_review_size(
    review: &mut SpendReview,
    max_review_protobuf_bytes: usize,
) -> Result<(), SpendError> {
    for _ in 0..4 {
        // This message includes its own encoded length. Count without
        // allocating or retaining the preimage until that field stabilizes.
        let bytes = protobuf::encoded_len(|w| write_review(w, review))
            .map_err(|_| SpendError::ResourceReviewBytes)?;
        if bytes > max_review_protobuf_bytes {
            return Err(SpendError::ResourceReviewBytes);
        }
        let length = u32::try_from(bytes).map_err(|_| SpendError::ResourceReviewBytes)?;
        if review.resource_usage.review_protobuf_bytes == length {
            return Ok(());
        }
        review.resource_usage.review_protobuf_bytes = length;
    }
    Err(SpendError::ReviewEncoding(
        "review length did not stabilize".to_owned(),
    ))
}

pub(super) fn hash_review(review: &SpendReview) -> Result<[u8; 32], SpendError> {
    if review.schema_version != SPEND_REVIEW_SCHEMA_VERSION {
        return Err(SpendError::ReviewBinding);
    }
    protobuf::sha256(
        vizor_vault_protocol::hash_domains::SPEND_REVIEW,
        PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
        |w| write_review(w, review),
    )
    .map_err(|_| SpendError::ResourceReviewBytes)
}

/// Canonical schema-1 review encoding. The scope is explicit, including zero.
/// Display-only flags and zero-valued shielded padding are outside this hash.
pub(super) fn encode_review_protobuf(
    review: &SpendReview,
) -> Result<Zeroizing<Vec<u8>>, SpendError> {
    if review.schema_version != SPEND_REVIEW_SCHEMA_VERSION {
        return Err(SpendError::ReviewBinding);
    }
    protobuf::encode(PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES, |w| {
        write_review(w, review)
    })
    .map_err(|_| SpendError::ResourceReviewBytes)
}

pub(super) fn write_review(
    w: &mut protobuf::Writer<'_>,
    review: &SpendReview,
) -> Result<(), vizor_vault_protocol::Error> {
    fn pool(value: ReviewPool) -> u8 {
        match value {
            ReviewPool::Transparent => 0,
            ReviewPool::Sapling => 1,
            ReviewPool::Orchard => 2,
            ReviewPool::Ironwood => 3,
            ReviewPool::QuantumSafe => 4,
        }
    }
    fn network(value: ReviewNetwork) -> u8 {
        match value {
            ReviewNetwork::Testnet => 0,
            ReviewNetwork::Mainnet => 1,
        }
    }
    fn input_auth(value: InputAuthorization) -> u8 {
        match value {
            InputAuthorization::Required => 0,
            InputAuthorization::PreauthorizedDummy => 1,
        }
    }
    fn output_role(value: OutputRole) -> u8 {
        match value {
            OutputRole::ExternalPayment => 0,
            OutputRole::OwnedExternalPayment => 1,
            OutputRole::OwnedInternal => 2,
            OutputRole::ClaimedOwnPayment => 3,
        }
    }
    fn address_kind(value: AddressKind) -> u8 {
        match value {
            AddressKind::Unified => 0,
            AddressKind::Sapling => 1,
            AddressKind::Transparent => 2,
            AddressKind::Tex => 3,
            AddressKind::QuantumSafe => 4,
        }
    }
    fn receiver_kind(value: ReceiverKind) -> u8 {
        match value {
            ReceiverKind::Transparent => 0,
            ReceiverKind::Sapling => 1,
            ReceiverKind::Orchard => 2,
            ReceiverKind::QuantumSafe => 3,
        }
    }
    fn memo_kind(value: SpendMemoKind) -> u8 {
        match value {
            SpendMemoKind::None => 0,
            SpendMemoKind::Empty => 1,
            SpendMemoKind::Text => 2,
            SpendMemoKind::Arbitrary => 3,
        }
    }
    w.bytes(1, &review.request_id)?;
    w.bytes(2, &review.request_digest)?;
    w.uint(3, network(review.network).into())?;
    w.bytes(4, &review.account_commitment)?;
    w.uint(5, review.transaction_version.into())?;
    w.uint(6, review.consensus_branch_id.into())?;
    w.uint(7, review.expiry_height.into())?;
    w.uint(
        8,
        match review.scope {
            SpendScope::Single => 0,
        },
    )?;
    w.bytes(9, &review.effect_hash)?;
    w.bytes(10, &review.shielded_sighash)?;
    for input in &review.inputs {
        w.nested(11, |w| {
            w.uint(1, pool(input.pool).into())?;
            w.uint(2, input.action_index.into())?;
            w.uint(3, input.value_zat)?;
            w.bytes(4, &input.nullifier)?;
            w.bytes(5, &input.randomized_key)?;
            w.uint(6, input_auth(input.authorization).into())?;
            if input.address_source != AddressSource::Standard {
                w.bytes(7, input.address_source.as_str().as_bytes())?;
            }
            Ok(())
        })?;
    }
    for output in review
        .outputs
        .iter()
        .filter(|output| output.pool == ReviewPool::Transparent || output.amount_zat != 0)
    {
        w.nested(12, |w| {
            w.uint(1, pool(output.pool).into())?;
            w.uint(2, output.action_index.into())?;
            w.uint(3, output_role(output.role).into())?;
            w.uint(4, address_kind(output.address_kind).into())?;
            w.uint(5, receiver_kind(output.receiver_kind).into())?;
            w.bytes(6, output.address.as_bytes())?;
            w.bytes(7, &output.receiver)?;
            w.uint(8, output.amount_zat)?;
            if let Some(memo) = &output.memo {
                w.bytes(9, memo)?;
            }
            w.uint(10, memo_kind(output.memo_kind).into())
        })?;
    }
    for balance in &review.pool_balances {
        w.nested(13, |w| {
            w.uint(1, pool(balance.pool).into())?;
            w.uint(2, balance.input_zat)?;
            w.uint(3, balance.output_zat)?;
            let net = i64::try_from(balance.net_zat)
                .map_err(|_| vizor_vault_protocol::Error::InvalidProtobuf)?;
            // ZigZag for the sint64 wire type.
            w.uint(4, ((net << 1) ^ (net >> 63)) as u64)
        })?;
    }
    w.uint(14, review.fee_zat)?;
    w.uint(15, review.conventional_fee_zat)?;
    w.uint(16, review.fee_overpay_zat)?;
    w.uint(17, review.external_payment_zat)?;
    w.uint(18, review.external_debit_zat)?;
    for signature in &review.required_signatures {
        w.nested(19, |w| {
            w.uint(1, pool(signature.pool).into())?;
            w.uint(2, signature.action_index.into())
        })?;
    }
    for count in &review.action_counts {
        w.nested(20, |w| {
            w.uint(1, pool(count.pool).into())?;
            w.uint(2, count.actions.into())
        })?;
    }
    w.nested(21, |w| {
        w.uint(1, review.resource_usage.signer_pczt_bytes.into())?;
        w.uint(2, review.resource_usage.total_actions.into())?;
        w.uint(3, review.resource_usage.required_signatures.into())?;
        w.uint(4, review.resource_usage.review_protobuf_bytes.into())
    })?;
    for input in &review.transparent_inputs {
        use crate::transparent_inputs::TransparentInputScope;
        w.nested(22, |w| {
            w.uint(1, input.action_index.into())?;
            w.bytes(2, &input.prevout_txid)?;
            w.uint(3, input.prevout_index.into())?;
            w.uint(4, input.value_zat)?;
            w.bytes(5, &input.pubkey)?;
            w.uint(
                6,
                match input.scope {
                    TransparentInputScope::External => 0,
                    TransparentInputScope::Internal => 1,
                    TransparentInputScope::Ephemeral => 2,
                },
            )?;
            w.uint(7, input.child_index.into())?;
            w.uint(8, input.sighash_type.into())?;
            w.bytes(9, &input.sighash)
        })?;
    }
    for input in &review.quantum_safe_inputs {
        w.nested(23, |w| {
            w.uint(1, receiver_kind(input.receiver_kind).into())?;
            w.uint(2, input.action_index.into())?;
            w.bytes(3, &input.prevout_txid)?;
            w.uint(4, input.prevout_index.into())?;
            w.uint(5, input.value_zat)?;
            w.bytes(6, &input.commitment)?;
            w.uint(7, input.key_index.into())?;
            w.bytes(8, &input.digest)
        })?;
    }
    Ok(())
}
